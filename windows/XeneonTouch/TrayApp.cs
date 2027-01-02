using System.Diagnostics;
using System.Drawing.Drawing2D;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>The tray icon: watches the display and the touch device, and fixes the resolution and the touch mapping.</summary>
sealed class TrayApp : ApplicationContext
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", RunValue = "XeneonTouch";
    const string SettingsKey = @"Software\XeneonTouch", AlwaysOnValue = "AlwaysOn", CorrectEdidValue = "CorrectEdid", AutoRotateValue = "AutoRotate", StartValue = "StartAtSignIn";
    const string UpdatesValue = "CheckForUpdates", DevBuildsValue = "CheckForDevBuilds", NotifiedValue = "NotifiedUpdate";
    const int DevClicks = 5;                                            // on the version, to look for dev builds instead of releases
    public const string ExitEvent = @"Local\XeneonTouch.Exit";          // set by a newer copy that wants to replace this one
    const int PollMs = 1000;
    const int CorrectTries = 2;                                         // resets for the real EDID alone, until it comes back
    const int OffPolls = 5;                                             // it's out of the desktop for a moment while displays reconnect
    const int LayoutPolls = 10;                                         // a layout that stays this long is the user's, so save it
    const int WrongMonitorPolls = 12;                                   // touch goes elsewhere for a moment when the display reconnects
    const int StrangerPolls = 60;                                       // a placeholder this long without touch isn't the Xeneon Edge
    const int PositionPolls = 10;
    static readonly TimeSpan UpdateInterval = TimeSpan.FromDays(1), UpdateRetry = TimeSpan.FromHours(1);
    static readonly TimeSpan OverrideWait = TimeSpan.FromSeconds(5);    // for an override to show; without it, reset the input

    readonly NotifyIcon tray;
    readonly System.Windows.Forms.Timer timer = new() { Interval = PollMs };
    readonly ToolStripMenuItem pictureLine = new() { Enabled = false }, touchLine = new() { Enabled = false };
    readonly ToolStripMenuItem bridgeItem, turnOnItem, setupItem, removeItem, mapItem, recoverItem, alwaysOnItem, correctEdidItem, autoRotateItem, startItem, exitItem;
    readonly ToolStripMenuItem versionItem, updateItem, updatesItem, checkItem;
    readonly Icon ok = DrawIcon(Color.FromArgb(0x3D, 0xB8, 0x6A)), attention = DrawIcon(Color.Orange), off = DrawIcon(Color.Gray);
    readonly SynchronizationContext ui;
    readonly EventWaitHandle exitEvent = new(false, EventResetMode.AutoReset, ExitEvent);
    readonly RegisteredWaitHandle exitWait;

    Picture picture;
    TouchTarget target;
    string lastState = "", xeneonPath = "";
    string placedSet = "";       // the set of displays whose layout was last put back
    string currentLayout = "";
    string? recoveryText;        // set while a recovery runs
    bool setUp, recovering, recoveryFailed, busy;
    int offPolls, turnOnTries, layoutPolls, wrongMonitorPolls, strangerPolls, applyTries, overrideTries, modeTries, correctTries;
    DateTime nextApply;
    Action? balloonClick;
    PictureWindow? pictureWindow;
    TouchTest? touchTest;
    bool bridgeUpdating;
    ControlConnection? controls;   // open while the picture window or auto rotation needs it
    int? position, turnedTo;       // how the Xeneon Edge stands, and the position the picture was last turned to
    int positionPolls;
    AvailableUpdate? newVersion;   // on GitHub
    bool checkingUpdates, updating, keepMenu;
    int versionClicks;
    DateTime nextUpdateCheck;
    bool askingPosition;
    string controlNote = "", rotationNote = "";   // the last ones logged, so what repeats is logged once

    public TrayApp()
    {
        ui = new WindowsFormsSynchronizationContext();
        SynchronizationContext.SetSynchronizationContext(ui);   // the first Poll runs before the message loop does
        bridgeItem = new("", null, (_, _) => UpdateBridge());
        turnOnItem = new("Turn on the Xeneon Edge", null, (_, _) => TurnOn());
        setupItem = new("Set up (asks for an administrator)", null, (_, _) => SetUp());
        removeItem = new("Remove", null, (_, _) => Remove());
        mapItem = new("Map touch to the Xeneon Edge", null, (_, _) => MapTouch());
        recoverItem = new("Reset the Xeneon Edge's HDMI input", null, (_, _) => Recover(asked: true));
        alwaysOnItem = new("Always turn on the Xeneon Edge", null, (_, _) => AlwaysOn = !AlwaysOn);
        correctEdidItem = new("Correct incorrect EDID", null, (_, _) => { CorrectEdid = !CorrectEdid; correctTries = 0; Poll(); })
        {
            ToolTipText = "Resets the HDMI input to bring the real EDID back, even when the resolution is right. iCUE needs it for widgets. The screen goes black once.",
        };
        autoRotateItem = new("Auto rotation", null, (_, _) => { AutoRotate = !AutoRotate; Log.Write($"auto rotation {(AutoRotate ? "on" : "off")}"); turnedTo = null; rotationNote = ""; Poll(); })
        {
            ToolTipText = "Turns the picture when you turn the Xeneon Edge. While iCUE is running on the Xeneon Edge's own USB cable, it's left to iCUE.",
        };
        startItem = new("Start at sign-in", null, (_, _) => StartAtSignIn = !StartAtSignIn);
        exitItem = new("Exit", null, (_, _) => ExitThread());
        versionItem = new("", null, (_, _) => VersionClicked());
        versionItem.MouseDown += (_, _) => keepMenu = true;
        updateItem = new("", null, (_, _) => InstallUpdate());
        updatesItem = new("Check for updates every day", null, (_, _) => { CheckUpdates = !CheckUpdates; nextUpdateCheck = default; Poll(); });
        checkItem = new("Check for updates now", null, (_, _) => FindUpdate(asked: true));
        var menu = new ContextMenuStrip();
        menu.Closing += (_, e) => { e.Cancel = keepMenu && e.CloseReason == ToolStripDropDownCloseReason.ItemClicked; keepMenu = false; };
        menu.Items.AddRange([
            versionItem, updateItem, pictureLine, touchLine,
            new ToolStripSeparator(), new ToolStripMenuItem("Picture…", null, (_, _) => ShowPicture()),
            new ToolStripMenuItem("Test touch…", null, (_, _) => TestTouch()), bridgeItem, turnOnItem, setupItem, mapItem, recoverItem,
            new ToolStripSeparator(), alwaysOnItem, correctEdidItem, autoRotateItem, startItem, updatesItem, checkItem,
            new ToolStripMenuItem("Open log", null, (_, _) => Process.Start(new ProcessStartInfo(Log.File) { UseShellExecute = true })),
            removeItem, exitItem]);
        menu.Opening += (_, _) => { versionClicks = 0; Poll(); updatesItem.Checked = CheckUpdates; startItem.Checked = StartAtSignIn; alwaysOnItem.Checked = AlwaysOn; correctEdidItem.Checked = CorrectEdid; autoRotateItem.Checked = AutoRotate; };

        tray = new() { ContextMenuStrip = menu, Icon = off, Text = "Xeneon Touch", Visible = true };
        tray.BalloonTipClicked += (_, _) => balloonClick?.Invoke();

        DisplayPower.Watch();
        setUp = Admin.IsSetUp();
        if (setUp) ClearRunKey();
        SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
        exitWait = ThreadPool.RegisterWaitForSingleObject(exitEvent, (_, _) => ui.Post(_ => { if (!recovering && !busy && !bridgeUpdating) ExitThread(); }, null), null, Timeout.Infinite, false);
        timer.Tick += (_, _) => Poll();
        timer.Start();
        Poll();
        DeleteDownload();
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
        if (xeneon != null && xeneon.Path != xeneonPath) { xeneonPath = xeneon.Path; placedSet = ""; turnedTo = null; applyTries = overrideTries = modeTries = 0; }
        if (picture is Picture.Absent or Picture.Off or Picture.Unsure) { xeneonPath = ""; recoveryFailed = false; }

        switch (picture)
        {
            case Picture.Overridden when modeTries < 3 && !Native.IsNative(xeneon!):
                // To Windows this is another monitor, with its own resolution.
                modeTries++;
                Native.SetNative(xeneon!, SavedPosition(s, xeneon!));
                KeepLayout(xeneon!);
                break;
            case Picture.Overridden when CorrectEdid && !recovering && correctTries < CorrectTries:
                correctTries++;
                Recover(asked: true);
                break;
            case Picture.Real or Picture.Overridden:
                recoveryFailed = false;
                if (picture == Picture.Real) correctTries = 0;
                KeepLayout(xeneon!);
                break;
            case Picture.Placeholder when !recovering && !recoveryFailed && !OverrideComing(xeneon!):
                Recover(asked: CorrectEdid);
                break;
        }

        FollowPosition(xeneon);
        if (DateTime.UtcNow >= nextUpdateCheck && CheckUpdates) FindUpdate(asked: false);

        // For the next time the placeholder shows on this output.
        if (xeneon != null && target != TouchTarget.NoTouch && setUp && overrideTries < 3 && DateTime.UtcNow >= nextApply && Admin.LacksOverride(Logic.Connector(xeneon.Path)))
        {
            overrideTries++;
            StartApply();
        }

        // Another device is on an output that has the override: the task removes it. Only while the displays are on, because
        // the Xeneon Edge's touch goes when they turn off.
        strangerPolls = setUp && DisplayPower.On && Logic.Strangers(s).Any(m => Admin.HasOverride(Logic.Connector(m.Path))) ? strangerPolls + 1 : 0;
        if (strangerPolls == StrangerPolls) StartApply();

        offPolls = picture == Picture.Off && !recovering ? offPolls + 1 : 0;
        if (picture is not Picture.Off) turnOnTries = 0;
        if (offPolls > 0 && offPolls % OffPolls == 0 && AlwaysOn && turnOnTries < 3) { turnOnTries++; TurnOn(); return; }
        if (offPolls == OffPolls && !AlwaysOn) Balloon("Windows isn't using the Xeneon Edge", "Click here to turn it on.", TurnOn);

        bool wrongMonitor = picture is Picture.Real or Picture.Overridden && target == TouchTarget.OtherMonitor && !busy && !recovering;
        wrongMonitorPolls = wrongMonitor ? wrongMonitorPolls + 1 : 0;
        if (target == TouchTarget.XeneonEdge) applyTries = 0;
        if (wrongMonitor && setUp && applyTries < 3 && DateTime.UtcNow >= nextApply) { applyTries++; StartApply(); }
        if (wrongMonitorPolls == WrongMonitorPolls)
            Balloon("Touch goes to the wrong monitor", "Click here to map it to the Xeneon Edge. Windows will ask for an administrator.", MapTouchElevated);

        Show();
    }

    /// <summary>
    /// Turns the picture when the Xeneon Edge is turned. Only when its position changes, so a rotation the user picks in Windows
    /// stays. It reports a turn by itself; asking now and then covers a report that got lost.
    /// </summary>
    async void FollowPosition(MonitorInfo? xeneon)
    {
        if (!AutoRotate)
        {
            if (pictureWindow == null) { controls?.Dispose(); controls = null; }
            return;
        }
        void Note(string text) { if (text != rotationNote) Log.Write("auto rotation: " + (rotationNote = text)); }
        var (connection, problem) = Controls();
        if (connection is not { } c) { position = null; Note("waiting: " + problem); return; }
        if (positionPolls++ % PositionPolls == 0 || position == null)
        {
            if (askingPosition) return;
            askingPosition = true;
            await c.AskPosition();
            askingPosition = false;
        }
        if (position is not { } now) { Note("waiting: the Xeneon Edge hasn't said how it stands"); return; }
        if (now == turnedTo) return;
        if (recovering || xeneon == null || picture is not (Picture.Real or Picture.Overridden)) { Note($"position {now}, waiting for the display"); return; }
        if (!c.ThroughBridge && ICueRuns()) { Note($"position {now}, left to iCUE"); return; }
        turnedTo = now;
        Note($"position {now}, picture was at {Native.Orientation(xeneon)}");
        Native.Rotate(xeneon, now);
    }

    /// <summary>iCUE turns the picture itself, but it can't see the Xeneon Edge through the bridge.</summary>
    static bool ICueRuns()
    {
        var found = Process.GetProcessesByName("iCUE");
        foreach (var p in found) p.Dispose();
        return found.Length > 0;
    }

    /// <summary>The connection to the Xeneon Edge's controls, opened if needed, or why there is none.</summary>
    (ControlConnection? Connection, string Problem) Controls()
    {
        if (controls is { Open: true }) return (controls, "");
        position = null;
        (controls, var problem) = ControlDevice.Open();
        void Note(string text) { if (text != controlNote) Log.Write("screen controls: " + (controlNote = text)); }
        Note(controls == null ? problem : controls.ThroughBridge ? $"open through the bridge ({Bridge.Version})" : "open");
        if (controls != null) controls.Note += Note;
        if (controls != null) controls.Position += p => { if (position != p) Log.Write($"position {position = p}"); };
        return (controls, problem);
    }

    void ShowPicture()
    {
        if (pictureWindow == null)
        {
            pictureWindow = new(Controls) { Icon = ok };
            pictureWindow.FormClosed += (_, _) => pictureWindow = null;
            pictureWindow.Show();
        }
        pictureWindow.Activate();
    }

    /// <summary>
    /// When the Xeneon Edge or another display comes back, puts all of them where they were with the same set of displays.
    /// After that a move is the user's, so save it.
    /// </summary>
    void KeepLayout(MonitorInfo xeneon)
    {
        var monitors = Native.TakeSnapshot().Monitors;
        if (Layout.Of(monitors.Select(m => (m, Native.Position(m))), xeneon) is not { } layout) return;
        var set = Layout.SetName(layout.Keys);
        var now = Layout.Write(layout);
        if (set != placedSet)
        {
            placedSet = set;
            if (Layout.Load(set) is { } saved && Layout.Write(saved) != now)
                Native.Place(monitors.Select(m => (m, saved[Layout.Name(m, xeneon)])));
            currentLayout = "";
        }
        else if (now != currentLayout) { currentLayout = now; layoutPolls = 0; }
        else if (++layoutPolls == LayoutPolls) Layout.Save(layout);
    }

    /// <summary>Where the Xeneon Edge was with the displays that are on now, or null.</summary>
    static Point? SavedPosition(Snapshot s, MonitorInfo xeneon) =>
        Layout.Load(Layout.SetName(s.Monitors.Where(m => m.Path != xeneon.Path).Append(xeneon).Select(m => Layout.Name(m, xeneon)))) is { } saved
            ? saved[Layout.Name(xeneon, xeneon)] : null;

    void TurnOn()
    {
        var s = Native.TakeSnapshot();
        if (Logic.FindOff(s, Admin.KnownConnectors()) is not { } off) return;
        // Not at 0,0 (it was the main display): Place does that once it's on. Without a saved place, to the right of the others.
        var place = SavedPosition(s, off) is { } p && p != Point.Empty ? p : new Point(SystemInformation.VirtualScreen.Right, 0);
        if (!Native.SetNative(off, place)) Balloon("The Xeneon Edge didn't turn on", "Press Win+P and choose Extend.");
        Poll();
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
            Picture.Overridden => "Display: connected (wrong EDID, right resolution)",
            Picture.Off => "Display: connected, but Windows isn't using it",
            Picture.Placeholder => "Display: wrong EDID. Replug its HDMI cable.",
            Picture.Unsure => "Display: may be the Xeneon Edge with a wrong EDID. Replug its HDMI cable, or reset it below.",
            _ => "Display: not connected",
        };
        touchLine.Text = target switch
        {
            TouchTarget.XeneonEdge => "Touch: on the Xeneon Edge",
            TouchTarget.OtherMonitor => "Touch: on another monitor",
            _ => "Touch: not connected",
        };
        bool good = picture is Picture.Real or Picture.Overridden;
        turnOnItem.Visible = picture == Picture.Off && !recovering;
        setupItem.Visible = !setUp;
        removeItem.Visible = startItem.Visible = setUp;
        setupItem.Enabled = removeItem.Enabled = !busy && !recovering;
        mapItem.Enabled = good && target == TouchTarget.OtherMonitor && !busy;
        recoverItem.Enabled = picture is Picture.Placeholder or Picture.Overridden or Picture.Unsure && !recovering;
        versionItem.Text = $"Xeneon Touch {Log.Version}{(DevBuilds ? " (dev build checks on)" : "")}";
        updateItem.Visible = newVersion != null;
        updateItem.Text = updating ? $"Downloading {newVersion?.Label}…" : Admin.RunningInstalled ? $"Update to {newVersion?.Label}" : $"Xeneon Touch {newVersion?.Label} is available…";
        updateItem.Enabled = !updating;
        checkItem.Enabled = !checkingUpdates && !updating;
        bridgeItem.Visible = bridgeUpdating || Bridge.UpdateAvailable;
        bridgeItem.Enabled = !bridgeUpdating && !recovering;
        bridgeItem.Text = $"Update the bridge's firmware to {Bridge.BundledVersion}…";
        exitItem.Enabled = !recovering && !bridgeUpdating;   // stopping a recovery halfway could leave the Xeneon Edge on its USB-C input

        bool bad = recovering || picture is Picture.Placeholder or Picture.Off or Picture.Unsure || (good && target == TouchTarget.OtherMonitor);
        tray.Icon = bad ? attention : good ? ok : off;
        var tip = $"Xeneon Touch\n{pictureLine.Text}\n{touchLine.Text}";
        tray.Text = tip.Length > 127 ? tip[..127] : tip;
    }

    /// <summary>The Xeneon Edge's place on the desktop, or the main display's if Windows isn't using it.</summary>
    static (Rectangle Bounds, int Orientation) XeneonScreen()
    {
        var s = Native.TakeSnapshot();
        // Unsure: a placeholder that may be it is a better guess than the main display.
        var known = Admin.KnownConnectors();
        var xeneon = Logic.Xeneon(s, known) ?? Logic.FindUnsure(s, known);
        if (xeneon != null && Native.Bounds(xeneon) is { } bounds) return (bounds, Native.Orientation(xeneon));
        Log.Write($"no Xeneon Edge on the desktop to show a window on (monitors: {string.Join(", ", s.Monitors.Select(m => Logic.PnpId(m.Path)))}, touch: {s.Touch.Count})");
        return (Screen.PrimaryScreen!.Bounds, 0);
    }

    async void FindUpdate(bool asked)
    {
        if (checkingUpdates || updating) return;
        checkingUpdates = true;
        bool dev = DevBuilds;
        var kind = dev ? "dev build" : "release";
        string? problem = null;
        try { newVersion = await Updates.Find(Log.Version, Log.Release, dev, Updates.Get); }
        catch (Exception e) { problem = e is TaskCanceledException ? "GitHub didn't answer." : e.Message; }
        checkingUpdates = false;
        if (dev != DevBuilds) { newVersion = null; FindUpdate(asked); return; }   // switched meanwhile
        nextUpdateCheck = DateTime.UtcNow + (problem == null ? UpdateInterval : UpdateRetry);
        Log.Write($"update check ({kind}s): {problem ?? newVersion?.Label ?? "nothing newer"}");
        if (problem != null) { if (asked) Balloon("Couldn't check for updates", problem); }
        else if (newVersion == null) { if (asked) Balloon("Xeneon Touch is up to date", $"There is no newer {kind} than {Log.Version}."); }
        else if (asked || Notified != newVersion.Label)
        {
            Notified = newVersion.Label;
            Balloon($"Xeneon Touch {newVersion.Label} is available", Admin.RunningInstalled ? "Click here to update. Windows asks for an administrator." : "Click here to open the download page.", InstallUpdate);
        }
        Show();
    }

    /// <summary>
    /// Downloads the newer version and starts it. It closes this copy, replaces it and starts the installed copy again (see
    /// Program.Update). A copy that isn't installed can't be replaced that way, so that opens the download page.
    /// </summary>
    async void InstallUpdate()
    {
        if (newVersion is not { } update || updating) return;
        if (!Admin.RunningInstalled) { Process.Start(new ProcessStartInfo(update.Page) { UseShellExecute = true }); return; }
        // Closing halfway through these could leave the Xeneon Edge without a picture, or the bridge without firmware.
        bool NotNow()
        {
            if (!recovering && !busy && !bridgeUpdating) return false;
            Balloon("Xeneon Touch is busy", "Try the update again in a minute.");
            return true;
        }
        if (NotNow()) return;
        updating = true;
        Show();
        Log.Write($"updating to {update.Label}");
        try
        {
            var exe = await Task.Run(() => Updates.Fetch(update, UpdateFolder));
            if (FileVersionInfo.GetVersionInfo(exe).ProductVersion != update.Label) throw new UpdateException("The download is another version.");
            if (!NotNow()) Process.Start(new ProcessStartInfo(exe, Program.AskedUpdate) { UseShellExecute = true });
        }
        catch (Exception e)
        {
            Log.Write($"update: {e}");
            Balloon("The update didn't work", e is UpdateException or HttpRequestException ? e.Message : "The log has the details.");
        }
        updating = false;
        Show();
    }

    static readonly string UpdateFolder = Path.Combine(Path.GetDirectoryName(Log.File)!, "update");

    /// <summary>Deletes the last update's download, once the program in it has closed.</summary>
    async void DeleteDownload()
    {
        await Task.Delay(TimeSpan.FromSeconds(30));
        if (updating) return;   // it uses the same folder, and empties it first
        try { if (Directory.Exists(UpdateFolder)) Directory.Delete(UpdateFolder, recursive: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Write("couldn't delete the update's download: " + e.Message); }
    }

    void VersionClicked()
    {
        if (++versionClicks < DevClicks) return;
        versionClicks = 0;
        DevBuilds = !DevBuilds;
        Log.Write($"dev build checks {(DevBuilds ? "on" : "off")}");
        newVersion = null;
        Show();
        FindUpdate(asked: true);
    }

    void TestTouch()
    {
        if (touchTest == null)
        {
            touchTest = new(XeneonScreen);
            touchTest.FormClosed += (_, _) => touchTest = null;
            touchTest.Show();
        }
        touchTest.Activate();
    }

    async void UpdateBridge()
    {
        if (bridgeUpdating || MessageBox.Show($"Update the bridge's firmware? Touch pauses, then the Xeneon Edge asks you to hold {Bridge.Fingers} fingers still on it for 3 seconds. That confirms the update in person.",
                "Xeneon Touch", MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        bridgeUpdating = true;
        touchTest?.Close();
        string? problem;
        try { problem = await new BridgeUpdate(XeneonScreen().Bounds).Run(); }
        catch (Exception e) { Log.Write("bridge update: " + e); problem = "It didn't work. The log has the details."; }
        bridgeUpdating = false;
        if (problem != null) Log.Write("bridge update: " + problem);
        Balloon(problem == null ? "Bridge updated" : "The bridge wasn't updated", problem ?? $"It now has firmware {Bridge.BundledVersion}.");
        Poll();
    }

    async void Recover(bool asked)
    {
        if (recovering) return;
        recovering = true;
        // The user chose this for a display the app wasn't sure of (it never starts it by itself).
        var known = Admin.KnownConnectors();
        string[] chosen = Logic.FindUnsure(Native.TakeSnapshot(), known) is { } unsure ? [Logic.Connector(unsure.Path)] : [];
        var recovery = new Recovery(() => [.. Admin.KnownConnectors(), .. chosen], asked, text => ui.Post(_ => { if (recovering) { recoveryText = text; Show(); } }, null));
        bool fixedIt = false;
        try { fixedIt = await Task.Run(recovery.Run); }
        catch (Exception e) { Log.Write("recovery: " + e); }
        recovering = false;
        recoveryText = null;
        recoveryFailed = !fixedIt;
        if (fixedIt) Balloon("Xeneon Edge display fixed", "It started with the wrong EDID. The right one is back.");
        else switch (Logic.PictureOf(Native.TakeSnapshot(), Admin.KnownConnectors()))
        {
            case Picture.Placeholder or Picture.Unsure:
                Balloon("Xeneon Edge has the wrong EDID", "Resetting its HDMI input didn't work. Replug its HDMI cable.");
                break;
            case Picture.Overridden when asked:
                Balloon("Xeneon Edge still has the wrong EDID", "The resolution is right, but the reset didn't bring the real EDID back.");
                break;
        }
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
        StartAtSignIn = true;
        if (Admin.RunningInstalled) { Poll(); return; }
        Program.RestartAs = Admin.InstalledExe;
        ExitThread();
    }

    async void Remove()
    {
        if (MessageBox.Show("Remove Xeneon Touch's changes from Windows? This deletes the scheduled tasks, the EDID override and the installed app.",
                "Xeneon Touch", MessageBoxButtons.OKCancel) != DialogResult.OK) return;
        if (!await Elevated(Admin.Remove, "Xeneon Touch is removed", "Its changes to Windows are undone.")) return;
        ClearRunKey();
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

    /// <summary>Reset the input for the real EDID even when the override has put the resolution right. Off unless the user turns it on.</summary>
    static bool CorrectEdid
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(CorrectEdidValue) is 1; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(CorrectEdidValue, value ? 1 : 0); }
    }

    /// <summary>Turn the picture when the Xeneon Edge is turned. Off unless the user turns it on.</summary>
    static bool AutoRotate
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(AutoRotateValue) is 1; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(AutoRotateValue, value ? 1 : 0); }
    }

    /// <summary>Look for a newer version at start and once a day. On unless the user turns it off.</summary>
    static bool CheckUpdates
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(UpdatesValue) is not 0; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(UpdatesValue, value ? 1 : 0); }
    }

    /// <summary>For testing: look for builds of the dev branch instead of releases.</summary>
    static bool DevBuilds
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(DevBuildsValue) is 1; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(DevBuildsValue, value ? 1 : 0); }
    }

    /// <summary>The newer version last told about, so each is told about once.</summary>
    static string? Notified
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(NotifiedValue) as string; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(NotifiedValue, value ?? ""); }
    }

    /// <summary>Turn the Xeneon Edge on whenever Windows leaves it out of the desktop, without asking.</summary>
    static bool AlwaysOn
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(AlwaysOnValue) is not 0; }
        set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(AlwaysOnValue, value ? 1 : 0); }
    }

    /// <summary>Read when the sign-in task, which setup makes, starts the app (see Admin). On unless the user turns it off.</summary>
    public static bool StartAtSignIn
    {
        get { using var key = Registry.CurrentUser.OpenSubKey(SettingsKey); return key?.GetValue(StartValue) is not 0; }
        private set { using var key = Registry.CurrentUser.CreateSubKey(SettingsKey); key.SetValue(StartValue, value ? 1 : 0); }
    }

    /// <summary>Versions without the sign-in task started from here.</summary>
    static void ClearRunKey()
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        key.DeleteValue(RunValue, throwOnMissingValue: false);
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
            exitWait.Unregister(null);
            exitEvent.Dispose();
            timer.Dispose();
            pictureWindow?.Dispose();
            touchTest?.Dispose();
            controls?.Dispose();
            tray.Visible = false;
            tray.Dispose();
        }
        base.Dispose(disposing);
    }
}
