# How it works

Findings behind the design, for anyone extending this or porting it: [both systems](#both-systems), [Mac](#mac),
[Windows](#windows).

## Both systems

### The hardware

The Xeneon Edge is two devices on one USB-C port, behind an internal USB hub (`1a40:0801`):

| Device | USB ID | Role |
| --- | --- | --- |
| Touch controller | `27c0:0859` "wch.cn TouchScreen" | HID: digitizer (interface 0), vendor channel (1), mouse (2) |
| Corsair control | `1b1c:1d0d` | iCUE features (brightness, accelerometer, widgets) |

The scaler (picture) is separate. Video arrives over USB-C (DisplayPort alt mode) or HDMI.

### Picture settings and position

The Corsair device takes 64-byte HID reports (usage page `FF1B`, usage `91`, report ID 1): `01 <command> 00 00 00 00 <data>`,
rest 0. Recorded from iCUE with a USB analyzer:

| Request | Data | Reply data (from byte 6) |
| --- | --- | --- |
| `09` version | | Firmware version, as text |
| `0E` read settings | | Brightness, backlight, contrast, red, green, blue |
| `0F` write | `02 00` backlight, `02 01` contrast, `02 02` brightness (0–100); `03 01` red, `03 02` green, `03 03` blue (0–255); then the value | `0F` again in byte 2, group in byte 6, value in byte 8 |
| `11` position | | `00`, then 0 normal, 1 left end up, 2 upside down, 3 right end up |

- It also sends the position report by itself when it's turned, but not when it starts.
- Auto rotation in iCUE is software: it reads the position and turns the picture in Windows. The apps do the same.
- iCUE's **Restore to Default** sends `0F` with `FF 00 00`. That interrupts the picture and brought the placeholder EDID back,
  so the apps write the six default values instead (50, 95, 50, 151, 127, 139).
- The bridge offers the same interface to the computer. It only passes these requests, with values in range, because any
  program can write to it.
- macOS has no public call to turn a display. The Mac app uses the private `MonitorPanel` framework, and hides the option if
  it's missing.

### HDMI placeholder EDID

After the Xeneon Edge loses power, its HDMI input comes up with a placeholder EDID (vendor `4F2E` "SYN", product
`3000`, shown as "Non-PnP", max 1024 × 768) until HDMI is replugged.

The input can be reset without replugging, over DDC/CI. How each app does it is under [Mac](#hdmi-recovery-on-the-mac) and
[Windows](#hdmi-recovery-on-windows).

The Xeneon Edge ignores input changes while in standby (VCP `0xD6` = 2), and it goes into standby a few seconds after
losing signal, for example on the USB-C input, which carries no video in the two-cable setup. So the app sets power
on (`0xD6` = 1) just before each input change. Without that, an attempt can leave the Xeneon Edge stuck on USB-C.

### The multi-touch lock

The touch controller boots in mouse mode (report `0x07`, one finger). Windows switches it to multi-touch by
setting feature report `0x21` (Input Mode) to `21 02 00`. Sending exactly that from macOS, at any time, any
number of times, does nothing.

The controller decides during enumeration: if the host reads the string descriptors length-first (2 bytes, then
the full length) before `SET_CONFIGURATION`, it withholds multi-touch reports. macOS reads them that way, in
the kernel, before any driver runs. Linux reads each string once with a 255-byte buffer and gets multi-touch.
Reference: [TinyUSB issue 4346](https://github.com/hathach/tinyusb/issues/4346).

Ruled out on macOS: replaying Windows' requests byte for byte, matching its timing (40 ms after configuration),
re-reading strings at 255 bytes afterwards, a bus reset without re-enumeration, and a 28 s burst of mode
switches.

The bridge enumerates the controller without reading strings, sends the mode switch, and presents the same
digitizer descriptor to the computer.

### Multi-touch report

Report `0x0D`, 54 bytes:

| Bytes | Field |
| --- | --- |
| 0 | Report ID `0x0D` |
| 1–50 | 10 contacts × 5 bytes: tip (bit 0), contact ID (bits 4–7), X (16 bit, 0–16383), Y (16 bit, 0–9599) |
| 51–52 | Scan time (constant on this firmware) |
| 53 | Contact count |

Reports arrive every 8 ms while touched, including when fingers are still. A new finger takes the first slot
and shifts the others, so track contacts by ID, not slot.

## Mac

### Direct touch on macOS 27

macOS 27 supports external touchscreens behind a feature flag (`SupportExternalTouchscreen` in the
`backboardd` feature-flag domain). With it on, WindowServer accepts a HID digitizer as a direct-touch display
only if the HID event service carries a `displayUUID` property naming the screen. Without it, WindowServer
logs `digitizer service has no usable displayUUID property` and ignores the device.

WindowServer reads `displayUUID` once, when the service registers. Setting it later has no effect. So the
driver waits for the app to send the Xeneon Edge's CoreGraphics display UUID, then registers.

Other rules found the hard way:

- Touch identifiers must be below 30. WindowServer drops higher ones (`N >= MAX_PATH_COUNT`).
- A finger that lifts and touches again at once needs a new identifier, or macOS merges the two touches.
- WindowServer maps the touch range 0–1 onto the display's **native** mode, not the mode in use.
- Display rotation is handled by macOS.

#### Turning on touchscreen support by hand

The app's **Turn On** button does this:

```
sudo mkdir -p /Library/Preferences/FeatureFlags/Domain
sudo /usr/libexec/PlistBuddy -c 'Add :SupportExternalTouchscreen dict' -c 'Add :SupportExternalTouchscreen:Enabled bool true' /Library/Preferences/FeatureFlags/Domain/backboardd.plist
```

**Turn Off** deletes the `SupportExternalTouchscreen` key. Both need a restart.

### The resolution problem

Over USB-C the Xeneon Edge's EDID describes a 16:9 TV: 34 × 20 cm, CTA TV modes (480p to 1080p), underscan. macOS
picks 1920 × 1080 as native. Touch then maps to a 1920 × 1080 area and the right quarter of the screen loses
touch. Over HDMI the EDID is correct (36 × 11 cm, 2560 × 720 native).

Fixes:

- The app scales touch by panel size ÷ native size, so touch is right either way.
- The Display fix writes a macOS display override (`DisplayPixelDimensions`, `default-resolution`,
  `DisplayIsTV`) for vendor `0E58` product `ED00`. macOS then treats 2560 × 720 as native. An override with a
  replacement EDID (`IODisplayEDID`) is ignored on Apple silicon.

Both EDIDs are in [edid/](edid/).

### HDMI recovery on the Mac

The app recovers it over DDC/CI: set input (VCP `0x60`) to DisplayPort (`0x0F`), wait 5 s, set it
back to HDMI (`0x11`), then wait. The Xeneon Edge acts about 10 s later, re-initialises HDMI, and macOS reads the real
EDID. Reconnecting the display in software during that window breaks it. Acting within ~10 s of power-up
doesn't work either: the Xeneon Edge ignores the reset until it has finished starting, about 20 s after its picture
first appears. The app waits 20 s, then tries up to three times.

### Versions and driver updates

`scripts/version.sh` labels builds: the tag (`v0.2.0`) on a tagged commit, `dev-<sha>` otherwise. The app's
build number is the commit count. The driver has its own label, stamped into its personalities (`XeneonVersion`): the tag,
or the last commit that changed the driver. Its build number counts those commits, so the app only offers a driver that
changed. The bridge has its own label (boot log, status line, USB serial
number): the tag, or the last commit that changed the firmware. Its USB device version is a build number from that
commit's time, so the apps only offer firmware that is newer than the bridge's. The app
finds the running driver's build by matching the live service's code hash (`IOUserServerCDHash`) against the
installed copies in `/Library/SystemExtensions`.

### Driver structure

- `XeneonTouchMT`: digitizer interface (bridge, or the direct cable if the controller ever unlocks).
- `XeneonTouch`: mouse interface on the direct cable. Converts report 7 to single touch.
- `XeneonConfig` + `XeneonConfigUserClient`: a child service each touch service creates. The app opens it to
  send the display UUID (selector 0) and touch scale (selector 1). It lives and dies with the device. If the
  display UUID changes while a touch service is registered with the old one, selector 0 says so and the app
  reconnects the device in software, because WindowServer reads `displayUUID` only at registration. An earlier
  design matched it on `IOUserResources`; that instance never terminated, so a replaced driver stayed loaded
  ("terminating for upgrade") and blocked further installs until a restart.
- All personalities set `IOUserServerOneProcess`, so they share state (`XeneonShared.cpp`).
- Report parsing and scaling are in `TouchLogic.h`, plain C++ that `tests/` checks on any host.

## Windows

### HDMI recovery on Windows

The first time the placeholder appears on an output, the app uses the same DDC/CI reset as on the Mac (`SetVCPFeature`, no
administrator needed). Measured on Windows, in seconds after the placeholder appeared:

- Attempts at 7, 11 and 15 s didn't take: the Xeneon Edge went to USB-C and back but kept the placeholder. Attempts from
  22 s on worked. The app starts at 20 s.
- Nothing found over DDC/CI says when it's ready. Of 14 VCP values, the last change was at 9 s.
- It reports USB-C (VCP `0x60`) about 1 s after the switch, and stops answering for a moment about 5 s after it. The app goes
  back to HDMI then. Going back after 1 s often worked, but once the picture didn't return until the KVM between the PC and
  the Xeneon Edge was restarted. With the 5 s stay it returned 4 times out of 4 on the same cabling, though each time from
  the real EDID, not the placeholder.
- The placeholder goes 10 s after the switch back to HDMI, and the real EDID comes 2 s later.

After that, the app skips the reset. An EDID override (`EDID_OVERRIDE` under the placeholder's `Device Parameters`, values `0`
and `1` holding the real EDID's two blocks) makes it offer 2560 × 720 as soon as the display connects, and the Xeneon Edge
shows it. No reset, no blackout. If Windows takes the override while the app waits to reset, the app leaves the input alone.
iCUE finds the Xeneon Edge by its real ID, so with the placeholder it says "HDMI Not Connected" and its widgets don't
work. **Correct incorrect EDID** in the tray menu (off by default) makes the app reset the input for that too. Windows still treats the placeholder as another monitor (`SYN3000`), with its own
resolution, position and touch mapping, so the app sets those. The key can only be added once Windows has seen the
placeholder on that output.

The placeholder's ID isn't unique to the Xeneon Edge, and once overridden Windows can't show what the device really sent. So the
app takes a placeholder for the Xeneon Edge only if its touch device is connected and Windows has seen the real EDID on that
output. On any other output it does nothing until the user chooses the reset. If a placeholder stays on an overridden output
for a minute with no Xeneon Edge touch, the app removes the override, and adds it again when the Xeneon Edge and its touch are
back. It only counts while the displays are on: when Windows turns them off, the Xeneon Edge's touch controller disconnects too
(seen over USB-C). Not covered: another such device on that output while the Xeneon Edge's touch is connected to the same PC.

### Touch mapping on Windows

Windows turns on multi-touch by itself, but it can send touch to the wrong monitor. The choice is stored in
`HKLM\SOFTWARE\Microsoft\Wisp\Pen\Digimon`: value name `20-<touch device interface path>`, data
`<monitor interface path>`. Without a value for the touch device, the Xeneon Edge's touch went to the main display.

- The bridge and the direct cable are different touch devices, so each needs its own value.
- A new value takes effect when the touch device restarts (`pnputil /restart-device`). The setting-change message
  Windows' own tool broadcasts (`TabletPCDigitizerMappingChanged`) didn't apply it.
- With the placeholder EDID the monitor path is different, so touch goes elsewhere until the value names that path.

### Display left off, and the layout

On one cold start, the placeholder was there for 2 s before the real EDID replaced it. Windows then listed the Xeneon Edge as
connected but left it out of the desktop, and Win+P > Extend made it the main display. Whether the EDID change causes this
isn't known.

- The app finds a display that's connected but unused with `EnumDisplayDevices`, and turns it on with
  `ChangeDisplaySettingsEx`: first with `CDS_NORESET`, then a second call to apply it. In a single call it fails (-1).
- That leaves the other displays alone. Layouts are saved in `HKCU\Software\XeneonTouch\Layouts`, one for each set of
  displays, with the Xeneon Edge under the same name whichever EDID it shows.

### Starting at sign-in

On the test PC Windows started the first app from the `Run` keys 36 s after the desktop, then the others one by one in registry
order; this app came last, at 85 s. An app started by a sign-in task was up after 4 s, so setup makes a task instead. Only an
administrator can change such a task, so the menu's **Start at sign-in** is a setting the app reads when the task starts it.
