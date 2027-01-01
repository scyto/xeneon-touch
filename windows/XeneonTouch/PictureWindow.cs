namespace XeneonTouch;

/// <summary>Sliders for the Xeneon Edge's picture settings. They start at what the Xeneon Edge reports.</summary>
sealed class PictureWindow : Form
{
    readonly Func<(ControlConnection? Connection, string Problem)> connect;
    readonly Dictionary<Setting, (TrackBar Slider, Label Value)> rows = [];
    readonly Label status = new() { AutoSize = true, Margin = new(3, 6, 3, 6) };
    readonly Button restore = new() { Text = "Restore defaults", AutoSize = true, Anchor = AnchorStyles.Right };
    readonly System.Windows.Forms.Timer retry = new() { Interval = 1000 };
    readonly SettingSender sender;
    ControlConnection? connection;   // the one the sliders' values came from
    bool showing, reading;

    public PictureWindow(Func<(ControlConnection?, string)> connect)
    {
        this.connect = connect;
        sender = new(async (s, v) => connection is { } c && await c.Write(s, v), Sent);
        (Text, FormBorderStyle, MaximizeBox, MinimizeBox) = ("Xeneon Edge picture", FormBorderStyle.FixedDialog, false, false);
        (AutoScaleMode, AutoSize, AutoSizeMode) = (AutoScaleMode.Dpi, true, AutoSizeMode.GrowAndShrink);
        (StartPosition, ShowInTaskbar, Padding) = (FormStartPosition.CenterScreen, true, new(12));

        var grid = new TableLayoutPanel { AutoSize = true, ColumnCount = 3, Dock = DockStyle.Fill };
        foreach (var s in ControlProtocol.All)
        {
            var slider = new TrackBar
            {
                Minimum = ControlProtocol.Min(s), Maximum = ControlProtocol.Max(s), Width = 300, TickStyle = TickStyle.None, AutoSize = false, Height = 32,
                LargeChange = 10, AccessibleName = s.ToString(),
            };
            var value = new Label { AutoSize = true, Anchor = AnchorStyles.Right, MinimumSize = new(36, 0), TextAlign = ContentAlignment.MiddleRight };
            slider.ValueChanged += (_, _) =>
            {
                value.Text = slider.Value.ToString();
                if (!showing) sender.Set(s, slider.Value);
            };
            grid.Controls.Add(new Label { Text = s.ToString(), AutoSize = true, Anchor = AnchorStyles.Left });
            grid.Controls.Add(slider);
            grid.Controls.Add(value);
            rows[s] = (slider, value);
        }
        // One setting at a time, not iCUE's reset: that interrupts the picture and can bring the wrong EDID back.
        restore.Click += (_, _) => { Log.Write("screen controls: restore defaults"); foreach (var s in ControlProtocol.All) { rows[s].Slider.Value = ControlProtocol.Default(s); sender.Set(s, ControlProtocol.Default(s)); } };
        grid.Controls.Add(status);
        grid.SetColumnSpan(status, 3);
        grid.Controls.Add(restore);
        grid.SetColumnSpan(restore, 3);
        Controls.Add(grid);

        Ready(false, "Reading the settings…");
        retry.Tick += (_, _) => Read();
        Shown += (_, _) => { Read(); retry.Start(); };
        FormClosed += (_, _) => retry.Dispose();
    }

    void Ready(bool ready, string text)
    {
        foreach (var (slider, _) in rows.Values) slider.Enabled = ready;
        restore.Enabled = ready;
        status.Text = text;
    }

    /// <summary>Reads the settings when there's a new connection. The timer tries again until it works.</summary>
    async void Read()
    {
        if (reading || connection is { Open: true }) return;
        reading = true;
        connection = null;
        var (found, problem) = connect();
        var start = DateTime.UtcNow;
        if (found == null) Ready(false, problem);
        else if (await found.ReadSettings() is not { } settings) { if (!IsDisposed) Ready(false, "The Xeneon Edge isn't answering. Trying again…"); }
        else if (!IsDisposed)
        {
            showing = true;
            foreach (var s in ControlProtocol.All)
            {
                var (slider, value) = rows[s];
                slider.Value = Math.Clamp(settings[(int)s], slider.Minimum, slider.Maximum);
                value.Text = slider.Value.ToString();
            }
            showing = false;
            connection = found;
            Log.Write($"screen controls: read {string.Join(", ", ControlProtocol.All.Select(s => $"{s} {settings[(int)s]}"))} in {(DateTime.UtcNow - start).TotalSeconds:F1} s");
            Ready(true, "");
        }
        reading = false;
    }

    void Sent(bool ok, string changes)
    {
        Log.Write($"screen controls: set {changes}: {(ok ? "confirmed" : "the last one wasn't confirmed")}");
        if (IsDisposed || ok) return;
        connection = null;   // read the settings again, so the sliders show what the Xeneon Edge has
        Ready(false, "The Xeneon Edge didn't take the change. Reading the settings…");
    }
}
