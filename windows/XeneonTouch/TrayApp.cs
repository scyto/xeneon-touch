using System.Diagnostics;
using System.Drawing.Drawing2D;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>The tray icon: watches the display and the touch device, and fixes the resolution and the touch mapping.</summary>
sealed class TrayApp : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", RunValue = "XeneonTouch", SettingsKey = @"Software\XeneonTouch";
    const int PollMs = 1000;
    const int WrongMonitorPolls = 12;                                   // touch goes elsewhere for a moment when the display reconnects
    static readonly TimeSpan OverrideWait = TimeSpan.FromSeconds(5);    // for an override to show; without it, reset the input

    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer = new() { Interval = PollMs };
    readonly ToolStripMenuItem pictureLine = new() { Enabled = false }, touchLine = new() { Enabled = false };
    readonly ToolStripMenuItem setupItem, removeItem, mapItem, recoverItem, startItem, exitItem;
    readonly Icon ok = DrawIcon(Color.FromArgb(0x3D, 0xB8, 0x6A)), attention = DrawIcon(Color.Orange), off = DrawIcon(Color.Gray);
    readonly SynchronizationContext ui;

    Picture picture;
    TouchTarget target;
    string lastState = "", xeneonPath = "";
    Point? position;             // where the Xeneon Edge is in the desktop, to put it back there under the placeholder
    string? recoveryText;        // set while a recovery runs
    bool setUp, recovering, recoveryFailed, busy;
    int wrongMonitorPolls, applyTries, modeTries;
    DateTime nextApply;
    Action? balloonClick;

    public TrayApp()
    {
        ui = new WindowsFormsSynchronizationContext();
        SynchronizationContext.SetSynchronizationContext(ui);   // the first Poll runs before the message loop does
        setupItem = new("Set up (asks for an administrator)", null, (_, _) => SetUp());
        removeItem = new("Remove", null, (_, _) => Remove());
        mapItem = new("Map touch to the Xeneon Edge", null, (_, _) => MapTouch());
        recoverItem = new("Reset the Xeneon Edge's HDMI input", null, (_, _) => Recover());
        startItem = new("Start at sign-in", null, (_, _) => SetStart(!StartsAtSignIn()));
        exitItem = new("Exit", null, (_, _) => ExitThread());
        var menu = new ContextMenuStrip();
        menu.Items.AddRange([
            new ToolStripMenuItem($"Xeneon Touch {Log.Version}") { Enabled = false }, pictureLine, touchLine,
            new ToolStripSeparator(), setupItem, mapItem, recoverItem,
            new ToolStripSeparator(), startItem,
            new ToolStripMenuItem("Open log", null, (_, _) => Process.Start(new ProcessStartInfo(Log.File) { UseShellExecute = true })),
            removeItem, exitItem]);
        menu.Opening += (_, _) => { Poll(); startItem.Checked = StartsAtSignIn(); };

        tray = new() { ContextMenuStrip = menu, Icon = off, Text = "Xeneon Touch", Visible = true };
        tray.BalloonTipClicked += (_, _) => balloonClick?.Invoke();

        setUp = Admin.IsSetUp();
        position = LoadPosition();
        SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
        timer.Tick += (_, _) => Poll();
        timer.Start();
        Poll();
        if (!setUp) Balloon("Finish setting up Xeneon Touch", "Click here. Windows asks for an administrator once, and then fixes happen by themselves.", SetUp);
    }

    void OnDisplayChanged(object? sender, EventArgs e) => ui.Post(_ => Poll(), null);

    void Poll()
    {
        var known = Admin.KnownConnectors();
        var s = Native.TakeSnapshot();
        var xeneon = Logic.Xeneon(s, known);
        picture = Logic.PictureOf(s, known);
        target = s.Target(xeneon);

        var state = $"picture {picture}, touch {target}";
        if (state != lastState) Log.Write(lastState = state);
        if (xeneon != null && xeneon.Path != xeneonPath) { xeneonPath = xeneon.Path; applyTries = modeTries = 0; }
        if (picture == Picture.Absent) { xeneonPath = ""; recoveryFailed = false; }

        switch (picture)
        {
            case Picture.Overridden when modeTries < 3 && (!Native.IsNative(xeneon!) || (modeTries == 0 && position != null && Native.Position(xeneon!) != position)):
                // To Windows this is another monitor, with its own resolution and place in the desktop.
                modeTries++;
                Native.SetNative(xeneon!, position);
                break;
            case Picture.Real or Picture.Overridden:
                recoveryFailed = false;
                modeTries = Math.Max(modeTries, 1);   // from here on, a move is the user's
                // At 0,0 it's the main display, which it also becomes for a moment while other displays reconnect.
                if (Native.Position(xeneon!) is { } p && p != position && p != Point.Empty) SavePosition(p);
                break;
            case Picture.Placeholder when !recovering && !recoveryFailed && !OverrideComing(xeneon!):
                if (setUp && !Admin.HasOverride(Logic.Connector(xeneon!.Path))) StartApply();   // for next time
                Recover();
                break;
        }

        bool wrongMonitor = picture is Picture.Real or Picture.Overridden && target == TouchTarget.OtherMonitor && !busy && !recovering;
        wrongMonitorPolls = wrongMonitor ? wrongMonitorPolls + 1 : 0;
        if (target == TouchTarget.XeneonEdge) applyTries = 0;
        if (wrongMonitor && setUp && applyTries < 3 && DateTime.UtcNow >= nextApply) { applyTries++; StartApply(); }
        if (wrongMonitorPolls == WrongMonitorPolls)
            Balloon("Touch goes to the wrong monitor", "Click here to map it to the Xeneon Edge. Windows will ask for an administrator.", MapTouchElevated);

        Show();
    }

    /// <summary>There is an override, and Windows may not have applied it yet.</summary>
    static bool OverrideComing(MonitorInfo placeholder) =>
        Admin.HasOverride(Logic.Connector(placeholder.Path)) &&
        Native.ArrivalTime(Logic.InstanceId(placeholder.Path)) is { } arrived && DateTime.UtcNow - arrived is var age &&
        age >= TimeSpan.Zero && age < OverrideWait;

    /// <summary>Fixes the touch mapping without a prompt. The task takes well under a second; give it a few before another try.</summary>
    void StartApply()
    {
        nextApply = DateTime.UtcNow.AddSeconds(5);
        Task.Run(Admin.StartApply);
    }

    void Show()
    {
        pictureLine.Text = recoveryText ?? picture switch
        {
            Picture.Real => "Display: connected",
            Picture.Overridden => "Display: connected (wrong EDID corrected)",
            Picture.Placeholder => "Display: wrong EDID. Replug its HDMI cable.",
            _ => "Display: not connected",
        };
        touchLine.Text = target switch
        {
            TouchTarget.XeneonEdge => "Touch: on the Xeneon Edge",
            TouchTarget.OtherMonitor => "Touch: on another monitor",
            _ => "Touch: not connected",
        };
        bool good = picture is Picture.Real or Picture.Overridden;
        setupItem.Visible = !setUp || !Admin.RunningInstalled;
        setupItem.Text = setUp ? $"Install {Log.Version} (asks for an administrator)" : "Set up (asks for an administrator)";
        removeItem.Visible = setUp;
        setupItem.Enabled = removeItem.Enabled = !busy && !recovering;
        mapItem.Enabled = good && target == TouchTarget.OtherMonitor && !busy;
        recoverItem.Enabled = picture is Picture.Placeholder or Picture.Overridden && !recovering;
        exitItem.Enabled = !recovering;   // stopping a recovery halfway could leave the Xeneon Edge on its USB-C input

        bool bad = recovering || picture == Picture.Placeholder || (good && target == TouchTarget.OtherMonitor);
        tray.Icon = bad ? attention : good ? ok : off;
        var tip = $"Xeneon Touch\n{pictureLine.Text}\n{touchLine.Text}";
        tray.Text = tip.Length > 127 ? tip[..127] : tip;
    }

    async void Recover()
    {
        if (recovering) return;
        recovering = true;
        var recovery = new Recovery(Admin.KnownConnectors, text => ui.Post(_ => { if (recovering) { recoveryText = text; Show(); } }, null));
        bool fixedIt = false;
        try { fixedIt = await Task.Run(recovery.Run); }
        catch (Exception e) { Log.Write("recovery: " + e); }
        recovering = false;
        recoveryText = null;
        recoveryFailed = !fixedIt;
        if (fixedIt) Balloon("Xeneon Edge display fixed", "It started with the wrong EDID. The right one is back.");
        else if (Logic.PictureOf(Native.TakeSnapshot(), Admin.KnownConnectors()) == Picture.Placeholder)
            Balloon("Xeneon Edge has the wrong EDID", "Resetting its HDMI input didn't work. Replug its HDMI cable.");
        Poll();
    }

    void MapTouch()
    {
        if (setUp) StartApply();
        else MapTouchElevated();
    }

    async void MapTouchElevated() => await Elevated(Admin.Apply, "Touch mapped", "Touch now goes to the Xeneon Edge.");

    async void SetUp()
    {
        if (!await Elevated(Admin.Setup, "Xeneon Touch is set up", "It now fixes the resolution and touch by itself.")) return;
        setUp = Admin.IsSetUp();
        SetStart(true);
        if (Admin.RunningInstalled) { Poll(); return; }
        Program.RestartAs = Admin.InstalledExe;
        ExitThread();
    }

    async void Remove()
    {
        if (MessageBox.Show("Remove Xeneon Touch's changes from Windows? This deletes the scheduled task, the EDID override and the installed app.",
                "Xeneon Touch", MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        if (!await Elevated(Admin.Remove, "Xeneon Touch is removed", "Its changes to Windows are undone.")) return;
        SetStart(false);
        Registry.CurrentUser.DeleteSubKeyTree(SettingsKey, throwOnMissingSubKey: false);
        ExitThread();
    }

    async Task<bool> Elevated(string command, string doneTitle, string doneText)
    {
        if (busy) return false;
        busy = true;
        string? problem;
        try { problem = await Task.Run(() => Admin.RunElevated(command)); }
        catch (Exception e) { Log.Write($"{command}: {e}"); problem = "It didn't work. The log has the details."; }
        busy = false;
        Balloon(problem == null ? doneTitle : "Nothing was changed", problem ?? doneText);
        Poll();
        return problem == null;
    }

    void Balloon(string title, string text, Action? click = null)
    {
        balloonClick = click;
        tray.ShowBalloonTip(10000, title, text, ToolTipIcon.None);
    }

    static Point? LoadPosition()
    {
        using var key = Registry.CurrentUser.OpenSubKey(SettingsKey);
        return key?.GetValue("X") is int x && key.GetValue("Y") is int y ? new(x, y) : null;
    }

    void SavePosition(Point p)
    {
        position = p;
        using var key = Registry.CurrentUser.CreateSubKey(SettingsKey);
        key.SetValue("X", p.X);
        key.SetValue("Y", p.Y);
    }

    string StartCommand => $"\"{(setUp ? Admin.InstalledExe : Environment.ProcessPath)}\"";

    bool StartsAtSignIn()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return string.Equals(key?.GetValue(RunValue) as string, StartCommand, StringComparison.OrdinalIgnoreCase);
    }

    void SetStart(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) key.SetValue(RunValue, StartCommand);
        else key.DeleteValue(RunValue, throwOnMissingValue: false);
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
        if (disposing)
        {
            SystemEvents.DisplaySettingsChanged -= OnDisplayChanged;
            timer.Dispose();
            tray.Visible = false;
            tray.Dispose();
        }
        base.Dispose(disposing);
    }
}
