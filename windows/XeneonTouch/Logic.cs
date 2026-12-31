namespace XeneonTouch;

/// <summary>IDs from Shared/XeneonProtocol.h, as Windows spells them. The tests check they agree.</summary>
static class Ids
{
    public const string BridgeUsb = "VID_1209&PID_5854";
    public const string ControllerUsb = "VID_27C0&PID_0859";
    public const string Display = "CRXED00";       // Xeneon Edge
    public const string Placeholder = "SYN3000";   // "Non-PnP" placeholder EDID after a power cycle
}

/// <summary>
/// Off: Windows sees the Xeneon Edge, but leaves it out of the desktop. Overridden: the placeholder, but Windows uses the
/// real EDID in its place (see Admin), so the picture is right.
/// </summary>
enum Picture { Absent, Off, Placeholder, Overridden, Real }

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

    /// <summary>
    /// The placeholder display that is the Xeneon Edge, or null. Other monitors and capture devices also show this
    /// EDID, so: its touch device must be connected, and the display must be on an output the Xeneon Edge has used
    /// before or, failing that, be the only placeholder. Never guess between several.
    /// </summary>
    public static MonitorInfo? FindPlaceholder(Snapshot s, IReadOnlyCollection<string> knownConnectors)
    {
        if (s.Real != null || s.Touch.Count == 0) return null;
        var found = s.Monitors.Where(m => PnpId(m.Path) == Ids.Placeholder).ToList();
        var known = found.Where(m => knownConnectors.Contains(Connector(m.Path), StringComparer.OrdinalIgnoreCase)).ToList();
        return known.Count == 1 ? known[0] : found.Count == 1 ? found[0] : null;
    }

    /// <summary>The monitor that is the Xeneon Edge, under its own EDID or the placeholder.</summary>
    public static MonitorInfo? Xeneon(Snapshot s, IReadOnlyCollection<string> knownConnectors) => s.Real ?? FindPlaceholder(s, knownConnectors);

    /// <summary>The Xeneon Edge when Windows leaves it out of the desktop. A placeholder counts only on an output it has used.</summary>
    public static MonitorInfo? FindOff(Snapshot s, IReadOnlyCollection<string> knownConnectors) =>
        Xeneon(s, knownConnectors) != null ? null : s.Unused.FirstOrDefault(m =>
            PnpId(m.Path) == Ids.Display || knownConnectors.Contains(Connector(m.Path), StringComparer.OrdinalIgnoreCase));

    public static Picture PictureOf(Snapshot s, IReadOnlyCollection<string> knownConnectors) =>
        s.Real != null ? Picture.Real
        : FindPlaceholder(s, knownConnectors) is not { } p ? FindOff(s, knownConnectors) != null ? Picture.Off : Picture.Absent
        : p.OffersNative ? Picture.Overridden : Picture.Placeholder;

    /// <summary>The EDID's 128-byte blocks from a hex dump. Throws if it isn't a whole, valid EDID.</summary>
    public static byte[][] EdidBlocks(string hex)
    {
        var edid = Convert.FromHexString(string.Concat(hex.Where(c => !char.IsWhiteSpace(c))));
        var blocks = edid.Chunk(128).ToArray();
        if (blocks.Length != edid[126] + 1 || blocks.Any(b => b.Length != 128 || b.Sum(x => x) % 256 != 0)) throw new FormatException("bad EDID");
        return blocks;
    }
}
