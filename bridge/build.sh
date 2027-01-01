#!/usr/bin/env bash
# Builds bridge/xeneon_bridge.uf2 with pinned dependencies (used by CI and locally).
# Needs: cmake, ninja, git, python3, and an arm-none-eabi GCC with newlib (on PATH, or PICO_TOOLCHAIN_PATH set).
set -euo pipefail
cd "$(dirname "$0")"
PICO_SDK_REF=079c6f39023649b154152db30f1d781e884879bc      # pico-sdk 2.3.1
PIO_USB_REF=c55e698a5c2ebd8265668bf8ea9561a087ae9935
TINYUSB_REF=$(cat patches/TINYUSB_BASE)
DEPS=${DEPS:-$PWD/.deps}
mkdir -p "$DEPS"

fetch() {  # fetch <dir> <url> <commit>; skips the network when a cached checkout is already at <commit>
  if [ ! -d "$DEPS/$1/.git" ]; then git init -q "$DEPS/$1" && git -C "$DEPS/$1" remote add origin "$2"; fi
  if [ "$(git -C "$DEPS/$1" rev-parse -q --verify HEAD 2>/dev/null)" = "$3" ]; then
    git -C "$DEPS/$1" checkout -q --force HEAD   # undo the TinyUSB patch from a previous build
  else
    git -C "$DEPS/$1" fetch -q --depth 1 origin "$3"
    git -C "$DEPS/$1" checkout -q --force FETCH_HEAD
  fi
}
fetch pico-sdk https://github.com/raspberrypi/pico-sdk.git "$PICO_SDK_REF"
fetch Pico-PIO-USB https://github.com/sekigon-gonnoc/Pico-PIO-USB.git "$PIO_USB_REF"
fetch tinyusb https://github.com/hathach/tinyusb.git "$TINYUSB_REF"
git -C "$DEPS/tinyusb" apply "$PWD/patches/tinyusb-skip-enum-strings.patch"
git -C "$DEPS/Pico-PIO-USB" apply "$PWD/patches/pio-usb-count-naks.patch"

export PICO_SDK_PATH="$DEPS/pico-sdk" PICO_PIO_USB_PATH="$DEPS/Pico-PIO-USB"
VERSION=${BRIDGE_VERSION:-$(../scripts/version.sh label)}
cmake -B build-ci -G Ninja -DPICO_TINYUSB_PATH="$DEPS/tinyusb" -DCMAKE_BUILD_TYPE=Release -DBRIDGE_VERSION="$VERSION" >/dev/null
ninja -C build-ci
printf '%s\n' "$VERSION" > build-ci/xeneon_bridge.version   # bundled with the app, which offers it as an update
cp build-ci/xeneon_bridge.uf2 "${OUT:-build-ci}/" 2>/dev/null || true
echo "built $(pwd)/build-ci/xeneon_bridge.uf2 ($VERSION)"
