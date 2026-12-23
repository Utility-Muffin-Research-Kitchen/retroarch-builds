#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/output/mlp1}"
BINARY="${BINARY:-$OUTPUT_DIR/bin/retroarch}"
BUILD_MANIFEST="${BUILD_MANIFEST:-$OUTPUT_DIR/build-manifest.json}"

if [[ ! -x "$BINARY" ]]; then
    echo "missing executable MLP1 RetroArch binary: $BINARY" >&2
    exit 1
fi

if [[ ! -f "$BUILD_MANIFEST" ]]; then
    echo "missing MLP1 build manifest: $BUILD_MANIFEST" >&2
    echo "run ./build-mlp1.sh before the command smoke check" >&2
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 is required to inspect $BUILD_MANIFEST" >&2
    exit 1
fi

manifest_report="$(python3 - "$BUILD_MANIFEST" "$BINARY" <<'PY'
import json
import sys
from pathlib import Path

manifest_path = Path(sys.argv[1])
manifest = json.loads(manifest_path.read_text())
flags = set(manifest.get("configure_flags", []))
missing = sorted({"--enable-networking", "--enable-command"} - flags)

if missing:
    print(
        f"manifest is missing command-capable configure flags: {', '.join(missing)}",
        file=sys.stderr,
    )
    sys.exit(1)

patch_controls = manifest.get("patch_controls", {})
patch_set = patch_controls.get("MLP1_PATCH_SET", "")
patches_applied = manifest.get("patches_applied", [])

# Derived from the set rather than enumerated, so this check does not have to be
# updated every time the canonical patch set gains an entry. It previously knew
# only "" and "command-menu" and rejected the real six-entry set outright.
PATCH_PATHS = {
    "portrait-rotation": "common/0002-portrait-panel-landscape-rotation.patch",
    "command-menu": "mlp1/0001-command-menu-commands.patch",
    "jawaka-load-content": "mlp1/0002-jawaka-load-content-command.patch",
    "controller-bindings": "mlp1/0003-controller-only-bindings-ui.patch",
    "record-scale-clamp": "mlp1/0005-record-scale-clamp.patch",
    "record-indicator": "mlp1/0006-recording-indicator.patch",
    "wayland-swap-interval": "mlp1/0007-wayland-swap-interval.patch",
    "sdl-gl-attributes": "mlp1/0008-sdl-gl-apply-attributes-after-video-init.patch",
    "hotkey-poll-block": "mlp1/0009-hotkey-block-at-poll.patch",
    "get-status-system-id": "mlp1/0010-get-status-null-system-id.patch",
    "rcheevos-long-chains": "mlp1/0011-rcheevos-long-memref-chains.patch",
}

entries = [name for name in patch_set.split(",") if name]
unknown = sorted(set(entries) - set(PATCH_PATHS))
if unknown:
    print(f"manifest has unknown MLP1_PATCH_SET entries: {', '.join(unknown)}",
          file=sys.stderr)
    sys.exit(1)

expected_patches = [PATCH_PATHS[name] for name in entries]
if patches_applied != expected_patches:
    print(
        "manifest patch list mismatch: "
        f"expected {expected_patches}, got {patches_applied}",
        file=sys.stderr,
    )
    sys.exit(1)

print("manifest_ok: command-capable MLP1 build flags are present")
if "command-menu" in entries:
    print("manifest_ok: command-menu patch set is present")

    # A build must not be able to claim command-menu while omitting the
    # namespaced shader replies. The prefix is the capability probe Jawaka
    # uses, so its absence has to fail here rather than at runtime.
    binary = Path(sys.argv[2])
    blob = binary.read_bytes()
    required = [
        b"JAWAKA_GET_SHADER",
        b"JAWAKA_SET_SHADER",
        b"JAWAKA_CLEAR_SHADER",
        b"JAWAKA_SAVE_SHADER_PRESET",
        b"JAWAKA_REMOVE_SHADER_PRESET",
        b"JAWAKA_SHADER ",
    ]
    absent = [token.decode().strip() for token in required if token not in blob]
    if absent:
        print(
            "binary claims command-menu but is missing the namespaced shader "
            f"commands: {', '.join(absent)}",
            file=sys.stderr,
        )
        sys.exit(1)
    if b"SET_SHADER" not in blob:
        print("binary is missing upstream SET_SHADER", file=sys.stderr)
        sys.exit(1)
    print("manifest_ok: namespaced shader commands and upstream SET_SHADER present")

    # Jawaka's power-hold save probes GET_STATE_SAVE_INFO and relies on the
    # TMP_READY reply; a command-menu build without them must not ship.
    sync_required = [
        b"GET_STATE_SAVE_INFO 1 %llu %d",
        b"SAVE_STATE_SYNC %s TMP_READY %llu %s",
        b"SAVE_STATE_SYNC %s ERROR %s",
    ]
    sync_absent = [token.decode() for token in sync_required if token not in blob]
    if sync_absent:
        print(
            "binary claims command-menu but is missing the power-hold sync save "
            f"replies: {', '.join(sync_absent)}",
            file=sys.stderr,
        )
        sys.exit(1)
    print("manifest_ok: power-hold sync save commands present")

    # Jawaka's boot resume accepts only a LOAD_STATE_SYNC OK as proof that the
    # recorded state is running; without the command it never boot-launches.
    load_required = [
        b"LOAD_STATE_SYNC %s OK %llu",
        b"LOAD_STATE_SYNC %s ERROR %s",
        b"LOAD_STATE_SYNC - ERROR BAD_ARGS",
    ]
    load_absent = [token.decode() for token in load_required if token not in blob]
    if load_absent:
        print(
            "binary claims command-menu but is missing the boot-resume sync load "
            f"replies: {', '.join(load_absent)}",
            file=sys.stderr,
        )
        sys.exit(1)
    print("manifest_ok: boot-resume sync load command present")
    print(
        "device_required: launch this binary on MLP1 and send "
        "GET_INFO, GET_STATE_SLOT, SET_STATE_SLOT, SAVE_STATE_SLOT, "
        "GET_DISK_COUNT, GET_DISK_SLOT, SET_DISK_SLOT, GET_PATH savestate, "
        "PAUSE, UNPAUSE, MENU_TOGGLE, RESET, QUIT over the RetroArch command interface"
    )
    print(
        "device_required: also exercise JAWAKA_GET_SHADER, JAWAKA_SET_SHADER "
        "(valid, missing, unsupported and unlinkable presets), "
        "JAWAKA_CLEAR_SHADER, and JAWAKA_SAVE/REMOVE_SHADER_PRESET for each of "
        "GAME|PARENT|CORE|GLOBAL plus one unknown scope"
    )
    print(
        "device_required: also exercise GET_STATE_SAVE_INFO and SAVE_STATE_SYNC "
        "(TMP_READY, LATE, TOO_LARGE, BAD_ARGS, existing temporary name)"
    )
    print(
        "device_required: also exercise LOAD_STATE_SYNC on a qualified game core "
        "(OK after a power-hold save, missing slot 99, truncated slot 99)"
    )
    print("run_load_state_sync_smoke")
else:
    print("manifest_ok: clean upstream command build has no MLP1 patches")
    print("device_required: launch this binary on MLP1 and send GET_STATUS, PAUSE_TOGGLE, MENU_TOGGLE, QUIT over the RetroArch command interface")

if "get-status-system-id" in entries:
    print("run_get_status_smoke")
PY
)"
grep -v -e '^run_load_state_sync_smoke$' -e '^run_get_status_smoke$' <<< "$manifest_report"

# A command-menu build also has to apply a state through LOAD_STATE_SYNC, not
# just carry its strings: run the binary against a test core.
if grep -qx 'run_load_state_sync_smoke' <<< "$manifest_report"; then
    BINARY="$BINARY" "$SCRIPT_DIR/smoke-mlp1-load-state-sync.sh"
fi

# GET_STATUS must answer for a core whose .info has no systemid; jawakad sends
# it on every in-game Menu tap.
if grep -qx 'run_get_status_smoke' <<< "$manifest_report"; then
    BINARY="$BINARY" "$SCRIPT_DIR/smoke-mlp1-get-status.sh"
fi
