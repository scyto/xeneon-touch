namespace XeneonTouch;

/// <summary>The Xeneon Edge's picture settings, in the order it reports them.</summary>
enum Setting { Brightness, Backlight, Contrast, Red, Green, Blue }

/// <summary>
/// The Xeneon Edge's control requests, over its own USB cable or through the bridge (see Shared/XeneonProtocol.h). Only these:
/// other command numbers aren't known, and iCUE's reset can bring the wrong EDID back.
/// </summary>
static class ControlProtocol
{
    public const int ReportLength = 64;
    public const ushort UsagePage = 0xFF1B, Usage = 0x91;
    const byte ReportId = 1, SettingsCommand = 0x0E, WriteCommand = 0x0F, PositionCommand = 0x11;
    const int Data = 6;

    public static readonly Setting[] All = Enum.GetValues<Setting>();

    /// <summary>Darker than this and the picture is hard to see, so the slider to fix it is too.</summary>
    public static int Min(Setting s) => s == Setting.Backlight ? 10 : 0;
    public static int Max(Setting s) => s >= Setting.Red ? 255 : 100;

    /// <summary>What iCUE's Restore to Default leaves.</summary>
    public static int Default(Setting s) => s switch
    {
        Setting.Brightness => 50, Setting.Backlight => 95, Setting.Contrast => 50,
        Setting.Red => 151, Setting.Green => 127, _ => 139,
    };

    static (byte Group, byte Id) Code(Setting s) => s switch
    {
        Setting.Backlight => (2, 0), Setting.Contrast => (2, 1), Setting.Brightness => (2, 2),
        Setting.Red => (3, 1), Setting.Green => (3, 2), _ => (3, 3),
    };

    static byte[] Request(byte command, params byte[] data)
    {
        var r = new byte[ReportLength];
        (r[0], r[1]) = (ReportId, command);
        data.CopyTo(r, Data);
        return r;
    }

    public static byte[] ReadSettings => Request(SettingsCommand);
    public static byte[] ReadPosition => Request(PositionCommand);

    public static byte[] Write(Setting s, int value)
    {
        var (group, id) = Code(s);
        return Request(WriteCommand, group, id, (byte)Math.Clamp(value, Min(s), Max(s)));
    }

    static bool Is(ReadOnlySpan<byte> r, byte command) => r.Length >= Data + All.Length && r[0] == ReportId && r[1] == command;

    /// <summary>The settings in a report, in the order of Setting, or null if it's another report.</summary>
    public static int[]? Settings(ReadOnlySpan<byte> r)
    {
        if (!Is(r, SettingsCommand)) return null;
        var values = new int[All.Length];
        for (int i = 0; i < values.Length; i++)
            if ((values[i] = r[Data + i]) > Max((Setting)i)) return null;
        return values;
    }

    /// <summary>
    /// How the Xeneon Edge stands, or null if it's another report: 0 normal, 1 left end up, 2 upside down, 3 right end up.
    /// It answers this request, and sends the same report by itself when it's turned.
    /// </summary>
    public static int? Position(ReadOnlySpan<byte> r) => Is(r, PositionCommand) && r[Data + 1] <= 3 ? r[Data + 1] : null;

    /// <summary>The answer to a write of this setting and value.</summary>
    public static bool Written(ReadOnlySpan<byte> r, Setting s, int value) =>
        Is(r, WriteCommand) && r[2] == WriteCommand && r[Data] == Code(s).Group && r[Data + 2] == value;
}

/// <summary>
/// One connection to the Xeneon Edge's control device. Requests go one at a time; the reports it sends by itself, and those
/// for another program such as iCUE, arrive in between. Use it from one thread (the app's window thread).
/// </summary>
sealed class ControlConnection : IDisposable
{
    readonly Stream stream;
    readonly SemaphoreSlim turn = new(1);
    readonly CancellationTokenSource closed = new();
    (Func<byte[], bool> Matches, TaskCompletionSource<byte[]> Answer)? waiting;

    /// <summary>The position, whenever a report gives it.</summary>
    public event Action<int>? Position;
    /// <summary>For the log: a request without an answer, and why listening ended.</summary>
    public event Action<string>? Note;
    public bool Open => !closed.IsCancellationRequested;
    public bool ThroughBridge { get; }

    public ControlConnection(Stream stream, bool throughBridge = false)
    {
        (this.stream, ThroughBridge) = (stream, throughBridge);
        _ = Listen();
    }

    async Task Listen()
    {
        var buffer = new byte[ControlProtocol.ReportLength];
        try
        {
            while (await stream.ReadAsync(buffer, closed.Token) is > 0 and var n)
            {
                var report = buffer[..n];
                if (ControlProtocol.Position(report) is { } position) Position?.Invoke(position);   // before AskPosition returns
                if (waiting is { } w && w.Matches(report)) w.Answer.TrySetResult(report);
            }
        }
        catch (Exception e) { if (Open) Note?.Invoke("listening ended: " + e.Message); }
        Dispose();   // unplugged
    }

    /// <summary>The answer, or null when none came: the Xeneon Edge isn't there or isn't ready, or it was unplugged.</summary>
    async Task<byte[]?> Ask(byte[] request, Func<byte[], bool> matches, TimeSpan limit)
    {
        var step = "waiting for its turn";
        try
        {
            await turn.WaitAsync(closed.Token);
            try
            {
                using var time = CancellationTokenSource.CreateLinkedTokenSource(closed.Token);
                time.CancelAfter(limit);
                var answer = new TaskCompletionSource<byte[]>();
                waiting = (matches, answer);
                step = "sending";
                await stream.WriteAsync(request, time.Token);
                step = "waiting for the answer";
                return await answer.Task.WaitAsync(time.Token);
            }
            finally { waiting = null; turn.Release(); }
        }
        catch (Exception e) when (e is IOException or OperationCanceledException or ObjectDisposedException or UnauthorizedAccessException)
        {
            if (Open) Note?.Invoke($"request {request[1]:X2} failed while {step}: {e.Message}");
            return null;
        }
    }

    /// <summary>All settings, or null. The answer usually takes under a second, but has taken 4.5 s.</summary>
    public async Task<int[]?> ReadSettings() =>
        await Ask(ControlProtocol.ReadSettings, r => ControlProtocol.Settings(r) != null, TimeSpan.FromSeconds(6)) is { } r ? ControlProtocol.Settings(r) : null;

    /// <summary>Asks for the position. It arrives in the Position event.</summary>
    public async Task<bool> AskPosition() =>
        await Ask(ControlProtocol.ReadPosition, r => ControlProtocol.Position(r) != null, TimeSpan.FromSeconds(2)) != null;

    public async Task<bool> Write(Setting s, int value)
    {
        value = Math.Clamp(value, ControlProtocol.Min(s), ControlProtocol.Max(s));
        return await Ask(ControlProtocol.Write(s, value), r => ControlProtocol.Written(r, s, value), TimeSpan.FromSeconds(1)) != null;
    }

    public void Dispose()
    {
        if (!Open) return;
        closed.Cancel();
        stream.Dispose();
    }
}

/// <summary>
/// Sends the newest value of each setting, one at a time, so a moving slider never builds up a queue. Calls done when there's
/// nothing left, with the last value of each setting that changed, for the log.
/// </summary>
sealed class SettingSender(Func<Setting, int, Task<bool>> write, Action<bool, string> done)
{
    static readonly TimeSpan Gap = TimeSpan.FromMilliseconds(50);   // as fast as iCUE sends them
    readonly SortedDictionary<Setting, int> pending = [];
    bool running;

    public async void Set(Setting s, int value)
    {
        pending[s] = value;
        if (running) return;
        running = true;
        bool ok = true;
        var sent = new SortedDictionary<Setting, int>();
        while (ok && pending.Count > 0)
        {
            var (next, newest) = pending.First();
            pending.Remove(next);
            sent[next] = newest;
            ok = await write(next, newest);
            await Task.Delay(Gap);
        }
        pending.Clear();
        running = false;
        done(ok, string.Join(", ", sent.Select(x => $"{x.Key} {x.Value}")));
    }
}
