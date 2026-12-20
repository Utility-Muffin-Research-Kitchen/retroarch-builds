#!/usr/bin/env bash
set -u

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST="${XYLEM_HOST:-10.61.0.1}"
CARD="${XYLEM_CARD:-/mnt/sdcard}"
HARNESS="$ROOT_DIR/performance-mlp1-shader.sh"
AGGREGATOR="$ROOT_DIR/scripts/mlp1_shader_performance_matrix.py"
MATRIX_ROOT="${SHADER_MATRIX_RESULTS_DIR:-$ROOT_DIR/output/mlp1/shader-performance-matrix/$(date +%Y%m%d-%H%M%S)}"
EXPECTED_CASES=18
FAILURES=0

case "$CARD" in
    ""|*"'"*|*'"'*|*'$'*|*'`'*|*\\*)
        echo "XYLEM_CARD contains unsupported shell characters" >&2
        exit 2
        ;;
esac
command -v ssh >/dev/null 2>&1 || {
    echo "ssh is required for xylem shader qualification" >&2
    exit 1
}

if [ -n "${ADB_SERIAL:-}" ]; then
    echo "ADB_SERIAL is ignored on xylem; set XYLEM_HOST to pick the unit." >&2
    unset ADB_SERIAL
fi

ssh_() {
    local key="${LEAF_XYLEM_SSH_KEY:-${GG_SSH_KEY:-}}"
    set -- -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
        -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 root@"$HOST" "$@"
    if [ -n "$key" ]; then
        ssh -i "$key" -o IdentitiesOnly=yes "$@"
    else
        ssh "$@"
    fi
}

CARD_STATE="$(ssh_ "mountpoint -q '$CARD' && echo mounted || echo unmounted")" || {
    echo "Cannot reach $HOST over SSH." >&2
    exit 1
}
CARD_STATE="${CARD_STATE%$'\r'}"
if [ "$CARD_STATE" != "mounted" ]; then
    echo "$HOST has nothing mounted at $CARD." >&2
    exit 1
fi

BOARD="$(
    ssh_ 'XYLEM_BOARD=; GG_BOARD=; if [ -f /etc/xylem/board ]; then . /etc/xylem/board; echo "$XYLEM_BOARD"; elif [ -f /etc/gg/board ]; then . /etc/gg/board; echo "$GG_BOARD"; fi'
)"
BOARD="${BOARD%$'\r'}"
case "$BOARD" in
    mlp1|rgdsplus) ;;
    *)
        echo "Unsupported xylem board on $HOST: ${BOARD:-unknown} (expected mlp1 or rgdsplus)." >&2
        exit 1
        ;;
esac

RUNNING_GAMES="$(
    ssh_ '
        pids=$(pidof retroarch PPSSPPSDL flycast dsperate drastic64 mupen64plus yabasanshiro 2>/dev/null || true)
        nl=$(printf "\nX"); nl=${nl%X}
        for c in /proc/[0-9]*/cmdline; do
            [ -r "$c" ] || continue
            args=$(tr "\0" "\n" < "$c" 2>/dev/null) || continue
            a0=${args%%"$nl"*}
            case $a0 in
            *ld-linux-armhf.so.3)
                case "$nl$args$nl" in
                *"${nl}retroarch${nl}"*|*"/retroarch${nl}"*)
                    p=${c#/proc/}; pids="$pids ${p%/cmdline}"
                    ;;
                esac
                ;;
            esac
        done
        echo $pids
    '
)"
RUNNING_GAMES="${RUNNING_GAMES%$'\r'}"
if [ -n "$RUNNING_GAMES" ]; then
    echo "A game is running on $HOST (pid $RUNNING_GAMES); quit it first." >&2
    exit 1
fi

mkdir -p "$MATRIX_ROOT"

# The test games may be on either card: xylem mounts the second one at /roms.
ROMS_ROOT="$(
    ssh_ "
for root in '$CARD' /roms; do
    if [ -f \"\$root/Roms/PS/Tekken 3 (USA).chd\" ]; then
        printf '%s\\n' \"\$root\"
    fi
done
" | tr -d '\r'
)"
if [ -z "$ROMS_ROOT" ] || [[ "$ROMS_ROOT" == *$'\n'* ]]; then
    echo "could not find Roms/PS/Tekken 3 (USA).chd on exactly one card ($CARD or /roms)" >&2
    exit 1
fi
echo "Host:     $HOST (board: $BOARD)"
echo "ROM root: $ROMS_ROOT"

run_case() {
    local case_id="$1"
    local preset="$2"
    local core="$3"
    local content="$4"
    local content_class="$5"
    local refresh="$6"
    local bfi="$7"

    echo
    echo "=== $case_id ==="
    if XYLEM_HOST="$HOST" \
        XYLEM_CARD="$CARD" \
        SHADER_PERF_RESULTS_DIR="$MATRIX_ROOT/$case_id" \
        SHADER_PERF_PRESET="$preset" \
        SHADER_PERF_CORE_ID="$core" \
        SHADER_PERF_REMOTE_CONTENT="$content" \
        SHADER_PERF_CONTENT_CLASS="$content_class" \
        SHADER_PERF_REFRESH_HZ="$refresh" \
        SHADER_PERF_BFI="$bfi" \
        "$HARNESS"; then
        echo "PASS $case_id"
    else
        echo "FAIL $case_id" >&2
        FAILURES=$((FAILURES + 1))
    fi
}

SHARP='leaf-bundled/interpolation/sharp-bilinear-simple.glslp'
SCANLINES='leaf-bundled/scanlines/scanline-fract.glslp'
GBA_COLOR='leaf-bundled/handheld/gba-color.glslp'
GBC_COLOR='leaf-bundled/handheld/gbc-color.glslp'

GBC="$ROMS_ROOT/Roms/GBC/Legend of Zelda, The - Oracle of Ages (USA, Australia).zip"
GBA="$ROMS_ROOT/Roms/GBA/Advance Wars (USA) (Rev 1).zip"
NES="$ROMS_ROOT/Roms/FC/Adventure Island (USA).zip"
SNES="$ROMS_ROOT/Roms/SFC/ActRaiser (USA).zip"
PSX="$ROMS_ROOT/Roms/PS/Tekken 3 (USA).chd"

run_case sharp-gbc-60 "$SHARP" gambatte "$GBC" '160x144 handheld' 60 0
run_case sharp-nes-60 "$SHARP" fceumm "$NES" '240p 4:3 console' 60 0
run_case sharp-snes-60 "$SHARP" snes9x "$SNES" '224-line console' 60 0
run_case sharp-psx-60 "$SHARP" pcsx_rearmed "$PSX" 'high-resolution heavier core' 60 0
run_case sharp-psx-120 "$SHARP" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 0
run_case sharp-psx-120-bfi "$SHARP" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 1

run_case scanlines-nes-60 "$SCANLINES" fceumm "$NES" '240p 4:3 console' 60 0
run_case scanlines-snes-60 "$SCANLINES" snes9x "$SNES" '224-line console' 60 0
run_case scanlines-psx-60 "$SCANLINES" pcsx_rearmed "$PSX" 'high-resolution heavier core' 60 0
run_case scanlines-psx-120 "$SCANLINES" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 0
run_case scanlines-psx-120-bfi "$SCANLINES" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 1

run_case gba-color-gba-60 "$GBA_COLOR" mgba "$GBA" '240x160 handheld' 60 0
run_case gba-color-psx-60 "$GBA_COLOR" pcsx_rearmed "$PSX" 'heavier-core budget check' 60 0
run_case gba-color-gba-120 "$GBA_COLOR" mgba "$GBA" '240x160 handheld' 120 0
# mGBA cannot sustain 60 fps at 120 Hz with BFI even with shaders disabled.
# Keep that unsupported core/display combination out of the recommendation gate;
# the no-shader and Sharp Pixels control reports are recorded in
# shader-sources/mlp1-recommended.json.

run_case gbc-color-gbc-60 "$GBC_COLOR" gambatte "$GBC" '160x144 handheld' 60 0
run_case gbc-color-psx-60 "$GBC_COLOR" pcsx_rearmed "$PSX" 'heavier-core budget check' 60 0
run_case gbc-color-gbc-120 "$GBC_COLOR" gambatte "$GBC" '160x144 handheld' 120 0
run_case gbc-color-gbc-120-bfi "$GBC_COLOR" gambatte "$GBC" '160x144 handheld' 120 1

python3 "$AGGREGATOR" \
    --matrix-root "$MATRIX_ROOT" \
    --expected-cases "$EXPECTED_CASES" \
    --output "$MATRIX_ROOT/matrix.json" || FAILURES=$((FAILURES + 1))

echo "Matrix report: $MATRIX_ROOT/matrix.json"
if [ "$FAILURES" -ne 0 ]; then
    echo "$FAILURES qualification case(s) or aggregate gate(s) failed" >&2
    exit 1
fi
