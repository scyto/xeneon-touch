namespace XeneonTouch;

/// <summary>IDs from Shared/XeneonProtocol.h, as Windows spells them. The tests check they agree.</summary>
static class Ids
{
    public const string BridgeUsb = "VID_1209&PID_5854";
    public const string ControllerUsb = "VID_27C0&PID_0859";
    public const string Display = "CRXED00";       // Xeneon Edge
    public const string Placeholder = "SYN3000";   // "Non-PnP" placeholder EDID after a power cycle
}

enum Picture { Absent, Placeholder, Real }

enum TouchTarget { NoTouch, XeneonEdge, OtherMonitor }

/// <summary>A monitor in the desktop. Path is its device interface path (\\?\DISPLAY#CRXED00#4&amp;...&amp;UID8259#{guid}).</summary>
record MonitorInfo(IntPtr Handle, string Path);

/// <summary>A touch device. Path is its HID interface path; MonitorPath the monitor its touches go to ("" = none).</summary>
record TouchDevice(string Path, string MonitorPath);

record Snapshot(IReadOnlyList<MonitorInfo> Monitors, IReadOnlyList<TouchDevice> Touch)
{
    public MonitorInfo? Real => Monitors.FirstOrDefault(m => Logic.PnpId(m.Path) == Ids.Display);

    public TouchTarget Target =>
        Touch.Count == 0 ? TouchTarget.NoTouch
        : Touch.All(t => Logic.PnpId(t.MonitorPath) == Ids.Display) ? TouchTarget.XeneonEdge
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

    public static Picture PictureOf(Snapshot s, IReadOnlyCollection<string> knownConnectors) =>
        s.Real != null ? Picture.Real : FindPlaceholder(s, knownConnectors) != null ? Picture.Placeholder : Picture.Absent;
}
