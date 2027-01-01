using System.Threading.Channels;
using XeneonTouch;
using Xunit;

public class ScreenControlsTests
{
    static byte[] Report(string hex) => [.. Convert.FromHexString(hex.Replace(" ", "")), .. new byte[64 - hex.Replace(" ", "").Length / 2]];

    // From the USB recording of iCUE and the Xeneon Edge.
    static readonly byte[] SettingsReply = Report("01 0e 00 00 00 1d 32 5f 32 97 7f 8b");

    /// <summary>A Xeneon Edge that answers like the real one.</summary>
    sealed class FakeScreen : Stream
    {
        readonly Channel<byte[]> replies = Channel.CreateUnbounded<byte[]>();
        public readonly List<byte[]> Requests = [];
        public bool Answers = true;

        public void Send(byte[] report) => replies.Writer.TryWrite(report);
        public void Unplug() => replies.Writer.TryComplete(new IOException("unplugged"));

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancel = default)
        {
            byte[] report;
            try { report = await replies.Reader.ReadAsync(cancel); }
            catch (ChannelClosedException e) { throw e.InnerException!; }
            report.CopyTo(buffer);
            return report.Length;
        }

        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancel = default)
        {
            var r = buffer.ToArray();
            Requests.Add(r);
            if (Answers) Send(r[1] switch
            {
                0x0E => SettingsReply,
                0x11 => Report("01 11 00 00 00 02 00 03"),
                _ => [1, 0x0F, 0x0F, 0, 0, 2, r[6], 1, r[8], .. new byte[55]],
            });
            return default;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] b, int o, int c) => throw new NotSupportedException();
        public override long Seek(long o, SeekOrigin s) => throw new NotSupportedException();
        public override void SetLength(long v) => throw new NotSupportedException();
        public override void Write(byte[] b, int o, int c) => throw new NotSupportedException();
    }

    [Fact]
    public void Requests_match_the_ones_iCUE_sends()
    {
        Assert.Equal(Report("01 0e"), ControlProtocol.ReadSettings);
        Assert.Equal(Report("01 11"), ControlProtocol.ReadPosition);
        Assert.Equal(Report("01 0f 00 00 00 00 02 00 3c"), ControlProtocol.Write(Setting.Backlight, 60));
        Assert.Equal(Report("01 0f 00 00 00 00 02 01 32"), ControlProtocol.Write(Setting.Contrast, 50));
        Assert.Equal(Report("01 0f 00 00 00 00 02 02 32"), ControlProtocol.Write(Setting.Brightness, 50));
        Assert.Equal(Report("01 0f 00 00 00 00 03 01 97"), ControlProtocol.Write(Setting.Red, 151));
        Assert.Equal(Report("01 0f 00 00 00 00 03 03 ff"), ControlProtocol.Write(Setting.Blue, 999));
        Assert.Equal(10, ControlProtocol.Write(Setting.Backlight, 0)[8]);   // never too dark to see
    }

    [Fact]
    public void Reports_are_read_and_others_ignored()
    {
        Assert.Equal([50, 95, 50, 151, 127, 139], ControlProtocol.Settings(SettingsReply)!);
        Assert.Equal(ControlProtocol.All.Select(ControlProtocol.Default), ControlProtocol.Settings(SettingsReply)!);
        Assert.Null(ControlProtocol.Settings(Report("01 0e 00 00 00 1d c8 5f 32 97 7f 8b")));
        Assert.Null(ControlProtocol.Settings([1, 0x0E]));
        Assert.Equal(3, ControlProtocol.Position(Report("01 11 00 00 00 02 00 03")));
        Assert.Null(ControlProtocol.Position(Report("01 11 00 00 00 02 00 04")));
        Assert.Null(ControlProtocol.Position(SettingsReply));
        Assert.True(ControlProtocol.Written(Report("01 0f 0f 00 00 02 02 01 3c"), Setting.Backlight, 60));
        Assert.False(ControlProtocol.Written(Report("01 0f 0f 00 00 02 02 01 3d"), Setting.Backlight, 60));
    }

    [Fact]
    public async Task Answers_and_unasked_positions_both_arrive()
    {
        var screen = new FakeScreen();
        using var c = new ControlConnection(screen);
        var positions = new List<int>();
        c.Position += positions.Add;
        screen.Send(Report("01 11 00 00 00 02 00 01"));
        var settings = await c.ReadSettings();
        Assert.Equal([50, 95, 50, 151, 127, 139], settings!);
        Assert.True(await c.Write(Setting.Backlight, 60));
        Assert.True(await c.AskPosition());
        Assert.Equal([1, 3], positions);
    }

    [Fact]
    public async Task No_answer_or_an_unplugged_cable_is_a_failure()
    {
        var screen = new FakeScreen { Answers = false };
        using var c = new ControlConnection(screen);
        Assert.False(await c.Write(Setting.Red, 1));
        Assert.True(c.Open);
        var asked = c.ReadSettings();
        screen.Unplug();
        Assert.Null(await asked.WaitAsync(TimeSpan.FromSeconds(3)));
        Assert.False(c.Open);
    }

    [Fact]
    public async Task A_moving_slider_sends_only_its_newest_value()
    {
        var sent = new List<(Setting, int)>();
        var first = new TaskCompletionSource<bool>();
        var finished = new TaskCompletionSource<(bool Ok, string Changes)>();
        var sender = new SettingSender((s, v) => { sent.Add((s, v)); return sent.Count == 1 ? first.Task : Task.FromResult(true); }, (ok, changes) => finished.SetResult((ok, changes)));
        sender.Set(Setting.Red, 1);
        for (int v = 2; v <= 90; v++) sender.Set(Setting.Red, v);
        sender.Set(Setting.Blue, 7);
        first.SetResult(true);
        Assert.Equal((true, "Red 90, Blue 7"), await finished.Task.WaitAsync(TimeSpan.FromSeconds(3)));
        Assert.Equal([(Setting.Red, 1), (Setting.Red, 90), (Setting.Blue, 7)], sent);
    }
}
