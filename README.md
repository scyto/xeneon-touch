# Xeneon Touch

Native touch, including 10-finger multi-touch, for the Corsair Xeneon Edge on macOS 27.

- **Driver** (`Driver/`): a DriverKit HID event service that presents the Xeneon's touch controller to
  macOS as a direct-touch display (uses macOS 27's external touchscreen support).
- **App** (`App/`): menu bar app that installs the driver, tells it which display the Xeneon is, scales
  touch to the display's native mode, installs the optional USB-C resolution fix, and recovers the
  Xeneon's HDMI input when it comes up with a placeholder EDID.
- **Bridge** (`bridge/`): firmware for a Waveshare RP2350-USB-A that sits on the touch cable and unlocks
  the controller's multi-touch mode, which macOS's USB enumeration otherwise keeps locked.
- **Tools** (`tools/`): HID/USB diagnostics, a multi-touch demo, calibration helpers.

## Setups

| Setup | Cables | Touch |
| --- | --- | --- |
| Single cable | 1 × USB-C (video + touch) | One finger (tap, drag, hold) |
| Multi-touch | HDMI for video + USB-C touch through the Pico bridge | 10 fingers, pinch, gestures |

Requires macOS 27 with the external-touchscreen feature flag enabled. Not affiliated with Corsair.
