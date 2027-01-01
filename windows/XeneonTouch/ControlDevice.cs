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

    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(SafeFileHandle device, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out HIDP_CAPS caps);

    [DllImport("hid.dll", SetLastError = true)] static extern bool HidD_GetIndexedString(SafeFileHandle device, uint index, byte[] text, int length);

    static bool IsControl(string path)
    {
        using var handle = Native.OpenDevice(path, readWrite: false);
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
        var paths = Native.InterfacePaths(Native.HidInterface);
        bool On(string path, string id) => path.Contains(id, StringComparison.OrdinalIgnoreCase);
        var bridge = paths.Where(p => On(p, Ids.BridgeUsb)).ToList();
        if (paths.Where(p => On(p, Ids.CorsairUsb)).Concat(bridge).FirstOrDefault(IsControl) is not { } path)
            return (null, bridge.Count > 0 ? "The bridge needs newer firmware for this. Update it in the tray menu." : "The Xeneon Edge's USB cable isn't connected.");
        var handle = Native.OpenDevice(path, readWrite: true);
        if (handle.IsInvalid)
        {
            Log.Write($"screen controls: can't open {path}: error {Marshal.GetLastWin32Error()}");
            handle.Dispose();
            return (null, "Another program is using the Xeneon Edge's controls.");
        }
        // After power-up it doesn't answer until its USB strings are read. Windows reads the ones it declares; 5 it doesn't
        // declare, but iCUE reads it before its first request. The bridge does this itself.
        if (!bridge.Contains(path) && !HidD_GetIndexedString(handle, 5, new byte[256], 256))
            Log.Write($"screen controls: string 5 not read: error {Marshal.GetLastWin32Error()}");
        return (new(new FileStream(handle, FileAccess.ReadWrite, bufferSize: 0, isAsync: true), bridge.Contains(path)), "");
    }
}
