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

    static string MonitorPath(IntPtr monitor)
    {
        var info = new MONITORINFOEX { Size = Marshal.SizeOf<MONITORINFOEX>() };
        if (monitor == IntPtr.Zero || !GetMonitorInfoW(monitor, ref info)) return "";
        var dev = new DISPLAY_DEVICE { Size = Marshal.SizeOf<DISPLAY_DEVICE>() };
        return EnumDisplayDevicesW(info.Device, 0, ref dev, EDD_GET_DEVICE_INTERFACE_NAME) ? dev.DeviceID : "";
    }

    public static Snapshot TakeSnapshot()
    {
        var monitors = new List<MonitorInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) => { monitors.Add(new(h, MonitorPath(h))); return true; }, IntPtr.Zero);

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
                    if (Logic.IsXeneonTouch(name.ToString())) touch.Add(new(name.ToString(), MonitorPath(d.Monitor)));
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
