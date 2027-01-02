# Xeneon Touch

Makes the touchscreen and display of the Corsair Xeneon Edge work properly on Macs and Windows PCs. Each has its own app.

| | Mac | Windows |
| --- | --- | --- |
| **Guide** | [Xeneon Touch for Mac](docs/mac.md) | [Xeneon Touch for Windows](docs/windows.md) |
| **Status** | Early builds, for Macs registered to the developer's team | In testing, not released yet |
| **Needs** | macOS 27 on Apple silicon | Windows 11 |
| **What it is** | Menu bar app and touch driver | Tray app, no driver |
| **Touch** | Makes touch land on the Xeneon Edge, with macOS gestures | Points Windows' own touch at the Xeneon Edge |
| **10-finger touch** | Needs the [Pico bridge](bridge/README.md) (a $10 board) | Built into Windows, no bridge needed |
| **Wrong resolution after losing power (HDMI)** | Resets the HDMI input, usually within a minute | Corrects it in Windows, a few seconds after the first time |
| **Wrong resolution over USB-C** | Display fix in the app | Not tested yet |
| **Keeps the Dock on the main display** | Yes | Not needed |
| **Turns the display on when the system leaves it off** | No | Yes |
| **Download** | `XeneonTouch-<version>.zip` | `XeneonTouch-Windows-<version>.zip` |

Not affiliated with Corsair.

## What's in the repository

| Folder | For | What it is |
| --- | --- | --- |
| `App/` | Mac | Menu bar app |
| `Driver/` | Mac | DriverKit touch driver |
| `windows/` | Windows | Tray app and its tests |
| `bridge/` | Mac | Firmware for the Pico bridge. A PC doesn't need it, but works with it connected. |
| `tools/` | Mac | Diagnostics and a multi-touch demo |
| `Shared/` | Both | USB and display IDs |
| `docs/` | Both | The guides, [how it works](docs/how-it-works.md) and release notes |

`Shared/XeneonProtocol.h` holds the USB IDs, report layout and driver selectors for the driver, Mac app and firmware.
`Driver/Info.plist` and the Windows app repeat the IDs; `scripts/check-ids.sh` and the Windows tests check they agree.

To build: [Mac](docs/mac.md#build), [Windows](docs/windows.md#build), [bridge](bridge/README.md#build).

## Versions

| Branch | Version label | Published as |
| --- | --- | --- |
| `main` | Tag, e.g. `v0.2.0` | Release |
| `dev` | Commit, e.g. `dev-1a2b3c4` | Pre-releases `mac-dev-1a2b3c4` and `windows-dev-1a2b3c4`; the newest two are kept |

Both apps, the driver and the bridge show the label in their menu or log. `scripts/version.sh` computes it; the Windows
build follows the same rule.

To test the apps' update check with dev builds, click the version in the menu five times. The app then looks for the newest build
of `dev` instead of a release. Five more clicks switch back.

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
