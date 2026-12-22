#!/usr/bin/env bash
set -euo pipefail

# Build a Linux arm64 AppImage for PokéBot Gen3 using Docker/Colima.
#
# Usage (from anywhere):
#   packaging/linux-appimage/build.sh
#
# Environment overrides:
#   POKEBOT_BUILD_IMAGE=image[:tag]   builder image (default: pokebot-linux-arm64-builder:bookworm)
#   POKEBOT_VERSION=version           version string baked into the build (default: git describe)
#   REBUILD_IMAGE=1                   force rebuilding the builder image

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_DIR="$ROOT_DIR/build/linux-arm64"
OUT_DIR="$ROOT_DIR/dist"
BUILDER_IMAGE="${POKEBOT_BUILD_IMAGE:-pokebot-linux-arm64-builder:bookworm}"

if ! command -v docker >/dev/null 2>&1; then
    echo "ERROR: docker is required to build the Linux arm64 release." >&2
    exit 1
fi
if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker is not running. Start Colima (e.g. 'colima start') and try again." >&2
    exit 1
fi

if [ "${REBUILD_IMAGE:-0}" = "1" ] || ! docker image inspect "$BUILDER_IMAGE" >/dev/null 2>&1; then
    echo "==> Building builder image $BUILDER_IMAGE"
    docker build --platform linux/arm64 -t "$BUILDER_IMAGE" "$ROOT_DIR/packaging/linux-appimage"
fi

if [ -z "${POKEBOT_VERSION:-}" ]; then
    POKEBOT_VERSION="$(git -C "$ROOT_DIR" describe --tags --always --dirty 2>/dev/null || echo dev)"
fi

mkdir -p "$WORK_DIR" "$OUT_DIR"

echo "==> Starting Linux arm64 build in Docker (version: $POKEBOT_VERSION)"
docker run --rm --platform linux/arm64 \
    -e POKEBOT_VERSION="$POKEBOT_VERSION" \
    -v "$ROOT_DIR:/src:ro" \
    -v "$WORK_DIR:/work" \
    -v "$ROOT_DIR/build/linux-arm64/home/mgba:/home/mgba" \
    -v "$OUT_DIR:/out" \
    "$BUILDER_IMAGE" \
    bash /src/packaging/linux-appimage/build-in-container.sh
