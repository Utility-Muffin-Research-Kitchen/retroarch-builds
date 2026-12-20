#!/bin/sh
set -eu

APP_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
XYLEM_BOARD_FILE=${XYLEM_BOARD_FILE:-/etc/xylem/board}
TG5040_DEFAULT_SDCARD_PATH=/mnt/SDCARD

find_sdcard_root() {
    probe=$APP_DIR
    while [ "$probe" != "/" ] && [ -n "$probe" ]; do
        if [ -d "$probe/.system/leaf/platforms" ] ||
           { [ -d "$probe/Apps" ] && [ -d "$probe/.system" ]; }; then
            printf '%s\n' "$probe"
            return 0
        fi
        probe=$(dirname "$probe")
    done

    case "$APP_DIR" in
        */Apps/*/*.pak) (CDPATH= cd -- "$APP_DIR/../../.." && pwd) ;;
        *) (CDPATH= cd -- "$APP_DIR/../.." && pwd) ;;
    esac
}

# Leaf sets PLATFORM for every app it starts; this is for a shell. Every board
# on xylem has its card at /mnt/sdcard, so the OS's own board file says which.
infer_platform() {
    if [ -r "$XYLEM_BOARD_FILE" ]; then
        board=$(. "$XYLEM_BOARD_FILE" > /dev/null 2>&1; printf '%s' "${XYLEM_BOARD:-}")
        if [ -n "$board" ]; then
            printf '%s\n' "$board"
            return 0
        fi
    fi

    case "$SDCARD_PATH" in
        "$TG5040_DEFAULT_SDCARD_PATH") printf '%s\n' tg5040; return 0 ;;
    esac

    case "$APP_DIR" in
        */Apps/*/*.pak)
            platform_dir=$(basename "$(dirname "$APP_DIR")")
            if [ "$platform_dir" != "shared" ]; then
                printf '%s\n' "$platform_dir"
                return 0
            fi
            ;;
    esac

    if [ "$(uname -s 2>/dev/null || true)" = "Darwin" ]; then
        printf '%s\n' mac
        return 0
    fi

    echo "PLATFORM is not set; launch from Jawaka or source .system/leaf/platforms/<platform>/launcher/env.sh" >&2
    exit 1
}

PAK_SDCARD_ROOT=$(find_sdcard_root)
SDCARD_PATH=${SDCARD_PATH:-${JAWAKA_SDCARD_ROOT:-$PAK_SDCARD_ROOT}}
if [ -z "${PLATFORM:-}" ]; then
    PLATFORM=$(infer_platform)
fi
PLATFORM_PATH=${UMRK_PLATFORM_PATH:-$SDCARD_PATH/.system/leaf/platforms/$PLATFORM}
PLATFORM_ENV_FILE="$PLATFORM_PATH/launcher/env.sh"

if [ -n "${UMRK_ENV_FILE:-}" ] && [ -f "$UMRK_ENV_FILE" ]; then
    . "$UMRK_ENV_FILE"
elif [ -f "$PLATFORM_ENV_FILE" ]; then
    . "$PLATFORM_ENV_FILE"
fi

SDCARD_PATH=${SDCARD_PATH:-${JAWAKA_SDCARD_ROOT:-$PAK_SDCARD_ROOT}}
if [ -z "${PLATFORM:-}" ]; then
    PLATFORM=$(infer_platform)
fi
UMRK_PLATFORM_PATH=${UMRK_PLATFORM_PATH:-$SDCARD_PATH/.system/leaf/platforms/$PLATFORM}
if [ -z "${UMRK_LAUNCHER_PATH:-}" ]; then
    UMRK_LAUNCHER_PATH=$UMRK_PLATFORM_PATH/launcher
fi
UMRK_BIN_PATH=${UMRK_BIN_PATH:-$UMRK_LAUNCHER_PATH/bin}

find_runner() {
    if [ -n "${JAWAKA_RETROARCH_RUNNER:-}" ] && [ -x "$JAWAKA_RETROARCH_RUNNER" ]; then
        printf '%s\n' "$JAWAKA_RETROARCH_RUNNER"
        return 0
    fi

    for candidate in \
        "$UMRK_BIN_PATH/jawaka-retroarch-runner" \
        "$UMRK_PLATFORM_PATH/launcher/bin/jawaka-retroarch-runner"
    do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    return 1
}

RUNNER=$(find_runner) || {
    echo "jawaka-retroarch-runner not found" >&2
    exit 127
}

export PLATFORM
export SDCARD_PATH
export UMRK_PLATFORM_PATH
export UMRK_LAUNCHER_PATH
export UMRK_BIN_PATH
export JAWAKA_SDCARD_ROOT=$SDCARD_PATH
export JAWAKA_RETROARCH_APP_ROOT=$APP_DIR

exec "$RUNNER" --menu
