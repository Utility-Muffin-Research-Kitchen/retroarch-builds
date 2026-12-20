#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST="${XYLEM_HOST:-10.61.0.1}"
CARD="${XYLEM_CARD:-/mnt/sdcard}"
REPORT_TOOL="$ROOT_DIR/scripts/mlp1_shader_performance_report.py"
MANIFEST="${SHADER_MANIFEST:-$ROOT_DIR/output/mlp1/shaders/manifest.json}"
RETROARCH_BUILD_MANIFEST="${SHADER_PERF_RETROARCH_BUILD_MANIFEST:-$ROOT_DIR/output/mlp1/build-manifest.json}"
RETROARCH_BINARY="${SHADER_PERF_RETROARCH_BINARY:-$ROOT_DIR/output/mlp1/bin/retroarch}"
PRESET="${SHADER_PERF_PRESET:-}"
CORE_ID="${SHADER_PERF_CORE_ID:-}"
REMOTE_CONTENT="${SHADER_PERF_REMOTE_CONTENT:-}"
CONTENT_CLASS="${SHADER_PERF_CONTENT_CLASS:-}"
DURATION_SECONDS="${SHADER_PERF_SECONDS:-60}"
SAMPLE_INTERVAL_SECONDS="${SHADER_PERF_SAMPLE_INTERVAL:-15}"
WARMUP_SECONDS="${SHADER_PERF_WARMUP_SECONDS:-10}"
REFRESH_HZ="${SHADER_PERF_REFRESH_HZ:-60}"
BFI="${SHADER_PERF_BFI:-0}"
REMOTE_DIR="${SHADER_PERF_REMOTE_DIR:-/tmp/leaf-shader-performance}"
PORT="${SHADER_PERF_PORT:-55358}"
RESULT_ROOT="${SHADER_PERF_RESULTS_DIR:-$ROOT_DIR/output/mlp1/shader-performance}"
RESULT_DIR="$RESULT_ROOT/$(date +%Y%m%d-%H%M%S)"
LOCAL_WORK="$(mktemp -d "${TMPDIR:-/tmp}/leaf-shader-performance.XXXXXX")"
REMOTE_READY=0
REFRESH_CHANGED=0
ORIGINAL_REFRESH_HZ=""
REMOTE_XDG_RUNTIME_DIR="/run/xylem/xdg"
REMOTE_WAYLAND_DISPLAY="wayland-1"

for variable in PRESET CORE_ID REMOTE_CONTENT CONTENT_CLASS; do
    [ -n "${!variable}" ] || {
        echo "missing required performance input: $variable" >&2
        exit 2
    }
done
for integer in "$DURATION_SECONDS" "$SAMPLE_INTERVAL_SECONDS" "$WARMUP_SECONDS"; do
    case "$integer" in
        *[!0-9]*|"") echo "performance durations must be positive integers" >&2; exit 2 ;;
    esac
    [ "$integer" -gt 0 ] || { echo "performance durations must be positive" >&2; exit 2; }
done
case "$REFRESH_HZ" in
    60|120) ;;
    *) echo "SHADER_PERF_REFRESH_HZ must be 60 or 120" >&2; exit 2 ;;
esac
case "$BFI" in
    0|1) ;;
    *) echo "SHADER_PERF_BFI must be 0 or 1" >&2; exit 2 ;;
esac
if [ "$BFI" = "1" ] && [ "$REFRESH_HZ" != "120" ]; then
    echo "Black Frame Insertion qualification requires 120 Hz" >&2
    exit 2
fi
if [ "$DURATION_SECONDS" -lt 60 ] && [ "${SHADER_PERF_ALLOW_SHORT:-0}" != "1" ]; then
    echo "SHADER_PERF_SECONDS must be at least 60 for recommendation evidence" >&2
    exit 2
fi
case "$CORE_ID" in
    *[!A-Za-z0-9_-]*|"") echo "invalid SHADER_PERF_CORE_ID" >&2; exit 2 ;;
esac
case "$REMOTE_CONTENT" in
    *"'"*|*'"'*|*'$'*|*'`'*|*\\*)
        echo "SHADER_PERF_REMOTE_CONTENT contains unsupported shell characters" >&2
        exit 2
        ;;
esac
case "$REMOTE_DIR" in
    /tmp/leaf-shader-performance|/tmp/leaf-shader-performance-*) ;;
    *) echo "SHADER_PERF_REMOTE_DIR must remain under /tmp/leaf-shader-performance*" >&2; exit 2 ;;
esac
case "$CARD" in
    ""|*"'"*|*'"'*|*'$'*|*'`'*|*\\*)
        echo "XYLEM_CARD contains unsupported shell characters" >&2
        exit 2
        ;;
esac

for path in \
    "$REPORT_TOOL" "$MANIFEST" \
    "$RETROARCH_BUILD_MANIFEST" "$RETROARCH_BINARY"; do
    [ -f "$path" ] || { echo "missing performance input: $path" >&2; exit 1; }
done
for command in ssh scp python3; do
    command -v "$command" >/dev/null 2>&1 || {
        echo "$command is required for MLP1 shader performance testing" >&2
        exit 1
    }
done

if [ "$PRESET" != "none" ]; then
    python3 - "$MANIFEST" "$PRESET" <<'PY'
import json
import sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
presets = {row["path"] for row in manifest["presets"]}
if sys.argv[2] not in presets:
    raise SystemExit(f"preset is not present in the generated bundle: {sys.argv[2]}")
PY
fi

if [ -n "${ADB_SERIAL:-}" ]; then
    echo "ADB_SERIAL is ignored on xylem; set XYLEM_HOST to pick the unit." >&2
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

# xylem has no sftp-server, so scp uses its original protocol (-O).
scp_() {
    local key="${LEAF_XYLEM_SSH_KEY:-${GG_SSH_KEY:-}}"
    set -- -O -q -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no \
        -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$@"
    if [ -n "$key" ]; then
        scp -i "$key" -o IdentitiesOnly=yes "$@"
    else
        scp "$@"
    fi
}

resolve_wayland_env() {
    local wayland_env
    wayland_env="$(
        ssh_ '
            set -- $(pidof jawakad 2>/dev/null || true)
            pid=${1:-}
            xdg=""
            wayland=""
            if [ -n "$pid" ] && [ -r "/proc/$pid/environ" ]; then
                xdg=$(tr "\0" "\n" < "/proc/$pid/environ" 2>/dev/null | sed -n "s/^XDG_RUNTIME_DIR=//p" | head -n 1)
                wayland=$(tr "\0" "\n" < "/proc/$pid/environ" 2>/dev/null | sed -n "s/^WAYLAND_DISPLAY=//p" | head -n 1)
            fi
            printf "%s\t%s\n" "${xdg:-/run/xylem/xdg}" "${wayland:-wayland-1}"
        '
    )"
    wayland_env="${wayland_env%$'\r'}"
    IFS=$'\t' read -r REMOTE_XDG_RUNTIME_DIR REMOTE_WAYLAND_DISPLAY <<<"$wayland_env"
    REMOTE_XDG_RUNTIME_DIR="${REMOTE_XDG_RUNTIME_DIR:-/run/xylem/xdg}"
    REMOTE_WAYLAND_DISPLAY="${REMOTE_WAYLAND_DISPLAY:-wayland-1}"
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

REMOTE_PLATFORM="$CARD/.system/leaf/platforms/$BOARD"
REMOTE_RETROARCH="$REMOTE_PLATFORM/bin/retroarch"
REMOTE_CORE="$REMOTE_PLATFORM/cores/${CORE_ID}_libretro.so"
REMOTE_INFO="$REMOTE_PLATFORM/info/${CORE_ID}_libretro.info"
REMOTE_SHADERS="${SHADER_PERF_REMOTE_SHADERS:-$CARD/.umrk/$BOARD/retroarch/.config/retroarch/shaders}"
REMOTE_PRESET="$REMOTE_SHADERS/$PRESET"
REMOTE_CTL="$REMOTE_PLATFORM/launcher/bin/jawaka-retroarchctl"
REMOTE_PLATFORM_CTL="$REMOTE_PLATFORM/launcher/bin/jawaka-platformctl"
REMOTE_ENV="$REMOTE_PLATFORM/launcher/env.sh"
REMOTE_CONFIG="$REMOTE_DIR/retroarch.cfg"
REMOTE_LOG="$REMOTE_DIR/retroarch.log"
REMOTE_CAPTURES="$REMOTE_DIR/display-captures"

run_platform_ctl() {
    local command="[ -f '$REMOTE_ENV' ] && . '$REMOTE_ENV' >/dev/null; export XDG_RUNTIME_DIR='$REMOTE_XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$REMOTE_WAYLAND_DISPLAY'; '$REMOTE_PLATFORM_CTL'"
    local arg
    for arg in "$@"; do
        case "$arg" in
            *"'"*) echo "unsupported quote in platform command argument" >&2; return 4 ;;
        esac
        command="$command '$arg'"
    done
    ssh_ "$command"
}

for remote_path in \
    "$REMOTE_RETROARCH" "$REMOTE_CORE" "$REMOTE_INFO" \
    "$REMOTE_CTL" "$REMOTE_PLATFORM_CTL" "$REMOTE_CONTENT"; do
    ssh_ "test -f '$remote_path'" || {
        echo "missing device performance input: $remote_path" >&2
        exit 1
    }
done
if [ "$PRESET" != "none" ]; then
    ssh_ "test -f '$REMOTE_PRESET'" || {
        echo "missing device performance input: $REMOTE_PRESET" >&2
        exit 1
    }
fi
mkdir -p "$RESULT_DIR/samples"

cleanup() {
    set +e
    if [ "$REMOTE_READY" = "1" ]; then
        ssh_ "[ -f '$REMOTE_ENV' ] && . '$REMOTE_ENV' >/dev/null; '$REMOTE_CTL' --timeout-ms 500 --port '$PORT' quit" \
            >/dev/null 2>&1 || true
        ssh_ "
REMOTE='$REMOTE_DIR'
if [ -f \"\$REMOTE/retroarch.pid\" ]; then
    pid=\$(cat \"\$REMOTE/retroarch.pid\" 2>/dev/null || true)
    [ -n \"\$pid\" ] && kill \"\$pid\" 2>/dev/null || true
fi
if [ -f \"\$REMOTE/paused-pids\" ]; then
    while read pid; do
        [ -n \"\$pid\" ] && kill -CONT \"\$pid\" 2>/dev/null || true
    done < \"\$REMOTE/paused-pids\"
fi
" >/dev/null 2>&1 || true
        ssh_ "cat '$REMOTE_LOG'" >"$RESULT_DIR/retroarch.log" 2>/dev/null || true
        ssh_ "rm -rf '$REMOTE_DIR'" >/dev/null 2>&1 || true
    fi
    if [ "$REFRESH_CHANGED" = "1" ] && [ -n "$ORIGINAL_REFRESH_HZ" ]; then
        run_platform_ctl request \
            "{\"type\":\"platform-action\",\"action\":\"set-refresh-rate\",\"value\":$ORIGINAL_REFRESH_HZ}" \
            >/dev/null 2>&1 || true
        sleep 3
    fi
    rm -rf "$LOCAL_WORK"
    set -e
}
trap cleanup EXIT HUP INT TERM

platform_refresh_hz() {
    local payload
    local _
    for _ in $(seq 1 20); do
        if payload="$(run_platform_ctl status 2>/dev/null)"; then
            if printf '%s' "$payload" |
                tr -d '\r' |
                python3 -c 'import json,sys; print(json.load(sys.stdin)["status"]["refresh_rate_hz"])'
            then
                return 0
            fi
        fi
        sleep 0.25
    done
    return 1
}

wait_for_refresh_hz() {
    local target="$1"
    local _
    for _ in $(seq 1 40); do
        [ "$(platform_refresh_hz 2>/dev/null || true)" = "$target" ] && return 0
        sleep 0.25
    done
    return 1
}

resolve_wayland_env

ORIGINAL_REFRESH_HZ="$(platform_refresh_hz)"
case "$ORIGINAL_REFRESH_HZ" in
    60|90|100|120) ;;
    *) echo "could not determine current refresh rate" >&2; exit 1 ;;
esac
if [ "$ORIGINAL_REFRESH_HZ" != "$REFRESH_HZ" ]; then
    run_platform_ctl request \
        "{\"type\":\"platform-action\",\"action\":\"set-refresh-rate\",\"value\":$REFRESH_HZ}"
    REFRESH_CHANGED=1
    wait_for_refresh_hz "$REFRESH_HZ" || {
        echo "unit did not switch to ${REFRESH_HZ} Hz" >&2
        exit 1
    }
    sleep 2
    resolve_wayland_env
fi

# No joypad: the harness drives RetroArch through its command port. RetroArch
# stops rumble on the Leaf Gamepad when its menu opens, and jawakad, which
# answers for that pad, is paused here, so a joypad would block RetroArch for
# uinput's 30-second timeout.
cat >"$LOCAL_WORK/retroarch.cfg" <<CFG
config_save_on_exit = "false"
video_driver = "gl"
video_context_driver = "sdl_gl"
video_threaded = "false"
video_fullscreen = "true"
video_windowed_fullscreen = "false"
video_vsync = "true"
video_refresh_rate = "$REFRESH_HZ.000000"
video_black_frame_insertion = "$BFI"
video_shader_enable = "false"
video_shader_dir = "$REMOTE_SHADERS"
video_gpu_screenshot = "true"
statistics_show = "true"
fps_update_interval = "30"
video_font_enable = "true"
video_font_size = "18.000000"
audio_driver = "alsa"
audio_mute = "true"
audio_sync = "true"
input_driver = "sdl2"
input_joypad_driver = "null"
input_autodetect_enable = "false"
network_cmd_enable = "true"
network_cmd_port = "$PORT"
libretro_directory = "$REMOTE_PLATFORM/cores"
libretro_info_path = "$REMOTE_PLATFORM/info"
system_directory = "$REMOTE_DIR/system"
savefile_directory = "$REMOTE_DIR/saves"
savestate_directory = "$REMOTE_DIR/states"
screenshot_directory = "$REMOTE_DIR/screenshots"
menu_driver = "rgui"
menu_pause_libretro = "true"
pause_nonactive = "false"
quit_press_twice = "false"
stdin_cmd_enable = "false"
log_verbosity = "true"
CFG

cat >"$LOCAL_WORK/launch-retroarch.sh" <<SH
#!/bin/sh
if [ -f "$REMOTE_ENV" ]; then
    . "$REMOTE_ENV"
fi
export XDG_RUNTIME_DIR="$REMOTE_XDG_RUNTIME_DIR"
export WAYLAND_DISPLAY="$REMOTE_WAYLAND_DISPLAY"
export SDL_VIDEODRIVER=wayland
export LD_LIBRARY_PATH="$REMOTE_PLATFORM/lib/retroarch\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export HOME="$REMOTE_DIR/home"
export XDG_CONFIG_HOME="$REMOTE_DIR/home/.config"
export XDG_DATA_HOME="$REMOTE_DIR/home/.local/share"
export XDG_CACHE_HOME="$REMOTE_DIR/home/.cache"
cd "$REMOTE_DIR" || exit 1
exec "$REMOTE_RETROARCH" --config "$REMOTE_CONFIG" \
    -L "$REMOTE_CORE" "$REMOTE_CONTENT" --verbose \
    >"$REMOTE_LOG" 2>&1 < /dev/null
SH

ssh_ "rm -rf '$REMOTE_DIR' && mkdir -p \
    '$REMOTE_DIR/home' '$REMOTE_DIR/saves' '$REMOTE_DIR/states' \
    '$REMOTE_DIR/system' '$REMOTE_DIR/screenshots' '$REMOTE_CAPTURES'"
scp_ "$LOCAL_WORK/retroarch.cfg" "root@$HOST:$REMOTE_CONFIG" >/dev/null
scp_ "$LOCAL_WORK/launch-retroarch.sh" "root@$HOST:$REMOTE_DIR/launch-retroarch.sh" >/dev/null
ssh_ "chmod 755 '$REMOTE_DIR/launch-retroarch.sh'"
REMOTE_READY=1

# Weston grants weston-screenshooter only when it runs with --debug, which
# xylem's doesn't by default. Ask once, before RetroArch starts, and skip the
# panel captures when Weston refuses.
DISPLAY_CAPTURE=0
if ssh_ "
rc=1
probe='$REMOTE_DIR/display-probe'
if command -v weston-screenshooter >/dev/null 2>&1 &&
    rm -rf \"\$probe\" && mkdir -p \"\$probe\" && cd \"\$probe\"; then
    XDG_RUNTIME_DIR='$REMOTE_XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$REMOTE_WAYLAND_DISPLAY' \\
        weston-screenshooter >/dev/null 2>&1
    ls | grep -q '[.]png\$' && rc=0
    cd /
fi
rm -rf \"\$probe\"
exit \$rc
"; then
    DISPLAY_CAPTURE=1
else
    echo "Weston on $HOST refuses screenshots (it allows them only with --debug): skipping the final overlay capture" >&2
fi

ssh_ "
: > '$REMOTE_DIR/paused-pids'
for name in jawakad jawaka-launcher jawaka-menu; do
    for pid in \$(pidof \"\$name\" 2>/dev/null || true); do
        grep -qx \"\$pid\" '$REMOTE_DIR/paused-pids' 2>/dev/null ||
            echo \"\$pid\" >> '$REMOTE_DIR/paused-pids'
        kill -STOP \"\$pid\" 2>/dev/null || true
    done
done
"

run_ctl() {
    local command="[ -f '$REMOTE_ENV' ] && . '$REMOTE_ENV' >/dev/null; '$REMOTE_CTL' --timeout-ms 1500 --port '$PORT'"
    local arg
    for arg in "$@"; do
        case "$arg" in
            *"'"*) echo "unsupported quote in RetroArch command argument" >&2; return 4 ;;
        esac
        command="$command '$arg'"
    done
    ssh_ "$command"
}

wait_for_port() {
    local _
    for _ in $(seq 1 40); do
        run_ctl status >/dev/null 2>&1 && return 0
        sleep 0.25
    done
    return 1
}

read_temperatures() {
    local destination="$1"
    # The single-quoted script is intentionally expanded by the remote shell.
    # shellcheck disable=SC2016
    ssh_ '
for type_path in /sys/class/thermal/thermal_zone*/type; do
    [ -f "$type_path" ] || continue
    zone=${type_path%/type}
    printf "%s " "$(cat "$type_path")"
    cat "$zone/temp"
done
' | tr -d '\r' >"$destination"
}

capture_metrics() {
    local number="$1"
    local text_output="$RESULT_DIR/samples/sample-${number}.txt"

    run_ctl raw-request GET_PERF_INFO >"$text_output"
}

capture_display() {
    local remote_capture
    local display_capture="$RESULT_DIR/final-statistics-overlay.png"

    ssh_ "
cd '$REMOTE_CAPTURES' &&
XDG_RUNTIME_DIR='$REMOTE_XDG_RUNTIME_DIR' WAYLAND_DISPLAY='$REMOTE_WAYLAND_DISPLAY' \
    weston-screenshooter >/dev/null 2>&1
"
    remote_capture="$(
        ssh_ \
            "find '$REMOTE_CAPTURES' -type f -name '*.png' | sort | tail -1" |
            tr -d '\r'
    )"
    [ -n "$remote_capture" ] || {
        echo "Weston did not create the final performance capture" >&2
        return 1
    }
    scp_ "root@$HOST:$remote_capture" "$display_capture" >/dev/null
    ssh_ "rm -f '$remote_capture'"
}

DISPLAY_RATE_CONTENT="$(
    ssh_ 'if [ -r /run/xylem/display-rate ]; then cat /run/xylem/display-rate; fi' |
        tr -d '\r'
)"
ssh_ 'if [ -r /run/xylem/weston.log ]; then cat /run/xylem/weston.log; fi' |
    tr -d '\r' >"$LOCAL_WORK/weston.log"
DISPLAY_MODE="$(
    python3 - "$DISPLAY_RATE_CONTENT" "$LOCAL_WORK/weston.log" <<'PY'
import re
import sys

display_rate = sys.argv[1].strip()
blocks = []
current_block = []
with open(sys.argv[2], encoding="utf-8", errors="replace") as log:
    lines = log.readlines()
for line in lines:
    match = re.match(r"^\s*(\d+x\d+)@([0-9.]+)\b(.*)$", line)
    if match:
        current_block.append((match.group(1), match.group(2), match.group(3)))
    elif current_block:
        blocks.append(current_block)
        current_block = []
if current_block:
    blocks.append(current_block)

resolution = ""
log_rate = ""
if blocks:
    for res, rate, rest in blocks[-1]:
        if re.search(r"\bcurrent\b", rest):
            resolution = res
            log_rate = rate
            break

running_rate = ""
rate_match = re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", display_rate)
if rate_match:
    running_rate = rate_match.group(0)

rate = running_rate or log_rate
if not resolution and not rate:
    raise SystemExit(
        "could not resolve display mode from /run/xylem/weston.log or "
        "/run/xylem/display-rate"
    )
if resolution:
    print(f"{resolution}@{rate}Hz")
else:
    print(f"unknown@{rate}Hz")
PY
)"
[ -n "$DISPLAY_MODE" ] || {
    echo "could not resolve the compositor's current display mode" >&2
    exit 1
}
python3 - "$DISPLAY_MODE" "$REFRESH_HZ" <<'PY'
import re
import sys
match = re.fullmatch(r"(?:\d+x\d+|unknown)@([0-9.]+)Hz", sys.argv[1])
if not match or abs(float(match.group(1)) - int(sys.argv[2])) > 1.0:
    raise SystemExit(
        f"active display mode {sys.argv[1]!r} does not match requested "
        f"{sys.argv[2]} Hz"
    )
PY

echo "Host: $HOST (board: $BOARD)"
echo "Display: $DISPLAY_MODE (requested ${REFRESH_HZ} Hz; BFI $BFI)"
echo "Preset: $PRESET"
echo "Core/content class: $CORE_ID / $CONTENT_CLASS"
echo "Warm-up: ${WARMUP_SECONDS}s"
echo "Duration: ${DURATION_SECONDS}s"
echo "Results: $RESULT_DIR"

read_temperatures "$RESULT_DIR/temperature-before.txt"
ssh_ "start-stop-daemon -S -b -m \
    -p '$REMOTE_DIR/retroarch.pid' -x '$REMOTE_DIR/launch-retroarch.sh'"
wait_for_port || {
    echo "RetroArch command interface did not start" >&2
    ssh_ "tail -160 '$REMOTE_LOG' 2>/dev/null || true"
    exit 1
}
if [ "$PRESET" != "none" ]; then
    run_ctl raw-send SET_SHADER "$REMOTE_PRESET" >/dev/null
fi
sleep "$WARMUP_SECONDS"
ssh_ "pidof retroarch >/dev/null 2>&1" || {
    echo "RetroArch exited while applying $PRESET" >&2
    exit 1
}
run_ctl raw-request GET_PERF_INFO >"$RESULT_DIR/baseline.txt"

elapsed=0
sample=1
while [ "$elapsed" -lt "$DURATION_SECONDS" ]; do
    remaining="$((DURATION_SECONDS - elapsed))"
    step="$SAMPLE_INTERVAL_SECONDS"
    [ "$remaining" -lt "$step" ] && step="$remaining"
    sleep "$step"
    elapsed="$((elapsed + step))"
    ssh_ "pidof retroarch >/dev/null 2>&1" || {
        echo "RetroArch exited after ${elapsed}s" >&2
        exit 1
    }
    printf 'Sampling at %ss/%ss\n' "$elapsed" "$DURATION_SECONDS"
    capture_metrics "$(printf '%02d' "$sample")"
    sample="$((sample + 1))"
done

if [ "$DISPLAY_CAPTURE" = "1" ]; then
    capture_display
fi
read_temperatures "$RESULT_DIR/temperature-after.txt"
ssh_ "cat '$REMOTE_LOG'" >"$RESULT_DIR/retroarch.log"
run_ctl quit >/dev/null
sleep 1

python3 "$REPORT_TOOL" \
    --samples "$RESULT_DIR/samples" \
    --baseline "$RESULT_DIR/baseline.txt" \
    --shader-manifest "$MANIFEST" \
    --retroarch-build-manifest "$RETROARCH_BUILD_MANIFEST" \
    --retroarch-binary "$RETROARCH_BINARY" \
    --log "$RESULT_DIR/retroarch.log" \
    --temperature-before "$RESULT_DIR/temperature-before.txt" \
    --temperature-after "$RESULT_DIR/temperature-after.txt" \
    --output "$RESULT_DIR/report.json" \
    --preset "$PRESET" \
    --core "$CORE_ID" \
    --content-class "$CONTENT_CLASS" \
    --content-name "${REMOTE_CONTENT##*/}" \
    --display-mode "$DISPLAY_MODE" \
    --requested-refresh-hz "$REFRESH_HZ" \
    --bfi "$BFI" \
    --warmup-seconds "$WARMUP_SECONDS" \
    --duration-seconds "$DURATION_SECONDS" \
    --sample-interval-seconds "$SAMPLE_INTERVAL_SECONDS"

echo "Performance report: $RESULT_DIR/report.json"
