#!/usr/bin/env bash
set -euo pipefail

SRC=/src
WORK=/work
MGBA_ROOT=/home/mgba
VERSION="${POKEBOT_VERSION:-dev}"
TARGET_ARCH="${POKEBOT_TARGET_ARCH:-arm64}"
APP_NAME="Pokebot-Gen3"
PY_ARCH="$(python3 -c 'import sysconfig; print(sysconfig.get_platform().split("-", 1)[1])')"
BUILD_JOBS="${POKEBOT_BUILD_JOBS:-$(nproc)}"
LIBMGBA_BUILD_DIR="build/linux-${PY_ARCH}"

echo "==> Building Linux ${TARGET_ARCH} release ${VERSION}"

# ---------------------------------------------------------------------------
# mGBA + libmgba-py (built once and cached in build/linux-<arch>/home/mgba)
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

if [ ! -f "$MGBA_ROOT/src/build/libmgba.so.0.10.5" ]; then
    echo "==> Building mGBA"
    rm -rf "$MGBA_ROOT/src/build"
    cmake -S "$MGBA_ROOT/src" -B "$MGBA_ROOT/src/build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED=ON -DBUILD_STATIC=OFF \
        -DBUILD_QT=OFF -DBUILD_SDL=OFF -DBUILD_SUITE=OFF \
        -DUSE_DEBUGGERS=OFF -DUSE_FFMPEG=OFF -DUSE_DISCORD_RPC=OFF \
        -DUSE_LIBZIP=OFF -DUSE_MINIZIP=OFF -DUSE_SQLITE3=OFF -DUSE_ELF=OFF \
        -DUSE_LUA=OFF -DUSE_LZMA=OFF -DUSE_EPOXY=OFF \
        -DBUILD_GL=OFF -DBUILD_GLES2=OFF -DBUILD_GLES3=OFF -DENABLE_SCRIPTING=OFF \
        -DBUILD_LTO=OFF
    cmake --build "$MGBA_ROOT/src/build" --target mgba -j"$BUILD_JOBS"
fi

if [ ! -f "$MGBA_ROOT/libmgba-py/${LIBMGBA_BUILD_DIR}/mgba/_pylib.abi3.so" ]; then
    echo "==> Building libmgba-py (${PY_ARCH})"
    (
        cd "$MGBA_ROOT/libmgba-py"
        rm -rf "${LIBMGBA_BUILD_DIR}" build/temp.linux-"${PY_ARCH}"-cpython-*
        BUILD_DIR=build python3 setup.py build --build-lib "${LIBMGBA_BUILD_DIR}"
    )
fi

# ---------------------------------------------------------------------------
# cartool (Operator SDK helper)
# ---------------------------------------------------------------------------
mkdir -p "$WORK/cartool-build"
if [ ! -x "$WORK/cartool-build/cartool" ]; then
    echo "==> Building cartool"
    cmake -S "$SRC/tools/cartool" -B "$WORK/cartool-build" -DCMAKE_BUILD_TYPE=Release
    cmake --build "$WORK/cartool-build" --target cartool -j"$BUILD_JOBS"
fi

# ---------------------------------------------------------------------------
# Python packaging environment
# ---------------------------------------------------------------------------
if [ ! -x "$WORK/venv/bin/python" ]; then
    echo "==> Creating build virtualenv"
    python3 -m venv "$WORK/venv"
fi
if [ ! -f "$WORK/venv/.pokebot-installed" ]; then
    echo "==> Installing Python requirements and PyInstaller"
    "$WORK/venv/bin/pip" install --disable-pip-version-check -q --upgrade pip wheel setuptools
    PYTHONPATH="$SRC" "$WORK/venv/bin/python" - <<'PY' > /tmp/pokebot-requirements.txt
import requirements

for module in requirements.required_modules:
    print(module)
PY
    "$WORK/venv/bin/pip" install --disable-pip-version-check -q \
        -r /tmp/pokebot-requirements.txt "pyinstaller>=6,<7"
    touch "$WORK/venv/.pokebot-installed"
fi

# ---------------------------------------------------------------------------
# Prepare staging tree
# ---------------------------------------------------------------------------
echo "==> Preparing staging tree"
rm -rf "$WORK/stage"
mkdir -p "$WORK/stage"
tar -C "$SRC" -cf - \
    --exclude='./.git' \
    --exclude='./.github' \
    --exclude='./.gitattributes' \
    --exclude='./build' \
    --exclude='./dist' \
    --exclude='./mgba' \
    --exclude='./packaging' \
    --exclude='./plugins' \
    --exclude='./pokebot' \
    --exclude='./profiles' \
    --exclude='./profiles_from_pc' \
    --exclude='./roms' \
    --exclude='./tests' \
    --exclude='./wiki' \
    --exclude='__pycache__' \
    --exclude='*.pyc' \
    --exclude='.last-*' \
    --exclude='*.zip' \
    . | tar -C "$WORK/stage" -xf -

cat > "$WORK/stage/modules/version.py" <<EOF
pokebot_name = "PokéBot Gen3"
pokebot_version = "${VERSION}"
EOF

rm -rf "$WORK/stage/mgba"
mkdir -p "$WORK/stage/mgba"
cp "$MGBA_ROOT/libmgba-py/${LIBMGBA_BUILD_DIR}/mgba/"*.py "$WORK/stage/mgba/"
cp "$MGBA_ROOT/libmgba-py/${LIBMGBA_BUILD_DIR}/mgba/_pylib.abi3.so" "$WORK/stage/mgba/"
chmod +x "$WORK/stage/mgba/_pylib.abi3.so"
patchelf --set-rpath '$ORIGIN' "$WORK/stage/mgba/_pylib.abi3.so"
cp "$MGBA_ROOT/src/build/libmgba.so.0.10.5" "$WORK/stage/mgba/libmgba.so.0.10"

mkdir -p "$WORK/stage/tools/cartool"
cp "$WORK/cartool-build/cartool" "$WORK/stage/tools/cartool/cartool"
chmod +x "$WORK/stage/tools/cartool/cartool"

# ---------------------------------------------------------------------------
# Build with PyInstaller
# ---------------------------------------------------------------------------
echo "==> Running PyInstaller"
cd "$WORK/stage"
rm -rf "$WORK/pyinstaller-dist" "$WORK/pyinstaller-build"
rm -f "$WORK/stage/pokebot.spec"
export LD_LIBRARY_PATH="$WORK/stage/mgba:${LD_LIBRARY_PATH:-}"
"$WORK/venv/bin/pyinstaller" \
    --noconfirm \
    --clean \
    --onedir \
    --name pokebot \
    --distpath "$WORK/pyinstaller-dist" \
    --workpath "$WORK/pyinstaller-build" \
    --paths "$WORK/stage" \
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
    --add-data "$WORK/stage/modules/config/templates:modules/config/templates" \
    --add-data "$WORK/stage/modules/data:modules/data" \
    --add-data "$WORK/stage/modules/fonts:modules/fonts" \
    --add-data "$WORK/stage/modules/web/static:modules/web/static" \
    --add-binary "$WORK/stage/mgba/libmgba.so.0.10:mgba" \
    --add-binary "$WORK/stage/tools/cartool/cartool:tools/cartool" \
    --add-data "$WORK/stage/tools/cartool/LICENSE.operator-sdk:tools/cartool" \
    --add-data "$WORK/stage/LICENSE:." \
    --add-data "$WORK/stage/THIRD_PARTY_NOTICES.md:." \
    --add-data "$WORK/stage/Readme.md:." \
    "$WORK/stage/pokebot.py"

# ---------------------------------------------------------------------------
# Assemble AppDir
# ---------------------------------------------------------------------------
echo "==> Assembling AppDir"
APPDIR="$WORK/AppDir"
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" "$APPDIR/usr/share/applications"
mkdir -p "$APPDIR/usr/share/icons/hicolor/256x256/apps"
cp -a "$WORK/pyinstaller-dist/pokebot/." "$APPDIR/usr/bin/"

# Some libraries are loaded via ctypes (libportaudio) or have dependencies that
# PyInstaller does not collect on Linux (Tk/X11). Copy those libraries and their
# non-glibc dependency closure into the AppDir and pick them up via AppRun.
skip_lib() {
    case "$(basename "$1")" in
        libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|ld-linux*.so.*|linux-vdso*)
            return 0 ;;
        *)
            return 1 ;;
    esac
}
copy_lib_closure() {
    local -a pending=("$@")
    while [ "${#pending[@]}" -gt 0 ]; do
        local lib="${pending[0]}"
        pending=("${pending[@]:1}")
        local path
        if [ -f "$lib" ]; then
            path="$lib"
        else
            path="$(ldconfig -p | awk -v lib="$lib" '$1 == lib { print $NF; exit }')"
        fi
        if [ -z "$path" ] || [ ! -f "$path" ]; then
            echo "WARNING: library not found: $lib" >&2
            continue
        fi
        if skip_lib "$path"; then
            continue
        fi
        local base
        base="$(basename "$path")"
        if [ ! -e "$APPDIR/usr/lib/$base" ]; then
            cp -L "$path" "$APPDIR/usr/lib/$base"
        fi
        while read -r dep; do
            [ -n "$dep" ] || continue
            if skip_lib "$dep"; then
                continue
            fi
            if [ ! -e "$APPDIR/usr/lib/$(basename "$dep")" ]; then
                pending+=("$dep")
            fi
        done < <(ldd "$path" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i ~ /^\//) print $i}')
    done
}
TK_LIB="$(ldconfig -p | awk '$1 == "libtk8.6.so" { print $NF; exit }')"
TCL_LIB="$(ldconfig -p | awk '$1 == "libtcl8.6.so" { print $NF; exit }')"
BLT_LIB="$(ldconfig -p | awk '$1 == "libBLT.2.5.so.8.6" { print $NF; exit }')"
copy_lib_closure \
    libportaudio.so.2 \
    "${TK_LIB}" \
    "${TCL_LIB}" \
    "${BLT_LIB}"

# ALSA's configuration data is required as soon as libportaudio is loaded.
cp -a /usr/share/alsa "$APPDIR/usr/share/alsa"

# Bundle fonts/fontconfig so Tk can create its default fonts on minimal systems.
mkdir -p "$APPDIR/usr/share/fonts" "$APPDIR/etc/fonts"
cp -rL /usr/share/fonts/truetype/dejavu "$APPDIR/usr/share/fonts/"
cp -rL /etc/fonts/conf.d "$APPDIR/etc/fonts/conf.d"

# Include copyright/licence notices for the bundled Debian runtime libraries.
mkdir -p "$APPDIR/usr/share/doc/pokebot-third-party"
for pkg in libportaudio2 libasound2 libtk8.6 libtcl8.6 blt libx11-6 libxft2 \
           libfontconfig1 libfreetype6 libxcb1 libjack-jackd2-0 libdb5.3 \
           libstdc++6 libgcc-s1 libpng16-16 zlib1g fonts-dejavu-core; do
    if [ -f "/usr/share/doc/$pkg/copyright" ]; then
        cp "/usr/share/doc/$pkg/copyright" "$APPDIR/usr/share/doc/pokebot-third-party/$pkg.txt"
    fi
done

# Generate a 256x256 application icon from the bundled sprites.
"$WORK/venv/bin/python" - "$WORK/stage" "$APPDIR/pokebot.png" <<'PY'
import sys
from pathlib import Path
from PIL import Image

stage = Path(sys.argv[1])
out = Path(sys.argv[2])
sprite = stage / "modules" / "web" / "static" / "sprites" / "other" / "Birch.png"
image = Image.open(sprite).convert("RGBA")
image = image.resize((256, 256), Image.Resampling.NEAREST)
image.save(out)
PY
cp "$APPDIR/pokebot.png" "$APPDIR/usr/share/icons/hicolor/256x256/apps/pokebot.png"

cat > "$APPDIR/pokebot.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Pokebot Gen3
Comment=Pokemon Gen3 shiny hunting bot
Exec=pokebot
Icon=pokebot
Terminal=false
Categories=Game;Emulator;
EOF
cp "$APPDIR/pokebot.desktop" "$APPDIR/usr/share/applications/pokebot.desktop"

chmod -R a+rX "$APPDIR"
cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export PATH="$HERE/usr/bin:${PATH}"
export LD_LIBRARY_PATH="$HERE/usr/lib:$HERE/usr/bin/_internal:$HERE/usr/bin/_internal/mgba:${LD_LIBRARY_PATH:-}"
export ALSA_CONFIG_DIR="$HERE/usr/share/alsa"
export ALSA_CONFIG_PATH="$HERE/usr/share/alsa/alsa.conf"
export PYTHONNOUSERSITE=1
CACHE_ROOT="${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/pokebot-gen3"
mkdir -p "$CACHE_ROOT/fontconfig"
FONTCONFIG_FILE="$CACHE_ROOT/fonts.conf"
cat > "$FONTCONFIG_FILE" <<FONTCONFIG
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$HERE/usr/share/fonts</dir>
  <dir>/usr/share/fonts</dir>
  <dir>/usr/local/share/fonts</dir>
  <dir prefix="xdg">fonts</dir>
  <cachedir>$CACHE_ROOT/fontconfig</cachedir>
  <include ignore_missing="yes">$HERE/etc/fonts/conf.d</include>
</fontconfig>
FONTCONFIG
export FONTCONFIG_FILE
exec "$HERE/usr/bin/pokebot" "$@"
EOF
chmod +x "$APPDIR/AppRun"

# ---------------------------------------------------------------------------
# Build AppImage
# ---------------------------------------------------------------------------
TOOLS_DIR="$WORK/tools"
mkdir -p "$TOOLS_DIR"
RUNTIME="$TOOLS_DIR/type2-runtime-${PY_ARCH}"
if [ ! -s "$RUNTIME" ]; then
    echo "==> Downloading AppImage type2 runtime (${PY_ARCH})"
    curl -fsSL -o "$RUNTIME" \
        "https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-${PY_ARCH}"
fi

mkdir -p /out
OUTPUT="/out/${APP_NAME}-${VERSION}-linux-${TARGET_ARCH}.AppImage"
echo "==> Packaging ${OUTPUT}"
rm -f "$OUTPUT"
rm -f "$WORK/payload.squashfs"
mksquashfs "$APPDIR" "$WORK/payload.squashfs" \
    -root-owned -no-xattrs -noappend -comp gzip -b 131072 -quiet
cat "$RUNTIME" "$WORK/payload.squashfs" > "$OUTPUT"
chmod +x "$OUTPUT"
echo "==> Done: $OUTPUT"
