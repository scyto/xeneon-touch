using System.Drawing;

namespace XeneonTouch;

/// <summary>IDs from Shared/XeneonProtocol.h, as Windows spells them. The tests check they agree.</summary>
static class Ids
{
    public const string BridgeUsb = "VID_1209&PID_5854";
    public const int BridgeFirstBuild = 0x1000;    // its device version from which it is a build number
    public const int BridgeRevision = 0x0102;      // its device version from which an update takes four fingers, not five
    public const string ControllerUsb = "VID_27C0&PID_0859";
    public const string CorsairUsb = "VID_1B1C&PID_1D0D";   // the Xeneon Edge's control device
    public const string Display = "CRXED00";       // Xeneon Edge
    public const string Placeholder = "SYN3000";   // "Non-PnP" placeholder EDID after a power cycle
}

/// <summary>
/// Off: Windows sees the Xeneon Edge, but leaves it out of the desktop. Overridden: the placeholder, but Windows uses the
/// real EDID in its place (see Admin), so the picture is right. Unsure: a placeholder that may not be the Xeneon Edge.
/// </summary>
enum Picture { Absent, Off, Unsure, Placeholder, Overridden, Real }

enum TouchTarget { NoTouch, XeneonEdge, OtherMonitor }

/// <summary>
/// A monitor in the desktop. Path is its device interface path (\\?\DISPLAY#CRXED00#4&amp;...&amp;UID8259#{guid}), Device
/// its name (\\.\DISPLAY5). OffersNative: Windows offers the Xeneon Edge's own resolution on it.
/// </summary>
record MonitorInfo(IntPtr Handle, string Path, string Device = "", bool OffersNative = false);

/// <summary>A touch device. Path is its HID interface path; MonitorPath the monitor its touches go to ("" = none).</summary>
record TouchDevice(string Path, string MonitorPath);

record Snapshot(IReadOnlyList<MonitorInfo> Monitors, IReadOnlyList<TouchDevice> Touch)
{
    /// <summary>Connected Xeneon Edges and placeholders that aren't in the desktop.</summary>
    public IReadOnlyList<MonitorInfo> Unused { get; init; } = [];

    public MonitorInfo? Real => Monitors.FirstOrDefault(m => Logic.PnpId(m.Path) == Ids.Display);

    /// <summary>Where touch goes, given the monitor that is the Xeneon Edge.</summary>
    public TouchTarget Target(MonitorInfo? xeneon) =>
        Touch.Count == 0 ? TouchTarget.NoTouch
        : xeneon != null && Touch.All(t => string.Equals(t.MonitorPath, xeneon.Path, StringComparison.OrdinalIgnoreCase)) ? TouchTarget.XeneonEdge
        : TouchTarget.OtherMonitor;
}

static class Logic
{
    static string Part(string path, int index)
    {
        var parts = path.Split('#');
        return parts.Length > index ? parts[index].ToUpperInvariant() : "";
    }

    /// <summary>"CRXED00" from a monitor's device path.</summary>
    public static string PnpId(string monitorPath) => Part(monitorPath, 1);

    /// <summary>The video output a monitor is on ("4&amp;22710F2D&amp;0&amp;UID8259"). It stays the same when the EDID changes.</summary>
    public static string Connector(string monitorPath) => Part(monitorPath, 2);

    public static bool IsXeneonTouch(string hidPath) =>
        hidPath.StartsWith(@"\\?\HID#", StringComparison.OrdinalIgnoreCase) &&
        (hidPath.Contains(Ids.BridgeUsb, StringComparison.OrdinalIgnoreCase) ||
         hidPath.Contains(Ids.ControllerUsb, StringComparison.OrdinalIgnoreCase));

    /// <summary>The PnP instance ID behind an interface path: \\?\HID#A#B#{guid} is HID\A\B.</summary>
    public static string InstanceId(string interfacePath)
    {
        var parts = interfacePath.Replace(@"\\?\", "").Split('#');
        if (parts.Length != 4) throw new ArgumentException("not a device interface path", nameof(interfacePath));
        return string.Join('\\', parts.Take(3));
    }

    static bool Placeholder(MonitorInfo m) => PnpId(m.Path) == Ids.Placeholder;
    static bool On(MonitorInfo m, IReadOnlyCollection<string> connectors) => connectors.Contains(Connector(m.Path), StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// The placeholder display that is the Xeneon Edge, or null. Other monitors, KVMs and capture devices also show this
    /// EDID, so: its touch device must be connected, and the display must be on an output where Windows has seen the real
    /// Xeneon Edge. Never guess between several.
    /// </summary>
    public static MonitorInfo? FindPlaceholder(Snapshot s, IReadOnlyCollection<string> knownConnectors)
    {
        if (s.Real != null || s.Touch.Count == 0) return null;
        var known = s.Monitors.Where(m => Placeholder(m) && On(m, knownConnectors)).ToList();
        return known.Count == 1 ? known[0] : null;
    }

    /// <summary>Whether to reset the HDMI input: not by itself when the override has put the resolution right, only when the user asks.</summary>
    public static bool NeedsReset(MonitorInfo placeholder, bool asked) => asked || !placeholder.OffersNative;

    /// <summary>
    /// A placeholder that may be the Xeneon Edge, on an output where it hasn't been seen. Only the user can say, so nothing
    /// happens to it until they choose the reset. If it is the Xeneon Edge, that brings the real EDID, and the output is known.
    /// </summary>
    public static MonitorInfo? FindUnsure(Snapshot s, IReadOnlyCollection<string> knownConnectors)
    {
        if (s.Real != null || s.Touch.Count == 0) return null;
        var found = s.Monitors.Where(Placeholder).ToList();
        return found.Count == 1 && !On(found[0], knownConnectors) ? found[0] : null;
    }

    /// <summary>Placeholders in the desktop while no Xeneon Edge touch is connected. If that lasts, they are other devices.</summary>
    public static IEnumerable<MonitorInfo> Strangers(Snapshot s) => s.Touch.Count == 0 ? s.Monitors.Where(Placeholder) : [];

    /// <summary>The monitor that is the Xeneon Edge, under its own EDID or the placeholder.</summary>
    public static MonitorInfo? Xeneon(Snapshot s, IReadOnlyCollection<string> knownConnectors) => s.Real ?? FindPlaceholder(s, knownConnectors);

    /// <summary>The Xeneon Edge when Windows leaves it out of the desktop. A placeholder counts only as in FindPlaceholder.</summary>
    public static MonitorInfo? FindOff(Snapshot s, IReadOnlyCollection<string> knownConnectors) =>
        Xeneon(s, knownConnectors) != null ? null : s.Unused.FirstOrDefault(m =>
            PnpId(m.Path) == Ids.Display || s.Touch.Count > 0 && On(m, knownConnectors));

    public static Picture PictureOf(Snapshot s, IReadOnlyCollection<string> knownConnectors) =>
        s.Real != null ? Picture.Real
        : FindPlaceholder(s, knownConnectors) is not { } p ? FindOff(s, knownConnectors) != null ? Picture.Off : FindUnsure(s, knownConnectors) != null ? Picture.Unsure : Picture.Absent
        : p.OffersNative ? Picture.Overridden : Picture.Placeholder;

    /// <summary>
    /// The bridge's version from its USB device path (\\?\usb#vid_1209&amp;pid_5854#v0.2.10#{guid}): it carries it as its serial
    /// number. Windows may change the case.
    /// </summary>
    public static string BridgeVersion(string usbPath) => usbPath.Split('#') is { Length: 4 } parts ? parts[2].ToLowerInvariant() : "";

    public static bool SameVersion(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Whether to offer the firmware in the app: only when it's newer. Releases (v1.2.3) compare by version, others
    /// (dev-1234567) by build number. Firmware from before build numbers is older; two builds of the same hour are offered.
    /// </summary>
    public static bool BridgeUpdateAvailable(string? installed, int installedBuild, string? bundled, int bundledBuild)
    {
        if (string.IsNullOrEmpty(installed) || string.IsNullOrEmpty(bundled) || SameVersion(installed, bundled)) return false;
        static Version? Release(string s) => s[0] is 'v' or 'V' && s.Count(c => c == '.') == 2 && Version.TryParse(s[1..], out var v) ? v : null;
        return Release(installed) is { } a && Release(bundled) is { } b ? a < b : installedBuild < Ids.BridgeFirstBuild || installedBuild <= bundledBuild;
    }

    /// <summary>The EDID's 128-byte blocks from a hex dump. Throws if it isn't a whole, valid EDID.</summary>
    public static byte[][] EdidBlocks(string hex)
    {
        var edid = Convert.FromHexString(string.Concat(hex.Where(c => !char.IsWhiteSpace(c))));
        var blocks = edid.Chunk(128).ToArray();
        if (blocks.Length != edid[126] + 1 || blocks.Any(b => b.Length != 128 || b.Sum(x => x) % 256 != 0)) throw new FormatException("bad EDID");
        return blocks;
    }
}

/// <summary>The touch controller's multi-touch report (docs/how-it-works.md). The bridge passes it on unchanged.</summary>
static class TouchReport
{
    const int Slots = 10, SlotSize = 5, Length = 54;
    const float MaxX = 16383, MaxY = 9599;

    /// <summary>The fingers that are down, by contact number, from 0 to 1 across the panel. Null for another report.</summary>
    public static Dictionary<int, PointF>? Fingers(ReadOnlySpan<byte> r)
    {
        if (r.Length < Length || r[0] != 0x0D) return null;
        var down = new Dictionary<int, PointF>();
        for (int i = 0; i < Math.Min(r[Length - 1], (byte)Slots); i++)
        {
            var c = r.Slice(1 + i * SlotSize, SlotSize);
            if ((c[0] & 1) != 0) down[c[0] >> 4] = new((c[1] | c[2] << 8) / MaxX, (c[3] | c[4] << 8) / MaxY);
        }
        return down;
    }

    /// <summary>The same place on the picture when it's turned by this many quarter turns.</summary>
    public static PointF Turned(PointF p, int quarterTurns) => quarterTurns switch
    {
        1 => new(1 - p.Y, p.X), 2 => new(1 - p.X, 1 - p.Y), 3 => new(p.Y, 1 - p.X), _ => p,
    };
}
