using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace XeneonTouch;

/// <summary>Finds and opens the Xeneon Edge's control device: its own, or the bridge's copy of it.</summary>
static class ControlDevice
{
    [StructLayout(LayoutKind.Sequential)]
    unsafe struct HIDP_CAPS
    {
        public ushort Usage, UsagePage, InputLength, OutputLength, FeatureLength;
        fixed ushort rest[27];
    }

    [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid guid);
    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(SafeFileHandle device, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out HIDP_CAPS caps);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List_SizeW(out uint length, in Guid guid, string? device, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_ListW(in Guid guid, string? device, [Out] char[] list, uint length, uint flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    /// <summary>The paths of the connected HID devices.</summary>
    static string[] Paths()
    {
        HidD_GetHidGuid(out var hid);
        if (CM_Get_Device_Interface_List_SizeW(out uint length, hid, null, 0) != 0) return [];
        var list = new char[length];
        return CM_Get_Device_Interface_ListW(hid, null, list, length, 0) == 0 ? new string(list).Split('\0', StringSplitOptions.RemoveEmptyEntries) : [];
    }

    static SafeFileHandle OpenPath(string path, bool readWrite)
    {
        const uint GENERIC_READ_WRITE = 0xC0000000, SHARE_READ_WRITE = 3, OPEN_EXISTING = 3, FILE_FLAG_OVERLAPPED = 0x40000000;
        return CreateFileW(path, readWrite ? GENERIC_READ_WRITE : 0, SHARE_READ_WRITE, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, IntPtr.Zero);
    }

    static bool IsControl(string path)
    {
        using var handle = OpenPath(path, readWrite: false);
        if (handle.IsInvalid || !HidD_GetPreparsedData(handle, out var data)) return false;
        const int HIDP_STATUS_SUCCESS = 0x00110000;
        bool ok = HidP_GetCaps(data, out var caps) == HIDP_STATUS_SUCCESS;
        HidD_FreePreparsedData(data);
        return ok && caps is { UsagePage: ControlProtocol.UsagePage, Usage: ControlProtocol.Usage,
            InputLength: ControlProtocol.ReportLength, OutputLength: ControlProtocol.ReportLength };
    }

    /// <summary>The connection, or null and why not, for the user.</summary>
    public static (ControlConnection? Connection, string Problem) Open()
    {
        var paths = Paths();
        bool On(string path, string id) => path.Contains(id, StringComparison.OrdinalIgnoreCase);
        var bridge = paths.Where(p => On(p, Ids.BridgeUsb)).ToList();
        if (paths.Where(p => On(p, Ids.CorsairUsb)).Concat(bridge).FirstOrDefault(IsControl) is not { } path)
            return (null, bridge.Count > 0 ? "The bridge needs newer firmware for this." : "The Xeneon Edge's USB cable isn't connected.");
        var handle = OpenPath(path, readWrite: true);
        if (handle.IsInvalid)
        {
            Log.Write($"screen controls: can't open {path}: error {Marshal.GetLastWin32Error()}");
            handle.Dispose();
            return (null, "Another program is using the Xeneon Edge's controls.");
        }
        return (new(new FileStream(handle, FileAccess.ReadWrite, bufferSize: 0, isAsync: true), bridge.Contains(path)), "");
    }
}
