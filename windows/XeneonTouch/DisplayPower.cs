using System.Runtime.InteropServices;

namespace XeneonTouch;

/// <summary>
/// Whether Windows has the displays on. While they are off or dimmed, the Xeneon Edge's touch device disconnects, though the
/// display itself stays in the desktop.
/// </summary>
static class DisplayPower
{
    static readonly Guid ConsoleDisplayState = new("6FE69556-704A-47A0-8F24-C28D936FDA47");   // 0 off, 1 on, 2 dimmed
    static readonly Callback callback = OnChange;   // kept, as Windows holds on to it
    static volatile bool on;

    public static bool On => on;

    /// <summary>Windows reports the current state at once, then every change. If this fails, On stays false.</summary>
    public static void Watch()
    {
        var p = new Parameters { Callback = Marshal.GetFunctionPointerForDelegate(callback) };
        var error = PowerSettingRegisterNotification(ConsoleDisplayState, 2 /* DEVICE_NOTIFY_CALLBACK */, p, out _);
        if (error != 0) Log.Write($"can't watch the display power: error {error}");
    }

    static uint OnChange(IntPtr context, uint type, IntPtr setting)
    {
        if (type == 0x8013 && Marshal.PtrToStructure<Guid>(setting) == ConsoleDisplayState)   // PBT_POWERSETTINGCHANGE
        {
            var state = Marshal.ReadInt32(setting, 20);   // POWERBROADCAST_SETTING: a GUID, the data length, the data
            on = state == 1;
            Log.Write($"displays {state switch { 0 => "off", 1 => "on", 2 => "dimmed", _ => $"state {state}" }}");
        }
        return 0;
    }

    delegate uint Callback(IntPtr context, uint type, IntPtr setting);

    [StructLayout(LayoutKind.Sequential)]
    struct Parameters { public IntPtr Callback, Context; }

    [DllImport("powrprof.dll")]
    static extern uint PowerSettingRegisterNotification(in Guid setting, uint flags, in Parameters recipient, out IntPtr handle);
}
