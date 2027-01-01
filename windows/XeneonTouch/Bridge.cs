using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace XeneonTouch;

/// <summary>The Pico bridge as Windows sees it, and the firmware in this app.</summary>
static class Bridge
{
    static readonly Guid UsbDevice = new("a5dcbf10-6530-11d2-901f-00c04fb951ed"), SerialPort = new("86e0d1e0-8089-11d0-9ce4-08003e301f73");

    static byte[]? Resource(string name)
    {
        using var s = typeof(Bridge).Assembly.GetManifestResourceStream(name);
        if (s == null) return null;
        var bytes = new byte[s.Length];
        s.ReadExactly(bytes);
        return bytes;
    }

    /// <summary>The firmware built with this app. Null in a build without it (see XeneonTouch.csproj).</summary>
    public static byte[]? Firmware => Resource("bridge.uf2");
    static readonly string[] Bundled = Resource("bridge.version") is { } v ? System.Text.Encoding.UTF8.GetString(v).Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries) : [];
    public static readonly string? BundledVersion = Bundled.FirstOrDefault();

    /// <summary>Whether this app has newer firmware than the connected bridge.</summary>
    public static bool UpdateAvailable => Version is { } installed &&
        Logic.BridgeUpdateAvailable(installed, Revision ?? 0, BundledVersion, Bundled.Length > 1 && int.TryParse(Bundled[1], out int build) ? build : 0);

    static string? Find(Guid type) => Native.InterfacePaths(type).FirstOrDefault(p => p.Contains(Ids.BridgeUsb, StringComparison.OrdinalIgnoreCase));

    /// <summary>The connected bridge's firmware version (its USB serial number), or null without a bridge.</summary>
    public static string? Version => Find(UsbDevice) is { } path ? Logic.BridgeVersion(path) : null;

    [StructLayout(LayoutKind.Sequential)] struct HIDD_ATTRIBUTES { public uint Size; public ushort Vendor, Product, Version; }
    [DllImport("hid.dll")] static extern bool HidD_GetAttributes(SafeFileHandle device, ref HIDD_ATTRIBUTES attributes);

    /// <summary>How many fingers the connected bridge asks for: its firmware counts them, and older firmware wants five.</summary>
    public static string Fingers => Revision >= Ids.BridgeRevision ? "four" : "five";   // five is enough for either

    /// <summary>The connected bridge's USB device version.</summary>
    static int? Revision
    {
        get
        {
            foreach (var path in Native.InterfacePaths(Native.HidInterface).Where(p => p.Contains(Ids.BridgeUsb, StringComparison.OrdinalIgnoreCase)))
            {
                using var handle = Native.OpenDevice(path, readWrite: false);
                var a = new HIDD_ATTRIBUTES { Size = (uint)Marshal.SizeOf<HIDD_ATTRIBUTES>() };
                if (!handle.IsInvalid && HidD_GetAttributes(handle, ref a)) return a.Version;
            }
            return null;
        }
    }

    /// <summary>
    /// Asks the bridge to restart in its bootloader, as a drive. It only does so once someone holds four fingers on the Xeneon
    /// Edge (see bridge/README.md), so a program can't.
    /// </summary>
    public static async Task<bool> ArmUpdate()
    {
        if (Find(SerialPort) is not { } path) return false;
        using var handle = Native.OpenDevice(path, readWrite: true, shared: false);
        if (handle.IsInvalid) { Log.Write($"bridge update: can't open its serial port: error {Marshal.GetLastWin32Error()}"); return false; }
        try
        {
            using var port = new FileStream(handle, FileAccess.ReadWrite, bufferSize: 0, isAsync: true);
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(2));
            await port.WriteAsync("\nBOOT\n"u8.ToArray(), limit.Token);
            return true;
        }
        catch (Exception e) when (e is IOException or OperationCanceledException) { Log.Write("bridge update: " + e.Message); return false; }
    }

    /// <summary>The drives of RP2350 boards in their bootloader. Only drives with that name are read.</summary>
    public static HashSet<string> BootloaderDrives()
    {
        var found = new HashSet<string>();
        foreach (var d in DriveInfo.GetDrives())
            try
            {
                if (d is { DriveType: DriveType.Removable, IsReady: true, VolumeLabel: "RP2350" } &&
                    File.ReadAllText(Path.Combine(d.Name, "INFO_UF2.TXT")).Contains("RP2350")) found.Add(d.Name);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // coming or going
        return found;
    }

    /// <summary>
    /// Writes the firmware to the bootloader's drive. The board restarts by itself once it has all of it, often before Windows
    /// has finished, so an error here doesn't mean it failed: the version it comes back with tells.
    /// </summary>
    public static void Install(string drive, byte[] firmware)
    {
        try
        {
            using var f = new FileStream(Path.Combine(drive, "firmware.uf2"), FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, FileOptions.WriteThrough);
            f.Write(firmware);
            f.Flush(flushToDisk: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log.Write("bridge update: copy ended with: " + e.Message); }
    }
}

/// <summary>
/// Installs the firmware in this app on the bridge: asks for the hold on the Xeneon Edge itself, copies the
/// firmware, and waits for the bridge to come back with it.
/// </summary>
sealed class BridgeUpdate(Rectangle screen)
{
    static readonly TimeSpan HoldLimit = TimeSpan.FromSeconds(15);     // matches BOOT_ARM_MS in the firmware
    static readonly TimeSpan DriveLimit = TimeSpan.FromSeconds(20);    // for the drive, once the bridge has restarted
    static readonly TimeSpan ReturnLimit = TimeSpan.FromSeconds(30);

    /// <summary>Null when the new firmware runs, else what to tell the user.</summary>
    public async Task<string?> Run()
    {
        if (Bridge.Firmware is not { } firmware || Bridge.BundledVersion is not { } version) return "This build has no bridge firmware in it.";
        // A board that's in its bootloader already isn't the bridge: never write to it.
        var others = await Task.Run(Bridge.BootloaderDrives);
        var fingers = Bridge.Fingers;
        if (!await Bridge.ArmUpdate()) return "The bridge's serial port didn't open. Close other programs that use it, then try again.";
        Log.Write($"bridge update from {Bridge.Version} to {version}: waiting for the hold");

        using var prompt = new HoldPrompt(screen);
        prompt.Show();
        var start = DateTime.UtcNow;
        DateTime? left = null;   // when the bridge went, so the hold worked
        string? drive;
        while ((drive = left == null ? null : (await Task.Run(Bridge.BootloaderDrives)).Except(others).FirstOrDefault()) == null)
        {
            if (left == null && prompt.Cancelled) return "Cancelled. Touch comes back within 15 seconds.";
            if (left == null && Bridge.Version == null) { left = DateTime.UtcNow; prompt.Say("Installing the firmware…", "Don't unplug the bridge.", canCancel: false); }
            var remaining = HoldLimit - (DateTime.UtcNow - start);
            if (left == null && remaining < TimeSpan.FromSeconds(-1)) return "The hold wasn't seen in time. Touch is back; try again.";
            if (left == null) prompt.Say($"Hold {fingers} fingers still on this screen for 3 seconds", $"This confirms the bridge's firmware update. {Math.Max(0, (int)Math.Ceiling(remaining.TotalSeconds))} s left.", canCancel: true);
            if (DateTime.UtcNow - left > DriveLimit) return "The bridge restarted, but its RP2350 drive didn't appear. " + ByHand;
            await Task.Delay(250);
        }

        Log.Write($"bridge update: copying to {drive}");
        await Task.Run(() => Bridge.Install(drive, firmware));
        prompt.Say("Restarting the bridge…", "Don't unplug it.", canCancel: false);
        for (var copied = DateTime.UtcNow; DateTime.UtcNow - copied < ReturnLimit; await Task.Delay(250))
            if (Bridge.Version is { } now && Logic.SameVersion(now, version)) { Log.Write("bridge update: done"); return null; }
        return $"The bridge didn't come back with the new firmware (it has {Bridge.Version ?? "none"}). " + ByHand;
    }

    const string ByHand = "Unplug it and plug it in again. If it still doesn't work, install the firmware by hand (see bridge/README.md).";
}

/// <summary>A window that fills one monitor. As a tool window, PowerToys FancyZones doesn't move it to the monitor in use.</summary>
class FullScreenForm : Form
{
    protected override CreateParams CreateParams
    {
        get { const int WS_EX_TOOLWINDOW = 0x80; var p = base.CreateParams; p.ExStyle |= WS_EX_TOOLWINDOW; return p; }
    }
}

/// <summary>Fills the Xeneon Edge while the bridge waits for the hold. Touch is paused then, so Cancel is for the mouse.</summary>
sealed class HoldPrompt : FullScreenForm
{
    readonly Rectangle screen;
    bool moved;

    readonly Label title = new() { AutoSize = true, Anchor = AnchorStyles.None, ForeColor = Color.White, Font = new("Segoe UI", 26, FontStyle.Bold) };
    readonly Label detail = new() { AutoSize = true, Anchor = AnchorStyles.None, ForeColor = Color.LightGray, Font = new("Segoe UI", 15), Margin = new(3, 12, 3, 12) };
    readonly Button cancel = new() { Text = "Cancel", AutoSize = true, Anchor = AnchorStyles.None, BackColor = SystemColors.Control };
    public bool Cancelled { get; private set; }

    public HoldPrompt(Rectangle screen)
    {
        this.screen = screen;
        (FormBorderStyle, StartPosition, Bounds, TopMost, ShowInTaskbar, BackColor) = (FormBorderStyle.None, FormStartPosition.Manual, screen, true, false, Color.Black);
        var stack = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 5 };
        stack.ColumnStyles.Add(new(SizeType.Percent, 100));
        foreach (var style in new RowStyle[] { new(SizeType.Percent, 50), new(), new(), new(), new(SizeType.Percent, 50) }) stack.RowStyles.Add(style);
        stack.Controls.Add(title, 0, 1);
        stack.Controls.Add(detail, 0, 2);
        stack.Controls.Add(cancel, 0, 3);
        Controls.Add(stack);
        cancel.Click += (_, _) => Cancelled = true;
    }

    /// <summary>Called every 250 ms while the update runs, so it also puts the prompt back if something moved it.</summary>
    public void Say(string text, string more, bool canCancel)
    {
        (title.Text, detail.Text, cancel.Visible) = (text, more, canCancel);
        if (Native.WindowBounds(Handle) is var now && now == screen) return;
        Native.Place(Handle, screen);
        if (!moved) Log.Write($"bridge update: the prompt was at {now}, moved back to {screen}");
        moved = true;
    }
}
