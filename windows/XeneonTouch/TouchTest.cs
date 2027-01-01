using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>
/// Fills the Xeneon Edge and shows every finger. Rings: what the touch controller reports, read as raw input. Crosshairs: where
/// Windows puts those touches. If the rings follow the fingers and the crosshairs don't, touch is mapped to the wrong monitor.
/// </summary>
sealed class TouchTest : FullScreenForm
{
    [StructLayout(LayoutKind.Sequential)] struct RAWINPUTDEVICE { public ushort UsagePage, Usage; public uint Flags; public IntPtr Window; }
    [StructLayout(LayoutKind.Sequential)] struct RAWINPUTHEADER { public uint Type, Size; public IntPtr Device, Param; }
    [StructLayout(LayoutKind.Sequential)]
    struct GESTUREINFO { public uint Size, Flags, Id; public IntPtr Window; public short X, Y; public uint Instance, Sequence; public ulong Arguments; public uint ExtraSize; }

    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] devices, uint count, uint size);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr input, uint command, [Out] byte[]? data, ref uint size, uint headerSize);
    [DllImport("user32.dll")] static extern bool GetGestureInfo(IntPtr handle, ref GESTUREINFO info);

    const int WM_INPUT = 0xFF, WM_GESTURE = 0x119, WM_POINTERUPDATE = 0x245, WM_POINTERDOWN = 0x246, WM_POINTERUP = 0x247;
    const ushort DigitizerPage = 0x0D, TouchScreenUsage = 0x04;
    static readonly Color[] Colours = [Color.Red, Color.Yellow, Color.LimeGreen, Color.DodgerBlue, Color.MediumPurple, Color.Orange, Color.Turquoise, Color.HotPink, Color.Peru, Color.Aquamarine];

    readonly Dictionary<int, Point> pointers = [];
    readonly Func<(Rectangle Bounds, int Orientation)> screen;
    int position;   // how the picture is turned: the controller reports in the panel's own orientation
    IReadOnlyDictionary<int, PointF> fingers = new Dictionary<int, PointF>();
    int most;
    string gesture = "none yet";

    public TouchTest(Func<(Rectangle, int)> screen)
    {
        this.screen = screen;
        (Text, Icon) = ("Xeneon Touch test", SystemIcons.Application);
        (FormBorderStyle, StartPosition, TopMost) = (FormBorderStyle.None, FormStartPosition.Manual, true);
        Fill();
        (BackColor, DoubleBuffered, KeyPreview) = (Color.Black, true, true);
        var close = new Button { Text = "Close", AutoSize = true, Font = new("Segoe UI", 14), BackColor = SystemColors.Control, Anchor = AnchorStyles.Top | AnchorStyles.Right };
        close.Click += (_, _) => Close();
        Controls.Add(close);
        close.Location = new(ClientSize.Width - close.Width - 24, 24);
        Shown += (_, _) => Fill();   // again: a monitor with another scale can move or resize a new window
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Close(); };
    }

    void Fill() => (Bounds, position) = screen();

    void OnDisplayChanged(object? sender, EventArgs e) => BeginInvoke(Fill);   // turned while the test is open

    static void Listen(uint flags, IntPtr window)
    {
        if (!RegisterRawInputDevices([new() { UsagePage = DigitizerPage, Usage = TouchScreenUsage, Flags = flags, Window = window }], 1, (uint)Marshal.SizeOf<RAWINPUTDEVICE>()))
            Log.Write($"touch test: raw input: error {Marshal.GetLastWin32Error()}");
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        const uint RIDEV_INPUTSINK = 0x100;   // also when Windows sends the touches to another monitor
        Listen(RIDEV_INPUTSINK, Handle);
        SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
    }

    protected override void OnHandleDestroyed(EventArgs e)
    {
        SystemEvents.DisplaySettingsChanged -= OnDisplayChanged;
        const uint RIDEV_REMOVE = 1;
        Listen(RIDEV_REMOVE, IntPtr.Zero);
        base.OnHandleDestroyed(e);
    }

    protected override void WndProc(ref Message m)
    {
        switch (m.Msg)
        {
            case WM_INPUT: ReadFingers(m.LParam); break;
            case WM_POINTERDOWN or WM_POINTERUPDATE or WM_POINTERUP:
                int id = (int)(m.WParam & 0xFFFF);
                if (m.Msg == WM_POINTERUP) pointers.Remove(id);
                else pointers[id] = PointToClient(new((short)(m.LParam & 0xFFFF), (short)((m.LParam >> 16) & 0xFFFF)));
                Invalidate();
                break;
            case WM_GESTURE:
                var info = new GESTUREINFO { Size = (uint)Marshal.SizeOf<GESTUREINFO>() };
                if (GetGestureInfo(m.LParam, ref info) && info.Id switch { 3 => "zoom", 4 => "pan", 5 => "rotate", 6 => "two-finger tap", 7 => "press and tap", _ => null } is { } name)
                    gesture = name;
                break;
        }
        base.WndProc(ref m);   // also turns touches into clicks, for the Close button
    }

    void ReadFingers(IntPtr input)
    {
        const uint RID_INPUT = 0x10000003;
        uint header = (uint)Marshal.SizeOf<RAWINPUTHEADER>(), size = 0;
        if (GetRawInputData(input, RID_INPUT, null, ref size, header) != 0 || size < header + 8) return;
        var data = new byte[size];
        if (GetRawInputData(input, RID_INPUT, data, ref size, header) != size) return;
        // After the header: the size of a report, how many, and the reports.
        int length = BitConverter.ToInt32(data, (int)header), count = BitConverter.ToInt32(data, (int)header + 4), at = (int)header + 8;
        for (int i = 0; i < count && length > 0 && at + length <= data.Length; i++, at += length)
            if (TouchReport.Fingers(data.AsSpan(at, length)) is { } now)
            {
                fingers = now;
                most = Math.Max(most, now.Count);
                Invalidate();
            }
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        foreach (var (id, finger) in fingers)
        {
            var p = TouchReport.Turned(finger, position);
            using var pen = new Pen(Colours[id % Colours.Length], 7);
            g.DrawEllipse(pen, p.X * ClientSize.Width - 55, p.Y * ClientSize.Height - 55, 110, 110);
        }
        using (var pen = new Pen(Color.White, 4))
            foreach (var p in pointers.Values)
            {
                g.DrawLine(pen, p.X - 40, p.Y, p.X + 40, p.Y);
                g.DrawLine(pen, p.X, p.Y - 40, p.X, p.Y + 40);
            }
        using Font large = new("Segoe UI", 16, FontStyle.Bold), small = new("Segoe UI", 11);
        var line = $"Fingers: {fingers.Count}   Most at once: {most}   Gesture: {gesture}";
        TextRenderer.DrawText(g, line, large, new Point(24, 20), Color.White);
        TextRenderer.DrawText(g, "Rings: fingers the touch controller reports. Crosshairs: where Windows puts them. Esc or Close to exit.",
            small, new Point(24, 28 + large.Height), Color.LightGray);
    }
}
