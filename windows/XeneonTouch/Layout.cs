using System.Drawing;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>
/// Where the displays are in the desktop, saved for each set of displays. Windows remembers this too, but to it the Xeneon
/// Edge and its placeholder are two different monitors, and turning a display on with Win+P starts a new layout.
/// </summary>
static class Layout
{
    const string Key = @"Software\XeneonTouch\Layouts";

    /// <summary>
    /// Each display's position by its device path, with the Xeneon Edge under one name whichever EDID it shows. Null when
    /// there's nothing worth keeping: a display without a position, or two in the same place (duplicated displays).
    /// </summary>
    public static SortedDictionary<string, Point>? Of(IEnumerable<(MonitorInfo Monitor, Point? Position)> displays, MonitorInfo xeneon)
    {
        var layout = new SortedDictionary<string, Point>(StringComparer.Ordinal);
        foreach (var (monitor, position) in displays)
            if (position is not { } p || monitor.Path == "" || layout.ContainsValue(p) || !layout.TryAdd(Name(monitor, xeneon), p)) return null;
        return layout.Count == 0 ? null : layout;
    }

    public static string Name(MonitorInfo monitor, MonitorInfo xeneon) => monitor.Path == xeneon.Path ? "XeneonEdge" : monitor.Path.ToUpperInvariant();

    public static string SetName(IEnumerable<string> names) => string.Join('|', names.Order(StringComparer.Ordinal));

    public static string Write(SortedDictionary<string, Point> layout) => string.Join('|', layout.Values.Select(p => $"{p.X},{p.Y}"));

    /// <summary>The layout behind a set's name and what Write made of it, or null if they don't fit or no display is at 0,0.</summary>
    public static SortedDictionary<string, Point>? Read(string set, string? text)
    {
        var names = set.Split('|');
        var points = (text ?? "").Split('|');
        if (names.Length != points.Length) return null;
        var layout = new SortedDictionary<string, Point>(StringComparer.Ordinal);
        for (int i = 0; i < names.Length; i++)
        {
            var xy = points[i].Split(',');
            if (xy.Length != 2 || !int.TryParse(xy[0], out int x) || !int.TryParse(xy[1], out int y)) return null;
            layout[names[i]] = new(x, y);
        }
        return layout.ContainsValue(Point.Empty) ? layout : null;
    }

    [SupportedOSPlatform("windows")]
    public static SortedDictionary<string, Point>? Load(string set)
    {
        using var key = Registry.CurrentUser.OpenSubKey(Key);
        return Read(set, key?.GetValue(set) as string);
    }

    [SupportedOSPlatform("windows")]
    public static void Save(SortedDictionary<string, Point> layout)
    {
        using var key = Registry.CurrentUser.CreateSubKey(Key);
        key.SetValue(SetName(layout.Keys), Write(layout));
    }
}
