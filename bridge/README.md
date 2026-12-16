# Xeneon Touch Bridge (RP2350)

Firmware for a Waveshare RP2350-USB-A that sits between the Xeneon Edge's touch cable and the Mac.
It enumerates the touch controller (27C0:0859) without reading string descriptors, which makes the
controller send 10-finger reports (0x0D) (see https://github.com/hathach/tinyusb/issues/4346). It then
presents the same digitizer to the Mac as `CAFE:4E58` "Xeneon Touch Bridge" and forwards each report.
The XeneonTouch driver (v8+) matches the bridge and turns the reports into native macOS touches.

## Wiring

- Xeneon touch USB-C -> (USB-C to USB-A adapter or cable) -> bridge USB-A port.
- Bridge USB-C -> Mac.
- Plug the Xeneon into the bridge **before** plugging the bridge into the Mac. Waveshare's FAQ says
  PIO-USB host hot-plug on this board needs resistor R13 removed; if you replug the Xeneon, replug the
  bridge too.

## Flashing

1. Hold the BOOT button on the bridge and plug it into the Mac. A drive named `RP2350` appears.
2. Copy `xeneon_bridge.uf2` onto it. The board reboots into the bridge firmware.

## Log

The bridge also appears as a serial port (`/dev/cu.usbmodem*`). It logs mount events, the feature
replies (`get feature 0x0a: ... 0a 0f`), the first 0x0D reports, and a status line every 5 s
(`0x0D` count rising when you touch = multi-touch unlocked).

```
screen /dev/cu.usbmodem* 115200
```

## Building

Needs the Arm GNU toolchain, pico-sdk, Pico-PIO-USB and TinyUSB with `patches/tinyusb-skip-enum-strings.patch`
applied (base commit in `patches/TINYUSB_BASE`).

```
export PICO_SDK_PATH=~/tools/pico-sdk PICO_PIO_USB_PATH=~/tools/Pico-PIO-USB \
       PICO_TOOLCHAIN_PATH=~/tools/arm-gnu-toolchain-16.2.rel1-darwin-arm64-arm-none-eabi
cmake -B build -G Ninja -DPICO_TINYUSB_PATH=$HOME/tools/tinyusb
ninja -C build
```

The USB-A port's D+ is GPIO12 (D- GPIO13), from Waveshare's demo (`PIO_USB_DP_PIN_DEFAULT 12`).
Override with `-DBRIDGE_HOST_DP_PIN=n` in `CMAKE_C_FLAGS` for another board.
