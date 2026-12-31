# Xeneon Touch for Windows

A tray app for the Corsair Xeneon Edge on Windows 11. Multi-touch works on Windows without a driver or the Pico bridge.
The app fixes what doesn't:

| Problem | What the app does |
| --- | --- |
| The Xeneon Edge starts as "Non-PnP" with the wrong resolution | Resets its HDMI input. The screen goes black for a moment; it takes about a minute. |
| Touch goes to another monitor | Tells you, and maps touch to the Xeneon Edge when you click. |

## Install

1. Unzip `XeneonTouch-Windows-<version>.zip` to a folder you'll keep, and run `XeneonTouch.exe`. It isn't signed, so
   Windows may warn you the first time.
2. Right-click the tray icon and turn on **Start at sign-in**.
3. If the menu says touch is on another monitor, click **Map touch to the Xeneon Edge** and accept the administrator
   prompt.

Windows remembers the mapping for each touch device. You may need to map again after moving between the direct cable and
the bridge, or after a bridge firmware update.

## Tray icon

| Colour | Meaning |
| --- | --- |
| Green | The display and touch are fine |
| Orange | Wrong EDID, or touch is on another monitor |
| Grey | The Xeneon Edge isn't connected |

The menu shows the version and what the app sees. **Open log** opens `%LOCALAPPDATA%\XeneonTouch\log.txt`.

The app runs without administrator rights. Only saving the touch mapping asks for them.

## Build

Needs the .NET 10 SDK.

```
windows\build.cmd
dotnet test windows\Tests
```

How the fixes work: [docs/how-it-works.md](../docs/how-it-works.md).
