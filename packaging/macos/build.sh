#!/usr/bin/env bash
set -euo pipefail

# Build a macOS .app bundle, .zip and .dmg for PokéBot Gen3 on the current Mac
# architecture (arm64 on Apple Silicon, x86_64 on Intel Macs).
#
# Usage (from anywhere):
#   packaging/macos/build.sh
#
# Environment overrides:
#   POKEBOT_VERSION=version     version string baked into the build (default: git describe)
#   POKEBOT_PYTHON=/path/python supported Python interpreter to use for the build venv

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ARCH="$(uname -m)"
WORK_DIR="$ROOT_DIR/build/macos-$ARCH"
OUT_DIR="$ROOT_DIR/dist"
STAGE_DIR="$WORK_DIR/stage"
MGBA_ROOT="$WORK_DIR/home/mgba"
VENV_DIR="$WORK_DIR/venv"
LIBMGBA_BUILD_DIR="build/macos-$ARCH"
APP_NAME="Pokebot-Gen3"

if [ -z "${POKEBOT_VERSION:-}" ]; then
    POKEBOT_VERSION="$(git -C "$ROOT_DIR" describe --tags --always --dirty 2>/dev/null || echo dev)"
fi

echo "==> Building macOS $ARCH app (version: $POKEBOT_VERSION)"

for tool in cmake git rsync codesign iconutil hdiutil ditto sips; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required tool '$tool' is not available." >&2
        exit 1
    fi
done

find_supported_python() {
    if [ -n "${POKEBOT_PYTHON:-}" ]; then
        printf '%s\n' "$POKEBOT_PYTHON"
        return 0
    fi
    local candidate path
    for candidate in python3.13 python3.14 python3.12 python3.11 python3.15 python3; do
        path="$(command -v "$candidate" 2>/dev/null || true)"
        [ -n "$path" ] || continue
        if "$path" -c 'import sys; raise SystemExit(0 if (3, 11) <= sys.version_info[:2] <= (3, 15) else 1)' >/dev/null 2>&1; then
            printf '%s\n' "$path"
            return 0
        fi
    done
    return 1
}

if [ ! -x "$VENV_DIR/bin/python" ]; then
    echo "==> Creating build virtualenv"
    PYTHON_BIN="$(find_supported_python)" || {
        echo "ERROR: no supported Python (3.11-3.15) found. Set POKEBOT_PYTHON." >&2
        exit 1
    }
    "$PYTHON_BIN" -m venv "$VENV_DIR"
fi

if [ ! -f "$VENV_DIR/.pokebot-installed" ]; then
    echo "==> Installing Python requirements and PyInstaller"
    "$VENV_DIR/bin/pip" install --disable-pip-version-check -q --upgrade pip wheel setuptools
    PYTHONPATH="$ROOT_DIR" "$VENV_DIR/bin/python" - <<'PY' > /tmp/pokebot-requirements.txt
import requirements

for module in requirements.required_modules:
    print(module)
PY
    "$VENV_DIR/bin/pip" install --disable-pip-version-check -q \
        -r /tmp/pokebot-requirements.txt "pyinstaller>=6,<7"
    touch "$VENV_DIR/.pokebot-installed"
fi

# ---------------------------------------------------------------------------
# mGBA + libmgba-py (built once and cached in build/macos-<arch>/home/mgba)
# ---------------------------------------------------------------------------
mkdir -p "$MGBA_ROOT"
if [ ! -d "$MGBA_ROOT/src/.git" ]; then
    echo "==> Cloning mGBA 0.10.5"
    rm -rf "$MGBA_ROOT/src"
    git clone -q --depth 1 --branch 0.10.5 https://github.com/mgba-emu/mgba.git "$MGBA_ROOT/src"
fi
if [ ! -d "$MGBA_ROOT/libmgba-py/.git" ]; then
    echo "==> Cloning libmgba-py"
    rm -rf "$MGBA_ROOT/libmgba-py"
    git clone -q https://github.com/hanzi/libmgba-py.git "$MGBA_ROOT/libmgba-py"
fi

# libmgba-py 0.2.0's cdef expects a few symbols that mGBA 0.10.5 only compiles
# when FFmpeg is enabled. The bot does not use eReader or IntList, so exclude
# those declarations from the generated CFFI bindings.
if ! grep -q "IntListCopy" "$MGBA_ROOT/libmgba-py/_builder_blacklisted_lines.h"; then
    cat >> "$MGBA_ROOT/libmgba-py/_builder_blacklisted_lines.h" <<'EOF'

struct EReaderScan* EReaderScanLoadImagePNG(const char* filename);
struct EReaderScan* EReaderScanLoadImage(const void* pixels, unsigned width, unsigned height, unsigned stride);
struct EReaderScan* EReaderScanLoadImageA(const void* pixels, unsigned width, unsigned height, unsigned stride);
struct EReaderScan* EReaderScanLoadImage8(const void* pixels, unsigned width, unsigned height, unsigned stride);
void EReaderScanDestroy(struct EReaderScan*);
bool EReaderScanCard(struct EReaderScan*);
void EReaderScanOutputBitmap(const struct EReaderScan*, void* output, size_t stride);
bool EReaderScanSaveRaw(const struct EReaderScan*, const char* filename, bool strict);
void IntListInit(struct IntList* vector, size_t capacity);
void IntListDeinit(struct IntList* vector);
int* IntListGetPointer(struct IntList* vector, size_t location);
int const* IntListGetConstPointer(const struct IntList* vector, size_t location);
int* IntListAppend(struct IntList* vector);
void IntListClear(struct IntList* vector);
void IntListResize(struct IntList* vector, ssize_t change);
void IntListShift(struct IntList* vector, size_t location, size_t difference);
void IntListUnshift(struct IntList* vector, size_t location, size_t difference);
void IntListEnsureCapacity(struct IntList* vector, size_t capacity);
size_t IntListSize(const struct IntList* vector);
size_t IntListIndex(const struct IntList* vector, const int* member);
void IntListCopy(struct IntList* dest, const struct IntList* src);
EOF
fi

if [ ! -f "$MGBA_ROOT/src/build/libmgba.0.10.5.dylib" ]; then
    echo "==> Building mGBA"
    rm -rf "$MGBA_ROOT/src/build"
    cmake -S "$MGBA_ROOT/src" -B "$MGBA_ROOT/src/build" -G Ninja \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED=ON -DBUILD_STATIC=OFF \
        -DBUILD_QT=OFF -DBUILD_SDL=OFF -DBUILD_SUITE=OFF \
        -DUSE_DEBUGGERS=OFF -DUSE_FFMPEG=OFF -DUSE_DISCORD_RPC=OFF \
        -DUSE_LIBZIP=OFF -DUSE_MINIZIP=OFF -DUSE_SQLITE3=OFF -DUSE_ELF=OFF \
        -DUSE_LUA=OFF -DUSE_LZMA=OFF -DUSE_EPOXY=OFF \
        -DBUILD_GL=OFF -DBUILD_GLES2=OFF -DBUILD_GLES3=OFF -DENABLE_SCRIPTING=OFF \
        -DBUILD_LTO=OFF -DUSE_PNG=OFF
    cmake --build "$MGBA_ROOT/src/build" --target mgba -j4
fi

if [ ! -f "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/_pylib.abi3.so" ]; then
    echo "==> Building libmgba-py"
    (
        cd "$MGBA_ROOT/libmgba-py"
        ln -sfn ../src mgba-src
        rm -rf "$LIBMGBA_BUILD_DIR"
        rm -rf build/temp.macosx-*-cpython-*
        "$VENV_DIR/bin/python" setup.py build --build-lib "$LIBMGBA_BUILD_DIR"
    )
fi

cp "$MGBA_ROOT/src/build/libmgba.0.10.5.dylib" \
    "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/libmgba.0.10.dylib"
if otool -L "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/_pylib.abi3.so" | grep -q "@rpath/libmgba.0.10.dylib"; then
    install_name_tool -change @rpath/libmgba.0.10.dylib @loader_path/libmgba.0.10.dylib \
        "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/_pylib.abi3.so"
fi
codesign --force --sign - \
    "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/_pylib.abi3.so" \
    "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/libmgba.0.10.dylib"

# ---------------------------------------------------------------------------
# cartool (Operator SDK helper)
# ---------------------------------------------------------------------------
mkdir -p "$WORK_DIR/cartool-build"
if [ ! -x "$WORK_DIR/cartool-build/cartool" ]; then
    echo "==> Building cartool"
    cmake -S "$ROOT_DIR/tools/cartool" -B "$WORK_DIR/cartool-build" -DCMAKE_BUILD_TYPE=Release
    cmake --build "$WORK_DIR/cartool-build" --target cartool -j4
fi

# ---------------------------------------------------------------------------
# Prepare staging tree
# ---------------------------------------------------------------------------
echo "==> Preparing staging tree"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
rsync -a \
    --exclude='.git' \
    --exclude='.github' \
    --exclude='.gitattributes' \
    --exclude='build' \
    --exclude='dist' \
    --exclude='mgba' \
    --exclude='packaging' \
    --exclude='plugins' \
    --exclude='pokebot' \
    --exclude='profiles' \
    --exclude='profiles_from_pc' \
    --exclude='roms' \
    --exclude='tests' \
    --exclude='wiki' \
    --exclude='__pycache__' \
    --exclude='*.pyc' \
    --exclude='.last-*' \
    --exclude='*.zip' \
    "$ROOT_DIR/" "$STAGE_DIR/"

cat > "$STAGE_DIR/modules/version.py" <<EOF
pokebot_name = "PokéBot Gen3"
pokebot_version = "${POKEBOT_VERSION}"
EOF

rm -rf "$STAGE_DIR/mgba"
mkdir -p "$STAGE_DIR/mgba"
cp "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/"*.py "$STAGE_DIR/mgba/"
cp "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/_pylib.abi3.so" "$STAGE_DIR/mgba/"
cp "$MGBA_ROOT/libmgba-py/$LIBMGBA_BUILD_DIR/mgba/libmgba.0.10.dylib" "$STAGE_DIR/mgba/"

mkdir -p "$STAGE_DIR/tools/cartool"
cp "$WORK_DIR/cartool-build/cartool" "$STAGE_DIR/tools/cartool/cartool"

# ---------------------------------------------------------------------------
# Application icon
# ---------------------------------------------------------------------------
ICONSET="$WORK_DIR/Pokebot.iconset"
rm -rf "$ICONSET" "$WORK_DIR/Pokebot.icns"
mkdir -p "$ICONSET"
"$VENV_DIR/bin/python" - "$STAGE_DIR" "$ICONSET" <<'PY'
import sys
from pathlib import Path
from PIL import Image

stage = Path(sys.argv[1])
iconset = Path(sys.argv[2])
sprite = stage / "modules" / "web" / "static" / "sprites" / "other" / "Birch.png"
source = Image.open(sprite).convert("RGBA")
for size in (16, 32, 128, 256, 512):
    source.resize((size, size), Image.Resampling.NEAREST).save(iconset / f"icon_{size}x{size}.png")
    source.resize((size * 2, size * 2), Image.Resampling.NEAREST).save(iconset / f"icon_{size}x{size}@2x.png")
PY
iconutil -c icns "$ICONSET" -o "$WORK_DIR/Pokebot.icns"

# ---------------------------------------------------------------------------
# Build with PyInstaller
# ---------------------------------------------------------------------------
echo "==> Running PyInstaller"
cd "$STAGE_DIR"
rm -rf "$WORK_DIR/pyinstaller-dist" "$WORK_DIR/pyinstaller-build"
rm -f "$STAGE_DIR/pokebot.spec"
"$VENV_DIR/bin/pyinstaller" \
    --noconfirm \
    --clean \
    --windowed \
    --name "$APP_NAME" \
    --osx-bundle-identifier "com.alosrafas.pokebot-gen3" \
    --icon "$WORK_DIR/Pokebot.icns" \
    --distpath "$WORK_DIR/pyinstaller-dist" \
    --workpath "$WORK_DIR/pyinstaller-build" \
    --paths "$STAGE_DIR" \
    --collect-submodules modules \
    --hidden-import mgba \
    --hidden-import mgba.arm \
    --hidden-import mgba.audio \
    --hidden-import mgba.core \
    --hidden-import mgba.debugger \
    --hidden-import mgba.gamedata \
    --hidden-import mgba.gb \
    --hidden-import mgba.gba \
    --hidden-import mgba.image \
    --hidden-import mgba.log \
    --hidden-import mgba.memory \
    --hidden-import mgba.png \
    --hidden-import mgba.sm83 \
    --hidden-import mgba.thread \
    --hidden-import mgba.tile \
    --hidden-import mgba.vfs \
    --hidden-import PIL._tkinter_finder \
    --collect-all ttkthemes \
    --collect-all plyer \
    --collect-all showinfm \
    --collect-all _sounddevice_data \
    --add-data "$STAGE_DIR/modules/config/templates:modules/config/templates" \
    --add-data "$STAGE_DIR/modules/data:modules/data" \
    --add-data "$STAGE_DIR/modules/fonts:modules/fonts" \
    --add-data "$STAGE_DIR/modules/web/static:modules/web/static" \
    --add-binary "$STAGE_DIR/mgba/_pylib.abi3.so:mgba" \
    --add-binary "$STAGE_DIR/mgba/libmgba.0.10.dylib:mgba" \
    --add-binary "$STAGE_DIR/tools/cartool/cartool:tools/cartool" \
    --add-data "$STAGE_DIR/tools/cartool/LICENSE.operator-sdk:tools/cartool" \
    --add-data "$STAGE_DIR/LICENSE:." \
    --add-data "$STAGE_DIR/THIRD_PARTY_NOTICES.md:." \
    --add-data "$STAGE_DIR/Readme.md:." \
    "$STAGE_DIR/pokebot.py"

APP="$WORK_DIR/pyinstaller-dist/$APP_NAME.app"
if [ ! -d "$APP" ]; then
    echo "ERROR: PyInstaller did not produce $APP" >&2
    exit 1
fi

# Ad-hoc sign the whole bundle. For distribution to other Macs without Gatekeeper
# warnings this should be replaced with a Developer ID signature + notarization.
echo "==> Signing app bundle (ad-hoc)"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

mkdir -p "$OUT_DIR"
rm -rf "$OUT_DIR/$APP_NAME.app"
cp -R "$APP" "$OUT_DIR/$APP_NAME.app"

ZIP_OUT="$OUT_DIR/${APP_NAME}-${POKEBOT_VERSION}-macos-${ARCH}.zip"
DMG_OUT="$OUT_DIR/${APP_NAME}-${POKEBOT_VERSION}-macos-${ARCH}.dmg"
rm -f "$ZIP_OUT" "$DMG_OUT"

echo "==> Creating ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_OUT"

echo "==> Creating DMG"
DMG_STAGE="$WORK_DIR/dmg"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_OUT" >/dev/null

echo "==> Done:"
echo "    $OUT_DIR/$APP_NAME.app"
echo "    $ZIP_OUT"
echo "    $DMG_OUT"
