#!/usr/bin/env bash
set -u

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST="${XYLEM_HOST:-10.61.0.1}"
CARD="${XYLEM_CARD:-/mnt/sdcard}"
HARNESS="$ROOT_DIR/performance-mlp1-shader.sh"
AGGREGATOR="$ROOT_DIR/scripts/mlp1_shader_performance_matrix.py"
MATRIX_ROOT="${SHADER_MATRIX_RESULTS_DIR:-$ROOT_DIR/output/mlp1/shader-expansion-matrix/$(date +%Y%m%d-%H%M%S)}"
EXPECTED_CASES=14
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

PT='leaf-bundled/community/pt-skywalker541/PT_SkyWalker541.glslp'
SHIMMERLESS='leaf-bundled/community/sharp-shimmerless/sharp-shimmerless.glslp'
HYLLIAN='leaf-bundled/crt/crt-hyllian-fast.glslp'

GBC="$ROMS_ROOT/Roms/GBC/Legend of Zelda, The - Oracle of Ages (USA, Australia).zip"
GBA="$ROMS_ROOT/Roms/GBA/Advance Wars (USA) (Rev 1).zip"
NES="$ROMS_ROOT/Roms/FC/Adventure Island (USA).zip"
SNES="$ROMS_ROOT/Roms/SFC/ActRaiser (USA).zip"
PSX="$ROMS_ROOT/Roms/PS/Tekken 3 (USA).chd"

# PT defaults to its Game Boy system mode. These cases qualify the implementation
# and GPU budget; GB/GBC/GBA mode-specific visual review remains a separate gate.
run_case pt-gbc-60 "$PT" gambatte "$GBC" '160x144 handheld' 60 0
run_case pt-gba-60 "$PT" mgba "$GBA" '240x160 handheld' 60 0
run_case pt-gbc-120 "$PT" gambatte "$GBC" '160x144 handheld' 120 0
run_case pt-gbc-120-bfi "$PT" gambatte "$GBC" '160x144 handheld' 120 1

run_case shimmerless-gbc-60 "$SHIMMERLESS" gambatte "$GBC" '160x144 handheld' 60 0
run_case shimmerless-nes-60 "$SHIMMERLESS" fceumm "$NES" '240p 4:3 console' 60 0
run_case shimmerless-snes-60 "$SHIMMERLESS" snes9x "$SNES" '224-line console' 60 0
run_case shimmerless-psx-60 "$SHIMMERLESS" pcsx_rearmed "$PSX" 'high-resolution heavier core' 60 0
run_case shimmerless-psx-120 "$SHIMMERLESS" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 0
run_case shimmerless-psx-120-bfi "$SHIMMERLESS" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 1

run_case hyllian-nes-60 "$HYLLIAN" fceumm "$NES" '240p 4:3 console' 60 0
run_case hyllian-snes-60 "$HYLLIAN" snes9x "$SNES" '224-line console' 60 0
run_case hyllian-psx-60 "$HYLLIAN" pcsx_rearmed "$PSX" 'high-resolution heavier core' 60 0
run_case hyllian-psx-120 "$HYLLIAN" pcsx_rearmed "$PSX" 'high-resolution heavier core' 120 0
# CRT Lite is intentionally BFI-off. The excluded PS1 120 Hz BFI control
# measured 50.282 FPS and is retained in mlp1-recommended.json.

python3 "$AGGREGATOR" \
    --matrix-root "$MATRIX_ROOT" \
    --expected-cases "$EXPECTED_CASES" \
    --output "$MATRIX_ROOT/matrix.json" || FAILURES=$((FAILURES + 1))

echo "Expansion matrix report: $MATRIX_ROOT/matrix.json"
if [ "$FAILURES" -ne 0 ]; then
    echo "$FAILURES qualification case(s) or aggregate gate(s) failed" >&2
    exit 1
fi
