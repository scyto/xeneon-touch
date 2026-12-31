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

    // Too soon after power-up an attempt doesn't take. Measured: 11 s after the placeholder appeared failed, 23 s worked.
    static readonly TimeSpan BootWait = TimeSpan.FromSeconds(15);

    // The placeholder goes away 10 s after the switch back to HDMI (measured twice). Later than this, the attempt failed.
    static readonly TimeSpan SwitchWait = TimeSpan.FromSeconds(13);

    /// <summary>True when the real EDID is back.</summary>
    public bool Run()
    {
        if (Placeholder() is not { } first) return Gone();
        status("Wrong EDID: waiting for the Xeneon Edge to start…");
        // Counted from when Windows saw the display, so there's no wait if it was there long before this app started.
        var seen = Native.ArrivalTime(Logic.InstanceId(first.Path)) ?? DateTime.UtcNow;
        double Age() => (DateTime.UtcNow - seen).TotalSeconds;
        Log.Write($"placeholder is {Age():0.0} s old");
        while (Age() >= 0 && Age() < BootWait.TotalSeconds)
        {
            if (Placeholder() == null) return Gone();
            Thread.Sleep(250);
        }
        for (int attempt = 1; attempt <= MaxAttempts; attempt++)
        {
            if (Placeholder() is not { } monitor) return Gone();
            status($"Wrong EDID: resetting the HDMI input (attempt {attempt})…");
            // A short stay on USB-C first; the longer one is what's known to work.
            int hold = attempt == 1 ? 3000 : 5000;
            Log.Write($"attempt {attempt}: at {Age():0.0} s, {hold / 1000} s on USB-C");
            if (!SwitchInput(monitor, hold)) { Thread.Sleep(3000); continue; }
            if (WaitForReal())
            {
                Log.Write($"attempt {attempt} worked: real EDID back at {Age():0.0} s");
                return true;
            }
            Log.Write($"attempt {attempt} didn't take");
        }
        return Native.TakeSnapshot().Real != null;
    }

    /// <summary>Waits for the real EDID, giving up early if the placeholder never goes away.</summary>
    bool WaitForReal()
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < TimeSpan.FromSeconds(30))
        {
            if (Native.TakeSnapshot().Real != null) return true;
            if (clock.Elapsed > SwitchWait && Placeholder() != null) return false;
            Thread.Sleep(250);
        }
        return false;
    }

    MonitorInfo? Placeholder() => Logic.FindPlaceholder(Native.TakeSnapshot(), knownConnectors());

    /// <summary>The placeholder went away without us: either the real EDID came, or the Xeneon Edge was unplugged.</summary>
    static bool Gone()
    {
        Log.Write("the placeholder went away by itself");
        return Native.TakeSnapshot().Real != null;
    }

    static bool SwitchInput(MonitorInfo monitor, int holdMs)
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
            if (switched) Thread.Sleep(holdMs); else Log.Write("switch to USB-C refused");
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
