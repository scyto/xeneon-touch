# Xeneon Touch for Windows

A tray app for the Corsair Xeneon Edge on Windows 11. Multi-touch works on Windows without a driver or the Pico bridge.
The app fixes what doesn't. On a Mac? See [Xeneon Touch for Mac](mac.md).

> **In testing.** There is no public release yet, and builds aren't signed. Tested with HDMI and touch over the Pico
> bridge or the Xeneon Edge's own USB cable, and with USB-C alone. Not tested yet: a long sleep, and more than
> one Xeneon Edge.

| Problem | What the app does |
| --- | --- |
| After losing power, the Xeneon Edge shows up as "Non-PnP" with the wrong resolution | Tells Windows to use the right screen details, so the picture is right within seconds |
| Touch goes to another monitor | Points touch at the Xeneon Edge |
| After starting the PC, Windows sees the Xeneon Edge but leaves it off | Turns it on |
| The Xeneon Edge comes back in the wrong place on the desktop | Puts all the displays back where they were |

## Install

1. Unzip `XeneonTouch-Windows-<version>.zip` and run `XeneonTouch.exe`. It isn't signed, so Windows may warn you.
2. Right-click the tray icon, choose **Set up**, and accept the administrator prompt.

Setup copies the app to Program Files, starts it at sign-in, and lets it make both fixes without asking again.

The first time the wrong resolution appears on a video output, the app resets the Xeneon Edge's HDMI input instead. That
takes about 35 seconds and the screen goes black once. After that the fix is quick.

Other devices, such as some KVMs and dummy plugs, can show the same wrong details. So the app only acts by itself on a video
output where Windows has seen the real Xeneon Edge. On a new one, replug the HDMI cable or choose **Reset the Xeneon Edge's
HDMI input** in the tray menu.

### iCUE widgets

iCUE only finds the Xeneon Edge by its real EDID. After the quick fix the picture is right, but iCUE says "HDMI Not
Connected". If you use iCUE's widgets, tick **Correct incorrect EDID** in the tray menu (off by default). The app then
resets the HDMI input whenever the wrong EDID appears, which takes about 40 seconds and turns the screen black for part of
it. If two rounds of resets don't bring the real EDID back, it stops and keeps the right resolution.

**Update:** run the new version and click **OK**. The tray icon keeps its place.
**Remove:** choose **Remove** in the tray menu.

## Turning the display on

If Windows leaves the Xeneon Edge off, the app turns it on after a few seconds. It also does that if you turn it off with
Win+P. If you want to do that, untick **Always turn on the Xeneon Edge** in the tray menu. The app then shows a notification
you can click instead.

The app saves the layout about 10 seconds after you change it, separately for each set of displays.

## Picture settings

Choose **Picture…** in the tray menu for brightness, backlight, contrast and colour. **Restore defaults** sets iCUE's default
values.

Tick **Auto rotation** (off by default) to turn the picture when you turn the Xeneon Edge. While iCUE is running and the Xeneon
Edge is on its own USB cable, the app leaves that to iCUE.

Both work over the Xeneon Edge's USB cable or through the bridge. iCUE's own settings don't work through the bridge. A bridge
with older firmware needs an update first.

## Updating the app

The app asks GitHub for a newer release when it starts and once a day, and tells you in the tray menu and with one
notification. Choose **Update to…** in the tray menu to download and install the new version; Windows asks for an
administrator. Until the app is signed, the download is only checked against the checksum GitHub lists. Before **Set up**, it opens
the download page instead. It sends GitHub nothing about you or your
PC beyond a normal web request. To stop it, untick **Check for updates every day** in the tray menu.

## Updating the bridge

When the app has newer firmware for the Pico bridge, the tray menu shows **Update the bridge's firmware**. Choose it, then hold
four fingers still on the Xeneon Edge for 3 seconds when it asks (five with older firmware). A drive named `RP2350` may open for a moment.

## Testing touch

Choose **Test touch…** in the tray menu. Rings show the fingers the touch controller reports, and crosshairs show where Windows
puts them. If they don't line up, touch is mapped to another monitor. Press Esc or Close to exit.

## Tray icon

| Colour | Meaning |
| --- | --- |
| Green | The display and touch are fine |
| Orange | Wrong resolution, Windows has left the display off, touch is on another monitor, or the app needs you to say which display it is |
| Grey | The Xeneon Edge isn't connected |

The menu shows the version and what the app sees. **Open log** opens `%LOCALAPPDATA%\XeneonTouch\log.txt`.

## What setup changes in Windows

| Change | Why |
| --- | --- |
| `C:\Program Files\Xeneon Touch` | The app. Only an administrator can change it. |
| Scheduled task `XeneonTouch sign-in` | Starts the app at sign-in, without administrator rights. It closes again at once if **Start at sign-in** is off. |
| Scheduled task `XeneonTouch` | Lets the app remap touch without a prompt. It takes no input and only acts on the Xeneon Edge. |
| `EDID_OVERRIDE` for the placeholder display (`SYN3000`) on the Xeneon Edge's video output | The right screen details. Another device that shows this placeholder on the same output gets them too, until the app removes them after about a minute without the Xeneon Edge's touch while the displays are on. That device may then need a replug. |
| Touch mapping in `HKLM\SOFTWARE\Microsoft\Wisp\Pen\Digimon` | Points touch at the Xeneon Edge. **Remove** leaves it on the real screen. |

## Build

Needs the .NET 10 SDK.

```
windows\build.cmd
dotnet test windows\Tests
```

How the fixes work: [how-it-works.md](how-it-works.md#windows).
