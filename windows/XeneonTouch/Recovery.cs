using System.Diagnostics;

namespace XeneonTouch;

/// <summary>
/// Gets the Xeneon Edge out of its placeholder EDID (see docs/how-it-works.md): over DDC/CI, switch its input to USB-C
/// and back to HDMI. It re-initialises HDMI about 10 s later and Windows reads the real EDID.
/// </summary>
sealed class Recovery(Func<IReadOnlyCollection<string>> knownConnectors, Action<string> status)
{
    const byte VcpInput = 0x60, VcpPower = 0xD6;
    const uint InputUsbC = 0x0F, InputHdmi = 0x11, PowerOn = 1;
    const int MaxAttempts = 3;

    // Too soon after power-up an attempt doesn't take. Measured on Windows: 10 s after the placeholder appeared failed.
    static readonly TimeSpan BootWait = TimeSpan.FromSeconds(20);

    /// <summary>True when the real EDID is back.</summary>
    public bool Run()
    {
        status("Wrong EDID: waiting for the Xeneon Edge to start…");
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < BootWait)
        {
            if (Placeholder() == null) return Gone();
            Thread.Sleep(1000);
        }
        for (int attempt = 1; attempt <= MaxAttempts; attempt++)
        {
            if (Placeholder() is not { } monitor) return Gone();
            status($"Wrong EDID: resetting the HDMI input (attempt {attempt})…");
            if (SwitchInput(monitor))
                Log.Write($"attempt {attempt}: input switched, {clock.Elapsed.TotalSeconds:0} s after the placeholder was seen");
            for (int i = 0; i < 25; i++)
            {
                if (Native.TakeSnapshot().Real != null)
                {
                    Log.Write($"real EDID back, {clock.Elapsed.TotalSeconds:0} s after the placeholder was seen");
                    return true;
                }
                Thread.Sleep(1000);
            }
        }
        return Native.TakeSnapshot().Real != null;
    }

    MonitorInfo? Placeholder() => Logic.FindPlaceholder(Native.TakeSnapshot(), knownConnectors());

    /// <summary>The placeholder went away without us: either the real EDID came, or the Xeneon Edge was unplugged.</summary>
    static bool Gone()
    {
        Log.Write("the placeholder went away by itself");
        return Native.TakeSnapshot().Real != null;
    }

    static bool SwitchInput(MonitorInfo monitor)
    {
        var ddc = Native.Ddc.Open(monitor);
        if (ddc == null) { Log.Write("can't open DDC/CI to the display"); return false; }

        // Only the Xeneon Edge on its HDMI input needs this. Anything else that shows the placeholder is left alone.
        var input = ddc.Read(VcpInput);
        if (input != InputHdmi)
        {
            Log.Write($"input reads {(input is { } i ? $"0x{i:X2}" : "nothing")}, not HDMI: not switching");
            ddc.Dispose();
            return false;
        }
        try
        {
            // It ignores input changes in standby, and goes into standby soon after losing signal, so wake it first.
            ddc.Write(VcpPower, PowerOn);
            Thread.Sleep(300);
            bool switched = ddc.Write(VcpInput, InputUsbC);
            if (switched) Thread.Sleep(5000); else Log.Write("switch to USB-C refused");
            return switched;
        }
        finally
        {
            BackToHdmi(ref ddc, Logic.Connector(monitor.Path));
            ddc?.Dispose();
        }
    }

    /// <summary>Never leave it on USB-C: if the handle has stopped working, reopen the display on the same output.</summary>
    static void BackToHdmi(ref Native.Ddc? ddc, string connector)
    {
        for (int i = 0; i < 20; i++)
        {
            if (ddc != null)
            {
                ddc.Write(VcpPower, PowerOn);
                Thread.Sleep(300);
                if (ddc.Write(VcpInput, InputHdmi)) return;
                ddc.Dispose();
                ddc = null;
            }
            Thread.Sleep(1000);
            var again = Native.TakeSnapshot().Monitors.FirstOrDefault(m =>
                Logic.Connector(m.Path) == connector && Logic.PnpId(m.Path) is Ids.Display or Ids.Placeholder);
            if (again != null) ddc = Native.Ddc.Open(again);
        }
        Log.Write("couldn't switch back to HDMI: replug the Xeneon Edge's HDMI cable");
    }
}
