#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

VENV_DIR="$SCRIPT_DIR/pokebot"
VENV_PYTHON="$VENV_DIR/bin/python"
REQUIREMENTS_STAMP="$SCRIPT_DIR/.last-requirements-check"

find_supported_python() {
    local candidate path
    for candidate in python3.14 python3.13 python3.12 python3.11 python3 python; do
        path="$(command -v "$candidate" 2>/dev/null || true)"
        [ -n "$path" ] || continue
        if "$path" -c 'import sys; raise SystemExit(0 if (3, 11) <= sys.version_info[:2] <= (3, 15) else 1)' >/dev/null 2>&1; then
            printf '%s\n' "$path"
            return 0
        fi
    done
    return 1
}

venv_matches_platform() {
    [ -x "$VENV_PYTHON" ] || return 1

    local info
    info="$("$VENV_PYTHON" -c '
import os, platform, sys
supported = (3, 11) <= sys.version_info[:2] <= (3, 15)
print(platform.system())
print(platform.machine())
print("1" if supported else "0")
print(os.path.realpath(sys.prefix))
' 2>/dev/null)" || return 1

    local venv_os venv_arch venv_supported venv_prefix
    {
        IFS= read -r venv_os
        IFS= read -r venv_arch
        IFS= read -r venv_supported
        IFS= read -r venv_prefix
    } <<< "$info"

    local expected_os expected_prefix
    case "$(uname -s)" in
        Darwin) expected_os="Darwin" ;;
        Linux) expected_os="Linux" ;;
        MINGW*|MSYS*|CYGWIN*) expected_os="Windows" ;;
        *) expected_os="$(uname -s)" ;;
    esac
    expected_prefix="$(cd -- "$VENV_DIR" 2>/dev/null && pwd -P)" || return 1

    [ "$venv_os" = "$expected_os" ] || return 1
    [ "$venv_arch" = "$(uname -m)" ] || return 1
    [ "$venv_supported" = "1" ] || return 1
    [ "$venv_prefix" = "$expected_prefix" ] || return 1
    "$VENV_PYTHON" -m pip --version >/dev/null 2>&1 || return 1
}

ensure_venv() {
    if venv_matches_platform; then
        return 0
    fi

    if [ -d "$VENV_DIR" ]; then
        echo "Existing virtual environment does not match this platform ($(uname -s) $(uname -m)); recreating it..."
    else
        echo "Creating virtual environment..."
    fi

    local base_python
    if ! base_python="$(find_supported_python)"; then
        echo "ERROR: No supported Python interpreter (3.11 - 3.15) was found." >&2
        exit 1
    fi

    rm -rf -- "$VENV_DIR"
    "$base_python" -m venv "$VENV_DIR"

    # Make sure the new virtual environment gets its requirements installed.
    rm -f -- "$REQUIREMENTS_STAMP"
}

mgba_matches_platform() {
    local mgba_lib="$SCRIPT_DIR/mgba/_pylib.abi3.so"
    if [ ! -d "$SCRIPT_DIR/mgba" ]; then
        return 1
    fi
    if [ ! -f "$mgba_lib" ]; then
        return 1
    fi

    "$VENV_PYTHON" - "$mgba_lib" <<'PY'
import platform
import sys

with open(sys.argv[1], "rb") as file:
    magic = file.read(4)

system = platform.system()
if system == "Linux":
    ok = magic == b"\x7fELF"
elif system == "Darwin":
    ok = magic in {
        b"\xfe\xed\xfa\xce",
        b"\xce\xfa\xed\xfe",
        b"\xfe\xed\xfa\xcf",
        b"\xcf\xfa\xed\xfe",
        b"\xca\xfe\xba\xbe",
        b"\xbe\xba\xfe\xca",
    }
elif system == "Windows":
    ok = magic[:2] == b"MZ"
else:
    ok = True

raise SystemExit(0 if ok else 1)
PY
}

ensure_mgba() {
    if ! mgba_matches_platform; then
        if [ -d "$SCRIPT_DIR/mgba" ]; then
            echo "The libmgba bindings do not match this platform ($(uname -s) $(uname -m)); removing them so they can be re-downloaded..."
            rm -rf -- "$SCRIPT_DIR/mgba"
        fi
        rm -f -- "$REQUIREMENTS_STAMP"
    fi
}

ensure_venv
ensure_mgba

exec "$VENV_PYTHON" "$SCRIPT_DIR/pokebot.py" "$@"
