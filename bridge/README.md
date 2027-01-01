# Xeneon Touch Bridge

Firmware for a [Waveshare RP2350-USB-A](https://www.waveshare.com/wiki/RP2350-USB-A). The board sits between the
Xeneon Edge's USB-C cable and the Mac, and unlocks multi-touch.

It connects to the Xeneon Edge's touch controller without reading its string descriptors, sends the multi-touch
switch, and presents the same touch digitizer to the Mac as "Xeneon Touch Bridge". It's for Macs: Windows does multi-touch
without it, but a PC works with it connected too. Why this is needed:
[../docs/how-it-works.md](../docs/how-it-works.md#the-multi-touch-lock).

## Wiring

- Xeneon Edge's USB-C cable → USB-C to USB-A adapter → board's **USB-A** port.
- Board's **USB-C** → Mac.
- Video over HDMI. The Xeneon Edge's USB-C port carries touch only in this setup.

## Flash

1. Hold **BOOT** and plug the board's USB-C into the Mac. A drive named `RP2350` appears.
2. Copy `xeneon_bridge.uf2` from the [latest release](https://github.com/scyto/xeneon-touch/releases) onto it. The board restarts with the firmware.

To update later, use **Update** in the Mac app's Settings (it installs over PICOBOOT, so no drive appears), or **Update the
bridge's firmware** in the Windows app's tray menu (it copies the file onto the drive). Without the app:

1. Find the bridge's serial port: `ls /dev/cu.usbmodem*` (unplug the bridge and compare if there are several).
2. Send `BOOT` to it. Touch pauses. Within 15 s, hold four fingers still on the Xeneon Edge for 3 s (five with v0.2.10 or older). The board restarts as `RP2350`.
3. Copy the new file onto it.

```
printf 'BOOT\n' > /dev/cu.usbmodemXXXX
```

Any program on the Mac can write to the serial port, so `BOOT` alone only arms the update. The bridge counts the fingers from the touch controller's own reports, which nothing on the Mac can produce. Touch pauses while armed, so an update you didn't start is obvious. Only do the hold for an update you started yourself, from Xeneon Touch or with the command above: another program could show its own prompt asking for it.

## Log

The board also shows up as a serial port. Every 5 s it prints a status line:

```
cat /dev/cu.usbmodem*
status: digitizer up, ... 0x0D 1872, other 0, fwd 1872, drop 0, failed 0, ghost-lifts 0, mouse 0, re-switch 0
```

| Field | Meaning |
| --- | --- |
| `digitizer up` | Touch controller found and switched to multi-touch |
| `0x0D` / `fwd` | Multi-touch reports received / sent to the Mac |
| `failed` | USB transfer errors, retried automatically |
| `ghost-lifts` | Times the board lifted fingers after the controller went silent mid-touch |
| `mouse` / `re-switch` | Controller fell back to mouse mode / times the board switched it back |

A second line counts the picture and position requests: `asked` by the computer, `sent` to the Xeneon Edge (the bridge asks for
the position once itself), `acked` by it, its `replies` (also sent when it's turned), and those `returned` to the computer.

The Mac app's Update button sends `UPDATE` instead: the same hold, but the bootloader shows no drive and the app installs over its PICOBOOT interface.

Send `MODE` (a line, like `BOOT`) to resend the multi-touch switch by hand.

## Behaviour

- Supports the Xeneon Edge's internal USB hub. Plugging the Xeneon Edge into a running board works.
- Polls the touch controller's digitizer and mouse interfaces, and the Xeneon Edge's control device.
- Passes picture settings and position between the computer and the control device
  ([requests](../docs/how-it-works.md#picture-settings-and-position)). It refuses all other requests.
- Retries after a failed USB transfer instead of stopping.
- If reports stop for 150 ms with fingers down, sends a lift so macOS keeps no stuck touches.
- If the controller falls back to mouse mode, sends the multi-touch switch again.

## Build

```
./build.sh
```

Fetches pinned copies of the Pico SDK, Pico-PIO-USB and TinyUSB into `.deps`, applies
`patches/tinyusb-skip-enum-strings.patch` (adds `CFG_TUH_ENUM_SKIP_STRINGS`) and
`patches/pio-usb-count-naks.patch` (counts for the log), and builds
`build-ci/xeneon_bridge.uf2`. Needs cmake, ninja and an `arm-none-eabi` GCC with newlib.

The USB-A port uses GPIO12 (D+) and GPIO13 (D−). For another board, pass `-DBRIDGE_HOST_DP_PIN=<n>` (and
`-DBRIDGE_HOST_DMDP=1` if D− is the lower pin) to cmake.

## USB ID

The firmware uses USB ID `1209:5854` from [pid.codes](https://pid.codes) (requested in
[pidcodes PR 1474](https://github.com/pidcodes/pidcodes.github.com/pull/1474)). Firmware up to v0.2.5 used `CAFE:4E58`,
TinyUSB's test ID, which other hobby devices share; v0.2.7 and later don't recognise it. A bridge still on that firmware
needs a manual update (hold BOOT, copy the file).
