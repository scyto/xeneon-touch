# Xeneon Touch

Native touch for the Corsair Xeneon Edge on macOS 27, including 10-finger multi-touch. On Windows, a small tray app fixes
the display and touch mapping: see [windows/README.md](windows/README.md). The rest of this page is about the Mac.

macOS treats the Xeneon Edge's touchscreen as a mouse on your main display. Xeneon Touch makes it a direct-touch
display: touches land on the Xeneon Edge, and macOS gestures (pinch, Mission Control swipes, Show Desktop) work.

Not affiliated with Corsair.

## What's in the box

| Part | Folder | Does |
| --- | --- | --- |
| Driver | `Driver/` | DriverKit driver. Presents the Xeneon Edge's touch controller to macOS as a touchscreen. |
| App | `App/` | Menu bar app. Installs the driver, keeps it configured, fixes the USB-C resolution, recovers the HDMI input, keeps the Dock on the main display. |
| Bridge | `bridge/` | Firmware for a $10 RP2350 board that sits between the Xeneon Edge's USB-C cable and the Mac. Unlocks multi-touch. |
| Windows app | `windows/` | Tray app. Recovers the HDMI input and maps touch to the Xeneon Edge. |
| Tools | `tools/` | Diagnostics and a multi-touch demo. |

## Setups

| Touch scenario | Setup | Cables |
| --- | --- | --- |
| One finger: tap, drag, hold | Single cable | USB-C for video and touch (no bridge needed) |
| 10 fingers and gestures | Dual cables | HDMI for video, USB-C for touch through the Pico bridge |

Why the bridge: the touch controller only sends multi-touch data if the host connects to it in a specific way.
macOS doesn't, and no driver can change that. The bridge connects the right way and passes the data on.
See [docs/how-it-works.md](docs/how-it-works.md).

## Requirements

- macOS 27 on Apple silicon.
- macOS's external touchscreen support turned on (a hidden setting; the app turns it on, Install step 3; manual steps in [docs/how-it-works.md](docs/how-it-works.md#turning-on-touchscreen-support-by-hand)).
- For 10-finger touch (dual cables): a [Waveshare RP2350-USB-A](https://www.waveshare.com/wiki/RP2350-USB-A), a USB-C to USB-A
  adapter, and an HDMI cable.

## Install

1. Download `XeneonTouch-<version>.zip` from [Releases](../../releases), unzip it, and move Xeneon Touch to
   Applications.
2. Open Xeneon Touch. Click the hand icon in the menu bar, then **Settings**.
3. Under macOS, click **Turn On** for external touchscreen support, then restart the Mac.
4. Under Touch driver, click **Install**. Approve it in System Settings › General › Login Items & Extensions ›
   Driver Extensions.
5. The app reconnects the touch device in software so the driver loads. If the Driver line offers
   **Reconnect**, click it.
6. Turn on **Start at login**. The app must run for touch to work.
7. Single-cable setup only: click **Install** under Display, then unplug the Xeneon Edge's USB-C cable, plug it
   back in, and choose 2560 × 720 in System Settings › Displays.

### Testing touch

Click the hand icon › **Test Touch** (or Settings › Test Touch). A full-screen test opens on the Xeneon Edge:
coloured rings show each finger the touch controller reports, a white crosshair shows where macOS clicks, and
the top line counts fingers and names the gesture macOS recognises (pinch, rotate, scroll, long press). Press
Esc or Close to exit.

### Keeping the Dock on the main display

With "Displays have separate Spaces" on, macOS moves a bottom Dock to any display whose bottom edge the pointer
rests on. With the Xeneon Edge below the main display, that happens often. macOS has no setting to pin the Dock,
so the app keeps the pointer a few pixels off the Xeneon Edge's bottom edge (Settings › General › Keep the Dock
on the main display, on by default). No permissions needed.

macOS can still move the Dock to the Xeneon Edge after sleep or a display change. The same setting brings it back:
the app moves the pointer to a part of the main display's bottom edge with no screen below, and the touch driver
pushes it down to summon the Dock there. It runs while the mouse is idle; the menu's Dock row also has a button. No
permissions needed.

### Updating

When a newer driver is in the app, Settings › Touch driver shows **Update**. Click it. The app then reconnects
the touch device in software (a USB re-enumeration) so the new driver loads; no cable unplugging needed. The
Driver line always shows the one next step: Install, approve, restart, Update, Reconnect, or "up to date".

Note: unplugging the Pico bridge also power-cycles the Xeneon Edge. Its HDMI input may then come back with a
placeholder EDID; the app recovers it within about 30 seconds.

> **Early builds:** until Apple approves this project's driver entitlements, releases are development-signed
> and install only on Macs registered to the developer's team. To try it now, build it on a paid Apple Developer
> account you own (see Build). Watch Releases for a Developer ID build.

## Multi-touch bridge

1. Hold **BOOT** on the RP2350-USB-A and plug its USB-C into the Mac. A drive named `RP2350` appears.
2. Copy `xeneon_bridge.uf2` from the release onto it. The board restarts as "Xeneon Touch Bridge".
3. Connect video over HDMI.
4. Connect the Xeneon Edge's USB-C cable to the board's USB-A port (with a USB-C to USB-A adapter), then the board's USB-C port to the Mac.

**Updates:** when the app has newer bridge firmware, the menu says so. Click **Update** in Settings, then hold five fingers still on the Xeneon Edge for 3 seconds when it asks. The hold confirms the update in person.

Details, manual updates and the serial log: [bridge/README.md](bridge/README.md).

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| Touch moves the pointer on the main display | Feature flag missing or driver not installed. Check Settings › Status. |
| Touch dead, Status says "waiting for the display ID" | Start Xeneon Touch. It sends the display ID the driver needs. |
| Touch covers only part of the screen | Over USB-C, install the Display fix. The app also corrects scaling automatically. |
| Xeneon Edge shows as "Non-PnP", 1024 × 768, after a power cut | Known Xeneon Edge firmware bug. The app recovers it in about 30 s. Replugging HDMI also works. |
| Multi-touch stops, single touch still works | Replug the bridge. Read its log (bridge/README.md) and open an issue. |
| Driver line says "Restart the Mac to finish the update" | An older driver version is still loaded. Restart once; later updates need only a replug. |

## Build

```
brew install xcodegen
scripts/build-app.sh build
```

`build-app.sh` generates the Xcode project from `project.yml`. The driver needs a paid Apple Developer account you own, with the DriverKit entitlements enabled for development. Bridge firmware: `bridge/build.sh`. Tests: `scripts/test.sh`.

USB IDs, report layout and driver selectors live in `Shared/XeneonProtocol.h`, used by the driver, app and firmware. `Driver/Info.plist` repeats the USB IDs for matching; `scripts/check-ids.sh` checks they agree.

## Versions

| Branch | Version label | Published as |
| --- | --- | --- |
| `main` | Tag, e.g. `v0.2.0` | Release |
| `dev` | Commit, e.g. `dev-1a2b3c4` | Rolling `dev-build` pre-release |

The label appears in the app (menu and Settings › Versions), the driver log, and the bridge log and USB serial
number. `scripts/version.sh` computes it.

## Contributing

Branch from `dev` and open pull requests against `dev`. `main` only takes pull requests from `dev` for
releases, and release tags (`v*`) can't be moved or deleted.

## License

Copyright (C) 2026 Alex Balcanquall ([@scyto](https://github.com/scyto)).

Licensed under the [GNU General Public License v3.0](LICENSE). You may use, modify and share it. Keep the
copyright notices, and release anything that includes it under the same license.

**Commercial licensing:** to use this code in closed-source software or a product without the GPL's
obligations, ask for a commercial license. Contact [@scyto](https://github.com/scyto).

Contributors agree that their contributions may also be offered under the commercial license.

Third-party components in the bridge firmware keep their own licenses: [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
