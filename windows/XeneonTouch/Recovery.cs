using System.Diagnostics;

namespace XeneonTouch;

/// <summary>
/// Gets the Xeneon Edge out of its placeholder EDID (see docs/how-it-works.md): over DDC/CI, switch its input to USB-C
/// and back to HDMI. It re-initialises HDMI about 10 s later and Windows reads the real EDID. Each step waits for what
/// the display reports rather than for a fixed time; the times below are limits.
/// </summary>
sealed class Recovery(Func<IReadOnlyCollection<string>> knownConnectors, bool asked, Action<string> status)
{
    const byte VcpInput = 0x60, VcpPower = 0xD6;
    const byte InputUsbC = 0x0F, InputHdmi = 0x11;
    const uint PowerOn = 1;
    const int MaxAttempts = 4;

    // From when Windows saw the display. It accepts a switch sooner but keeps the placeholder: tries at 7, 11 and 15 s
    // failed, tries from 22 s on worked.
    static readonly TimeSpan BootWait = TimeSpan.FromSeconds(20);
    static readonly TimeSpan ConfirmLimit = TimeSpan.FromSeconds(3);    // it reports USB-C within about 1 s
    static readonly TimeSpan SettleMin = TimeSpan.FromSeconds(3);       // then stops answering for a moment about 5 s after the
    static readonly TimeSpan SettleLimit = TimeSpan.FromSeconds(6);     // switch; a failed read sooner than this isn't that
    static readonly TimeSpan ReinitLimit = TimeSpan.FromSeconds(13);    // the placeholder goes 10 s after the switch to HDMI
    static readonly TimeSpan BackOnHdmiLimit = TimeSpan.FromSeconds(1.5); // reports HDMI but the placeholder stays: no re-init
    static readonly TimeSpan ReturnLimit = TimeSpan.FromSeconds(15);    // the real EDID follows about 2 s after that

    DateTime seen;
    double Age => (DateTime.UtcNow - seen).TotalSeconds;

    /// <summary>True when the real EDID is back.</summary>
    public bool Run()
    {
        if (Placeholder() is not { } first) return Gone();
        status("Wrong EDID: waiting for the Xeneon Edge to start…");
        seen = Native.ArrivalTime(Logic.InstanceId(first.Path)) ?? DateTime.UtcNow;
        Note("placeholder seen");
        while (Age >= 0 && Age < BootWait.TotalSeconds)
        {
            if (Placeholder() is not { } waiting) return Gone();
            if (!Logic.NeedsReset(waiting, asked)) return Corrected();
            Thread.Sleep(250);
        }
        for (int attempt = 1; attempt <= MaxAttempts; attempt++)
        {
            if (Placeholder() is not { } monitor) return Gone();
            if (!Logic.NeedsReset(monitor, asked)) return Corrected();
            status($"Wrong EDID: resetting the HDMI input (attempt {attempt})…");
            Note($"attempt {attempt}");
            if (Attempt(monitor)) { Note("real EDID back"); return true; }
            Thread.Sleep(1000);
        }
        return Native.TakeSnapshot().Real != null;
    }

    void Note(string what) => Log.Write($"  {Age,5:0.0} s: {what}");

    /// <summary>The placeholder display. It has gone only if it stays gone for 2 s: the touch device can drop out for a moment.</summary>
    MonitorInfo? Placeholder()
    {
        for (int i = 0; ; i++)
        {
            var s = Native.TakeSnapshot();
            if (Logic.FindPlaceholder(s, knownConnectors()) is { } found) return found;
            if (s.Real != null || i == 10) return null;
            Thread.Sleep(200);
        }
    }

    /// <summary>The placeholder went away without us: either the real EDID came, or the Xeneon Edge was unplugged.</summary>
    static bool Gone()
    {
        Log.Write("the placeholder went away by itself");
        return Native.TakeSnapshot().Real != null;
    }

    /// <summary>Windows took the override after all, which can be several seconds after the display came.</summary>
    static bool Corrected()
    {
        Log.Write("the override put the resolution right: no reset");
        return false;
    }

    bool Attempt(MonitorInfo monitor)
    {
        var ddc = Native.Ddc.Open(monitor);
        if (ddc == null) { Note("can't open DDC/CI to the display"); return false; }

        // Only the Xeneon Edge on its HDMI input needs this. Anything else that shows the placeholder is left alone.
        var input = ddc.Read(VcpInput);
        if (input != InputHdmi)
        {
            Note($"input reads {Name(input)}, not HDMI: not switching");
            ddc.Dispose();
            return false;
        }
        try
        {
            bool confirmed;
            try
            {
                // It ignores input changes in standby, and goes into standby soon after losing signal, so wake it first.
                ddc.Write(VcpPower, PowerOn);
                Thread.Sleep(300);
                confirmed = ddc.Write(VcpInput, InputUsbC) && WaitForInput(ddc, InputUsbC);
                Note(confirmed ? "switched to USB-C" : "didn't switch to USB-C");
                // Going back sooner once left it off until the KVM between it and the PC was restarted.
                if (confirmed) Note(WaitForSettled(ddc) ? "settled on USB-C" : "gave no sign of settling");
            }
            finally { BackToHdmi(ref ddc, Logic.Connector(monitor.Path)); }
            Note("sent back to HDMI");
            return confirmed && ddc != null && WaitForReal(ddc, monitor.Path);
        }
        finally { ddc?.Dispose(); }
    }

    static bool WaitForInput(Native.Ddc ddc, byte wanted)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < ConfirmLimit)
        {
            if (ddc.Read(VcpInput) == wanted) return true;   // reads fail for a moment while it switches
            Thread.Sleep(50);
        }
        return false;
    }

    static bool WaitForSettled(Native.Ddc ddc)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < SettleLimit)
        {
            if (ddc.Read(VcpInput) == null && clock.Elapsed > SettleMin) return true;
            Thread.Sleep(50);
        }
        return false;
    }

    /// <summary>Waits for the placeholder to go and the real EDID to come, giving up as soon as it's clear they won't.</summary>
    bool WaitForReal(Native.Ddc ddc, string placeholder)
    {
        var clock = Stopwatch.StartNew();
        TimeSpan? onHdmiSince = null, goneAt = null;
        byte? last = null;
        while (true)
        {
            var s = Native.TakeSnapshot();
            if (s.Real != null) return true;
            var now = clock.Elapsed;
            if (!s.Monitors.Any(m => m.Path == placeholder))   // the display itself: its touch goes sooner
            {
                if (goneAt == null) { goneAt = now; Note("placeholder gone"); }
                if (now - goneAt > ReturnLimit) { Note("the display didn't come back"); return false; }
            }
            else
            {
                goneAt = null;
                if (ddc.Read(VcpInput) is { } input)
                {
                    if (input != last) Note($"input reads {Name(last = input)}");
                    onHdmiSince = input == InputHdmi ? onHdmiSince ?? now : null;
                }
                if (now - onHdmiSince > BackOnHdmiLimit) { Note("back on HDMI without re-initialising"); return false; }
                if (now > ReinitLimit) { Note("no re-initialisation"); return false; }
            }
            Thread.Sleep(100);
        }
    }

    static string Name(byte? input) => input switch { InputHdmi => "HDMI", InputUsbC => "USB-C", null => "nothing", _ => $"0x{input:X2}" };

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
