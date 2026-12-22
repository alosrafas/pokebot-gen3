#!/usr/bin/env bash
set -euo pipefail

# Build a Linux AppImage for PokéBot Gen3 using Docker/Colima.
#
# Usage (from anywhere):
#   packaging/linux-appimage/build.sh [arm64|x86_64]
#
# Environment overrides:
#   POKEBOT_TARGET_ARCH=arm64|x86_64   target architecture (default: arm64)
#   POKEBOT_BUILD_IMAGE=image[:tag]    builder image (default: pokebot-linux-<arch>-builder:bookworm)
#   POKEBOT_VERSION=version            version string baked into the build (default: git describe)
#   REBUILD_IMAGE=1                    force rebuilding the builder image

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$ROOT_DIR/dist"

TARGET_ARCH="${1:-${POKEBOT_TARGET_ARCH:-arm64}}"
case "$TARGET_ARCH" in
    arm64|aarch64)
        TARGET_ARCH="arm64"
        DOCKER_PLATFORM="linux/arm64"
        ;;
    x86_64|amd64|x64)
        TARGET_ARCH="x86_64"
        DOCKER_PLATFORM="linux/amd64"
        ;;
    *)
        echo "ERROR: unsupported target architecture '$TARGET_ARCH' (use arm64 or x86_64)." >&2
        exit 2
        ;;
esac

WORK_DIR="$ROOT_DIR/build/linux-$TARGET_ARCH"
BUILDER_IMAGE="${POKEBOT_BUILD_IMAGE:-pokebot-linux-$TARGET_ARCH-builder:bookworm}"

if ! command -v docker >/dev/null 2>&1; then
    echo "ERROR: docker is required to build the Linux $TARGET_ARCH release." >&2
    exit 1
fi
if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker is not running. Start Colima (e.g. 'colima start') and try again." >&2
    exit 1
fi

if [ "${REBUILD_IMAGE:-0}" = "1" ] || ! docker image inspect "$BUILDER_IMAGE" >/dev/null 2>&1; then
    echo "==> Building builder image $BUILDER_IMAGE ($DOCKER_PLATFORM)"
    docker build --platform "$DOCKER_PLATFORM" -t "$BUILDER_IMAGE" "$ROOT_DIR/packaging/linux-appimage"
fi

if [ -z "${POKEBOT_VERSION:-}" ]; then
    POKEBOT_VERSION="$(git -C "$ROOT_DIR" describe --tags --always --dirty 2>/dev/null || echo dev)"
fi

mkdir -p "$WORK_DIR/home/mgba" "$OUT_DIR"

echo "==> Starting Linux $TARGET_ARCH build in Docker (version: $POKEBOT_VERSION)"
docker run --rm --platform "$DOCKER_PLATFORM" \
    -e POKEBOT_VERSION="$POKEBOT_VERSION" \
    -e POKEBOT_TARGET_ARCH="$TARGET_ARCH" \
    -e POKEBOT_BUILD_JOBS="${POKEBOT_BUILD_JOBS:-}" \
    -v "$ROOT_DIR:/src:ro" \
    -v "$WORK_DIR:/work" \
    -v "$WORK_DIR/home/mgba:/home/mgba" \
    -v "$OUT_DIR:/out" \
    "$BUILDER_IMAGE" \
    bash /src/packaging/linux-appimage/build-in-container.sh
