using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace XeneonTouch;

static class Native
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct POINTER_DEVICE_INFO
    {
        public uint DisplayOrientation;
        public IntPtr Device;
        public uint PointerDeviceType;
        public IntPtr Monitor;
        public uint StartingCursorId;
        public ushort MaxActiveContacts;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 520)] public string ProductString;
    }

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX
    {
        public int Size;
        public RECT Monitor, Work;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE
    {
        public int Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public uint StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PHYSICAL_MONITOR
    {
        public IntPtr Handle;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
    }

    delegate bool MonitorEnumProc(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll", SetLastError = true)] static extern bool GetPointerDevices(ref uint count, [In, Out] POINTER_DEVICE_INFO[]? devices);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint GetRawInputDeviceInfoW(IntPtr device, uint command, StringBuilder data, ref uint size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr monitor, ref MONITORINFOEX info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string? device, uint index, ref DISPLAY_DEVICE info, uint flags);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr monitor, out uint count);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr monitor, uint count, [Out] PHYSICAL_MONITOR[] monitors);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr monitor, byte code, IntPtr type, out uint current, out uint maximum);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool SetVCPFeature(IntPtr monitor, byte code, uint value);
    [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitor(IntPtr monitor);

    [StructLayout(LayoutKind.Sequential)] struct DEVPROPKEY { public Guid Category; public uint Id; }

    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)] static extern int CM_Locate_DevNodeW(out uint node, string instanceId, uint flags);
    [DllImport("cfgmgr32.dll")] static extern int CM_Get_DevNode_PropertyW(uint node, in DEVPROPKEY key, out uint type, out long value, ref uint size, uint flags);

    /// <summary>When a present device last connected (UTC), or null.</summary>
    public static DateTime? ArrivalTime(string instanceId)
    {
        const uint DEVPROP_TYPE_FILETIME = 0x10;
        var lastArrival = new DEVPROPKEY { Category = new("83da6326-97a6-4088-9453-a1923f573b29"), Id = 102 };
        uint size = sizeof(long);
        return CM_Locate_DevNodeW(out uint node, instanceId, 0) == 0
            && CM_Get_DevNode_PropertyW(node, lastArrival, out uint type, out long time, ref size, 0) == 0
            && type == DEVPROP_TYPE_FILETIME ? DateTime.FromFileTimeUtc(time) : null;
    }

    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List_SizeW(out uint length, in Guid guid, string? device, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_ListW(in Guid guid, string? device, [Out] char[] list, uint length, uint flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    public static readonly Guid HidInterface = new("4d1e55b2-f16f-11cf-88cb-001111000030");

    /// <summary>The paths of the connected devices that have this interface.</summary>
    public static string[] InterfacePaths(Guid type)
    {
        if (CM_Get_Device_Interface_List_SizeW(out uint length, type, null, 0) != 0) return [];
        var list = new char[length];
        return CM_Get_Device_Interface_ListW(type, null, list, length, 0) == 0 ? new string(list).Split('\0', StringSplitOptions.RemoveEmptyEntries) : [];
    }

    /// <summary>
    /// Opens a device for asynchronous use. Not readWrite: only to ask what it is. Shared with other programs, except a serial
    /// port: Windows only opens those for one program.
    /// </summary>
    public static SafeFileHandle OpenDevice(string path, bool readWrite, bool shared = true)
    {
        const uint GENERIC_READ_WRITE = 0xC0000000, SHARE_READ_WRITE = 3, OPEN_EXISTING = 3, FILE_FLAG_OVERLAPPED = 0x40000000;
        return CreateFileW(path, readWrite ? GENERIC_READ_WRITE : 0, shared ? SHARE_READ_WRITE : 0, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, IntPtr.Zero);
    }

    const uint RIDI_DEVICENAME = 0x20000007;
    const uint EDD_GET_DEVICE_INTERFACE_NAME = 1;

    static (string Path, string Device) MonitorPath(IntPtr monitor)
    {
        var info = new MONITORINFOEX { Size = Marshal.SizeOf<MONITORINFOEX>() };
        if (monitor == IntPtr.Zero || !GetMonitorInfoW(monitor, ref info)) return ("", "");
        var dev = new DISPLAY_DEVICE { Size = Marshal.SizeOf<DISPLAY_DEVICE>() };
        return EnumDisplayDevicesW(info.Device, 0, ref dev, EDD_GET_DEVICE_INTERFACE_NAME) ? (dev.DeviceID, info.Device) : ("", info.Device);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        public ushort SpecVersion, DriverVersion, Size, DriverExtra;
        public uint Fields;
        public int X, Y;
        public uint Orientation, FixedOutput;
        public short Color, Duplex, YResolution, TTOption, Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string FormName;
        public ushort LogPixels;
        public uint BitsPerPel, Width, Height, DisplayFlags, Frequency;
        public uint IcmMethod, IcmIntent, MediaType, DitherType, Reserved1, Reserved2, PanningWidth, PanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string device, int mode, ref DEVMODE info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsExW(string device, ref DEVMODE mode, IntPtr window, uint flags, IntPtr param);

    const int ENUM_CURRENT_SETTINGS = -1;
    const uint NativeWidth = 2560, NativeHeight = 720;

    static DEVMODE? Mode(string device, int index)
    {
        var m = new DEVMODE { Size = (ushort)Marshal.SizeOf<DEVMODE>() };
        return EnumDisplaySettingsW(device, index, ref m) ? m : null;
    }

    /// <summary>The offered 2560 x 720 mode closest to 60 Hz.</summary>
    static DEVMODE? FindNative(string device)
    {
        DEVMODE? best = null;
        for (int i = 0; Mode(device, i) is { } m; i++)
            if (m is { Width: NativeWidth, Height: NativeHeight, BitsPerPel: 32 } &&
                (best is not { } b || Math.Abs((int)m.Frequency - 60) < Math.Abs((int)b.Frequency - 60))) best = m;
        return best;
    }

    const uint DM_POSITION = 0x20, DM_DISPLAYORIENTATION = 0x80, DM_BITSPERPEL = 0x40000, DM_PELSWIDTH = 0x80000, DM_PELSHEIGHT = 0x100000, DM_DISPLAYFREQUENCY = 0x400000;
    const uint CDS_UPDATEREGISTRY = 1, CDS_SET_PRIMARY = 0x10, CDS_NORESET = 0x10000000;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "ChangeDisplaySettingsExW")]
    static extern int ApplyDisplaySettings(string? device, IntPtr mode, IntPtr window, uint flags, IntPtr param);

    /// <summary>Moves displays to these places in one go. The one at 0,0 becomes the main display.</summary>
    public static void Place(IEnumerable<(MonitorInfo Monitor, Point Position)> places)
    {
        var results = new List<int>();
        foreach (var (monitor, p) in places.OrderBy(x => x.Position != Point.Empty))
        {
            if (Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is not { } mode) continue;
            mode.Fields = DM_POSITION;
            (mode.X, mode.Y) = (p.X, p.Y);
            results.Add(ChangeDisplaySettingsExW(monitor.Device, ref mode, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET | (p == Point.Empty ? CDS_SET_PRIMARY : 0), IntPtr.Zero));
        }
        results.Add(ApplyDisplaySettings(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero));
        Log.Write($"displays put back in place: results {string.Join(", ", results)}");
    }

    public static Point? Position(MonitorInfo monitor) => Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is { } m ? new(m.X, m.Y) : null;

    /// <summary>
    /// A monitor's place on the desktop, asked from Windows now. WinForms' Screen keeps a list that can be out of date after a
    /// display change.
    /// </summary>
    public static Rectangle? Bounds(MonitorInfo monitor)
    {
        var info = new MONITORINFOEX { Size = Marshal.SizeOf<MONITORINFOEX>() };
        return GetMonitorInfoW(monitor.Handle, ref info) ? Rectangle.FromLTRB(info.Monitor.Left, info.Monitor.Top, info.Monitor.Right, info.Monitor.Bottom) : null;
    }

    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out RECT rect);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);

    /// <summary>Where a window really is, whatever its form thinks.</summary>
    public static Rectangle WindowBounds(IntPtr window) =>
        GetWindowRect(window, out var r) ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;

    /// <summary>Moves a window, above all others.</summary>
    public static void Place(IntPtr window, Rectangle to) => SetWindowPos(window, -1, to.X, to.Y, to.Width, to.Height, 0);

    /// <summary>How Windows turns the picture: 0 to 3 quarter turns.</summary>
    public static int Orientation(MonitorInfo monitor) => (int)(Mode(monitor.Device, ENUM_CURRENT_SETTINGS)?.Orientation ?? 0);

    public static bool IsNative(MonitorInfo monitor) =>
        Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is { Orientation: 0 or 2, Width: NativeWidth, Height: NativeHeight }
        or { Orientation: 1 or 3, Width: NativeHeight, Height: NativeWidth };

    /// <summary>
    /// Sets 2560 x 720, at the given place in the desktop if there is one. Windows remembers it for next time. A display
    /// that isn't in the desktop joins it, without changing the others.
    /// </summary>
    public static bool SetNative(MonitorInfo monitor, Point? position)
    {
        if (FindNative(monitor.Device) is not { } mode) return false;
        mode.Fields = DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        if (position is { } p) { mode.Fields |= DM_POSITION; mode.X = p.X; mode.Y = p.Y; }
        // In two steps: in one, turning a display on fails (-1).
        int result = ChangeDisplaySettingsExW(monitor.Device, ref mode, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
        if (result == 0) result = ApplyDisplaySettings(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
        Log.Write($"set {mode.Width} x {mode.Height} at {mode.Frequency} Hz: result {result}");
        return result == 0;
    }

    /// <summary>Turns the picture to match how the Xeneon Edge stands (Windows' orientations have the same numbers as its positions).</summary>
    public static void Rotate(MonitorInfo monitor, int position)
    {
        if (Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is not { } mode || mode.Orientation == position) return;
        if ((mode.Orientation + position) % 2 != 0) (mode.Width, mode.Height) = (mode.Height, mode.Width);
        mode.Orientation = (uint)position;
        mode.Fields = DM_DISPLAYORIENTATION | DM_PELSWIDTH | DM_PELSHEIGHT;
        int result = ChangeDisplaySettingsExW(monitor.Device, ref mode, IntPtr.Zero, CDS_UPDATEREGISTRY, IntPtr.Zero);
        Log.Write($"picture turned to {position * 90} degrees: result {result}");
    }

    public static Snapshot TakeSnapshot()
    {
        var monitors = new List<MonitorInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) =>
        {
            var (path, device) = MonitorPath(h);
            bool ours = Logic.PnpId(path) is Ids.Display or Ids.Placeholder;
            monitors.Add(new(h, path, device, ours && FindNative(device) != null));
            return true;
        }, IntPtr.Zero);

        var touch = new List<TouchDevice>();
        uint count = 0;
        if (GetPointerDevices(ref count, null) && count > 0)
        {
            var devices = new POINTER_DEVICE_INFO[count];
            if (GetPointerDevices(ref count, devices))
                foreach (var d in devices.Take((int)count))
                {
                    var name = new StringBuilder(1024);
                    uint size = (uint)name.Capacity;
                    if (GetRawInputDeviceInfoW(d.Device, RIDI_DEVICENAME, name, ref size) is 0 or uint.MaxValue) continue;
                    if (Logic.IsXeneonTouch(name.ToString())) touch.Add(new(name.ToString(), MonitorPath(d.Monitor).Path));
                }
        }
        return new(monitors, touch) { Unused = UnusedMonitors() };
    }

    /// <summary>An output has several names (one for each display its GPU can drive); any of them can turn the display on.</summary>
    static List<MonitorInfo> UnusedMonitors()
    {
        const uint ACTIVE = 1;
        var active = new HashSet<string>();
        var unused = new Dictionary<string, MonitorInfo>();
        var adapter = new DISPLAY_DEVICE { Size = Marshal.SizeOf<DISPLAY_DEVICE>() };
        for (uint i = 0; EnumDisplayDevicesW(null, i, ref adapter, 0); i++)
        {
            var monitor = new DISPLAY_DEVICE { Size = adapter.Size };
            for (uint j = 0; EnumDisplayDevicesW(adapter.DeviceName, j, ref monitor, EDD_GET_DEVICE_INTERFACE_NAME); j++)
            {
                var path = monitor.DeviceID;
                if (Logic.PnpId(path) is not (Ids.Display or Ids.Placeholder)) continue;
                if ((monitor.StateFlags & ACTIVE) != 0) active.Add(path);
                else if ((adapter.StateFlags & ACTIVE) == 0 && ArrivalTime(Logic.InstanceId(path)) != null) unused.TryAdd(path, new(IntPtr.Zero, path, adapter.DeviceName));
            }
        }
        return [.. unused.Values.Where(m => !active.Contains(m.Path))];
    }

    /// <summary>DDC/CI to one monitor. Null when the monitor has gone, or several physical monitors share the handle.</summary>
    public sealed class Ddc : IDisposable
    {
        readonly IntPtr handle;
        Ddc(IntPtr h) => handle = h;

        public static Ddc? Open(MonitorInfo monitor)
        {
            if (!GetNumberOfPhysicalMonitorsFromHMONITOR(monitor.Handle, out var n) || n != 1) return null;
            var physical = new PHYSICAL_MONITOR[1];
            return GetPhysicalMonitorsFromHMONITOR(monitor.Handle, 1, physical) ? new(physical[0].Handle) : null;
        }

        /// <summary>The low byte of a VCP value (some monitors put noise in the high byte), or null if there's no answer.</summary>
        public byte? Read(byte code) => GetVCPFeatureAndVCPFeatureReply(handle, code, IntPtr.Zero, out var value, out _) ? (byte)value : null;

        public bool Write(byte code, uint value) => SetVCPFeature(handle, code, value);

        public void Dispose() => DestroyPhysicalMonitor(handle);
    }
}
