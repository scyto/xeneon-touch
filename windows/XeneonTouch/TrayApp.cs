using System.Diagnostics;
using System.Drawing.Drawing2D;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>The tray icon: watches the display and the touch device, recovers the EDID, and offers to fix the touch mapping.</summary>
sealed class TrayApp : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", RunValue = "XeneonTouch";
    const string DisplayHistoryKey = @"SYSTEM\CurrentControlSet\Enum\DISPLAY\" + Ids.Display;
    const int PollMs = 3000;
    const int WrongMonitorPolls = 4;   // ~12 s: touch goes elsewhere for a moment whenever the display reconnects

    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer = new() { Interval = PollMs };
    readonly ToolStripMenuItem pictureLine = new() { Enabled = false }, touchLine = new() { Enabled = false };
    readonly ToolStripMenuItem mapItem, recoverItem, startItem, exitItem;
    readonly Icon ok = DrawIcon(Color.FromArgb(0x3D, 0xB8, 0x6A)), attention = DrawIcon(Color.Orange), off = DrawIcon(Color.Gray);
    readonly SynchronizationContext ui;

    Picture picture;
    TouchTarget target;
    string lastState = "";
    string? recoveryText;      // set while a recovery runs
    bool recovering, recoveryFailed, mapping, balloonMapsTouch;
    int wrongMonitorPolls;

    public TrayApp()
    {
        ui = new WindowsFormsSynchronizationContext();
        SynchronizationContext.SetSynchronizationContext(ui);   // the first Poll runs before the message loop does
        mapItem = new("Map touch to the Xeneon Edge", null, (_, _) => MapTouch());
        recoverItem = new("Fix the wrong EDID now", null, (_, _) => Recover());
        startItem = new("Start at sign-in", null, (_, _) => ToggleStart());
        exitItem = new("Exit", null, (_, _) => ExitThread());
        var menu = new ContextMenuStrip();
        menu.Items.AddRange([
            new ToolStripMenuItem($"Xeneon Touch {Log.Version}") { Enabled = false }, pictureLine, touchLine,
            new ToolStripSeparator(), mapItem, recoverItem,
            new ToolStripSeparator(), startItem,
            new ToolStripMenuItem("Open log", null, (_, _) => Process.Start(new ProcessStartInfo(Log.File) { UseShellExecute = true })),
            exitItem]);
        menu.Opening += (_, _) => { Poll(); startItem.Checked = StartsAtSignIn(); };

        tray = new() { ContextMenuStrip = menu, Icon = off, Text = "Xeneon Touch", Visible = true };
        tray.BalloonTipClicked += (_, _) => { if (balloonMapsTouch) MapTouch(); };
        timer.Tick += (_, _) => Poll();
        timer.Start();
        Poll();
        if (Native.TakeSnapshot().Real is { } display)
            Log.Write($"display connected since {Native.ArrivalTime(Logic.InstanceId(display.Path))?.ToLocalTime():HH:mm:ss}");
    }

    void Poll()
    {
        var s = Native.TakeSnapshot();
        picture = Logic.PictureOf(s, KnownConnectors());
        target = s.Target;

        var state = $"picture {picture}, touch {target}";
        if (state != lastState) Log.Write(lastState = state);

        if (picture != Picture.Placeholder) recoveryFailed = false;
        if (picture == Picture.Placeholder && !recovering && !recoveryFailed) Recover();

        // Only with the real screen there: while the placeholder is up, touch can't go to the Xeneon Edge.
        wrongMonitorPolls = picture == Picture.Real && target == TouchTarget.OtherMonitor && !mapping ? wrongMonitorPolls + 1 : 0;
        if (wrongMonitorPolls == WrongMonitorPolls)
            Balloon("Touch goes to the wrong monitor", "Click here to map it to the Xeneon Edge. Windows will ask for an administrator.", mapsTouch: true);

        Show();
    }

    void Show()
    {
        pictureLine.Text = recoveryText ?? picture switch
        {
            Picture.Real => "Display: connected",
            Picture.Placeholder => "Display: wrong EDID. Replug its HDMI cable.",
            _ => "Display: not connected",
        };
        touchLine.Text = target switch
        {
            TouchTarget.XeneonEdge => "Touch: on the Xeneon Edge",
            TouchTarget.OtherMonitor => "Touch: on another monitor",
            _ => "Touch: not connected",
        };
        mapItem.Enabled = picture == Picture.Real && target != TouchTarget.NoTouch && !mapping;
        recoverItem.Enabled = picture == Picture.Placeholder && !recovering;
        // Exit waits for a recovery, which could otherwise leave the Xeneon Edge on its USB-C input.
        exitItem.Enabled = !recovering;

        bool bad = recovering || picture == Picture.Placeholder || (picture == Picture.Real && target == TouchTarget.OtherMonitor);
        tray.Icon = bad ? attention : picture == Picture.Real ? ok : off;
        var tip = $"Xeneon Touch\n{pictureLine.Text}\n{touchLine.Text}";
        tray.Text = tip.Length > 127 ? tip[..127] : tip;
    }

    async void Recover()
    {
        if (recovering) return;
        recovering = true;
        var recovery = new Recovery(KnownConnectors, text => ui.Post(_ => { if (recovering) { recoveryText = text; Show(); } }, null));
        bool fixedIt = false;
        try { fixedIt = await Task.Run(recovery.Run); }
        catch (Exception e) { Log.Write("recovery: " + e); }
        recovering = false;
        recoveryText = null;
        recoveryFailed = !fixedIt;
        if (fixedIt) Balloon("Xeneon Edge display fixed", "It started with the wrong EDID. The right one is back.");
        else if (Logic.PictureOf(Native.TakeSnapshot(), KnownConnectors()) == Picture.Placeholder)
            Balloon("Xeneon Edge has the wrong EDID", "Resetting its HDMI input didn't work. Replug its HDMI cable.");
        Poll();
    }

    async void MapTouch()
    {
        if (mapping) return;
        mapping = true;
        string? problem;
        try { problem = await Task.Run(TouchMap.RunElevated); }
        catch (Exception e) { Log.Write("map touch: " + e); problem = "Saving the mapping failed."; }
        mapping = false;
        if (problem == null) Balloon("Touch mapped", "Touch now goes to the Xeneon Edge.");
        else Balloon("Touch isn't mapped", problem);
        Poll();
    }

    void Balloon(string title, string text, bool mapsTouch = false)
    {
        balloonMapsTouch = mapsTouch;
        tray.ShowBalloonTip(10000, title, text, ToolTipIcon.None);
    }

    /// <summary>Video outputs the Xeneon Edge has been on, from Windows' device history.</summary>
    static IReadOnlyCollection<string> KnownConnectors()
    {
        using var key = Registry.LocalMachine.OpenSubKey(DisplayHistoryKey);
        return key?.GetSubKeyNames() ?? [];
    }

    static string StartCommand => $"\"{Environment.ProcessPath}\"";

    static bool StartsAtSignIn()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return string.Equals(key?.GetValue(RunValue) as string, StartCommand, StringComparison.OrdinalIgnoreCase);
    }

    static void ToggleStart()
    {
        bool on = StartsAtSignIn();
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) key.DeleteValue(RunValue, throwOnMissingValue: false);
        else key.SetValue(RunValue, StartCommand);
    }

    /// <summary>A wide screen with a touch point on it.</summary>
    static Icon DrawIcon(Color colour)
    {
        using var bitmap = new Bitmap(32, 32);
        using (var g = Graphics.FromImage(bitmap))
        using (var brush = new SolidBrush(colour))
        using (var pen = new Pen(colour, 3))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.DrawRectangle(pen, 2, 8, 27, 15);
            g.FillEllipse(brush, 11, 11, 9, 9);
        }
        return Icon.FromHandle(bitmap.GetHicon());
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) { timer.Dispose(); tray.Visible = false; tray.Dispose(); }
        base.Dispose(disposing);
    }
}
