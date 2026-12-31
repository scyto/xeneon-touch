using System.Runtime.InteropServices;
using System.Text;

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
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string device, uint index, ref DISPLAY_DEVICE info, uint flags);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr monitor, out uint count);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr monitor, uint count, [Out] PHYSICAL_MONITOR[] monitors);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr monitor, byte code, IntPtr type, out uint current, out uint maximum);
    [DllImport("dxva2.dll", SetLastError = true)] static extern bool SetVCPFeature(IntPtr monitor, byte code, uint value);
    [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitor(IntPtr monitor);

    [StructLayout(LayoutKind.Sequential)] struct DEVPROPKEY { public Guid Category; public uint Id; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool MoveFileExW(string from, string? to, uint flags);

    /// <summary>Deletes a file or empty folder at the next restart (it may be in use now). Administrator only.</summary>
    public static bool DeleteAtRestart(string path) => MoveFileExW(path, null, 4);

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

    public static Point? Position(MonitorInfo monitor) => Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is { } m ? new(m.X, m.Y) : null;

    public static bool IsNative(MonitorInfo monitor) =>
        Mode(monitor.Device, ENUM_CURRENT_SETTINGS) is { Orientation: 0 or 2, Width: NativeWidth, Height: NativeHeight }
        or { Orientation: 1 or 3, Width: NativeHeight, Height: NativeWidth };

    /// <summary>Sets 2560 x 720, at the given place in the desktop if there is one. Windows remembers it for next time.</summary>
    public static bool SetNative(MonitorInfo monitor, Point? position)
    {
        const uint DM_POSITION = 0x20, DM_BITSPERPEL = 0x40000, DM_PELSWIDTH = 0x80000, DM_PELSHEIGHT = 0x100000, DM_DISPLAYFREQUENCY = 0x400000;
        const uint CDS_UPDATEREGISTRY = 1;
        if (FindNative(monitor.Device) is not { } mode) return false;
        mode.Fields = DM_BITSPERPEL | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        if (position is { } p) { mode.Fields |= DM_POSITION; mode.X = p.X; mode.Y = p.Y; }
        int result = ChangeDisplaySettingsExW(monitor.Device, ref mode, IntPtr.Zero, CDS_UPDATEREGISTRY, IntPtr.Zero);
        Log.Write($"set {mode.Width} x {mode.Height} at {mode.Frequency} Hz: result {result}");
        return result == 0;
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
        return new(monitors, touch);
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
