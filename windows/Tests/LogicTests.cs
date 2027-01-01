using System.Text.RegularExpressions;
using XeneonTouch;
using Xunit;

public class LogicTests
{
    const string Guid = "#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}";
    const string Lg = @"\\?\DISPLAY#GSM7861#5&38031555&0&UID4352" + Guid;
    const string Real = @"\\?\DISPLAY#CRXED00#4&22710f2d&0&UID8259" + Guid;
    const string Placeholder = @"\\?\DISPLAY#SYN3000#4&22710f2d&0&UID8259" + Guid;
    const string OtherPlaceholder = @"\\?\DISPLAY#SYN3000#5&11111111&0&UID4353" + Guid;
    const string Touch = @"\\?\HID#VID_1209&PID_5854&MI_00&Col01#8&37a156f3&0&0000#{4d1e55b2-f16f-11cf-88cb-001111000030}";
    static readonly string[] Known = ["4&22710F2D&0&UID8259"];

    static Snapshot Snap(string? touchOn, params string[] monitors) =>
        new([.. monitors.Select((m, i) => new MonitorInfo(i + 1, m))], touchOn == null ? [] : [new(Touch, touchOn)]);

    [Fact]
    public void Ids_match_the_shared_header()
    {
        var h = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "XeneonProtocol.h"));
        int Get(string name) => Convert.ToInt32(Regex.Match(h, $@"#define\s+{name}\s+0x([0-9A-Fa-f]+)").Groups[1].Value, 16);
        string Usb(string device) => $"VID_{Get($"XT_{device}_VID"):X4}&PID_{Get($"XT_{device}_PID"):X4}";
        string Pnp(string display)   // EDID vendor: three 5-bit letters
        {
            int v = Get($"XT_{display}_VENDOR");
            return string.Concat(new[] { v >> 10, v >> 5, v }.Select(x => (char)('A' - 1 + (x & 31)))) + Get($"XT_{display}_PRODUCT").ToString("X4");
        }
        Assert.Equal(Ids.BridgeUsb, Usb("BRIDGE"));
        Assert.Equal(Ids.BridgeRevision, Get("XT_BRIDGE_REVISION"));
        Assert.Equal(Ids.BridgeFirstBuild, Get("XT_BRIDGE_FIRST_BUILD"));
        Assert.Equal(Ids.ControllerUsb, Usb("CONTROLLER"));
        Assert.Equal(Ids.CorsairUsb, Usb("CORSAIR"));
        Assert.Equal(Ids.Display, Pnp("DISPLAY"));
        Assert.Equal(Ids.Placeholder, Pnp("PLACEHOLDER"));
    }

    [Theory]
    [InlineData("v0.2.9", 5000, "v0.2.10", 5000, true)]
    [InlineData("V0.2.10", 5000, "v0.2.10", 5000, false)]
    [InlineData("v0.2.10", 5000, "v0.2.9", 6000, false)]
    [InlineData("DEV-0A9E3B2", 5000, "dev-0a9e3b2", 5000, false)]
    [InlineData("dev-0a9e3b2", 5000, "dev-1111111", 5001, true)]
    [InlineData("dev-0a9e3b2", 5000, "dev-1111111", 5000, true)]
    [InlineData("dev-0a9e3b2", 5001, "dev-1111111", 5000, false)]
    [InlineData("v0.3.0", 5001, "dev-1111111", 5000, false)]
    [InlineData("v0.2.10", 0x0100, "dev-1111111", 5000, true)]
    [InlineData("dev-751cd59", 0x0102, "dev-1111111", 5000, true)]
    [InlineData(null, 0, "v0.2.10", 5000, false)]
    [InlineData("v0.2.10", 5000, null, 0, false)]
    public void Bridge_update_is_offered(string? installed, int installedBuild, string? bundled, int bundledBuild, bool offered) =>
        Assert.Equal(offered, Logic.BridgeUpdateAvailable(installed, installedBuild, bundled, bundledBuild));

    [Fact]
    public void Bridge_version_is_its_serial_number() =>
        Assert.Equal("dev-0a9e3b2", Logic.BridgeVersion(@"\\?\USB#VID_1209&PID_5854#DEV-0A9E3B2#{a5dcbf10-6530-11d2-901f-00c04fb951ed}"));

    [Fact]
    public void Fingers_come_from_the_touch_report()
    {
        var r = new byte[54];
        r[0] = 0x0D;
        (r[1], r[2], r[3], r[4], r[5]) = (0x31, 0xFF, 0x3F, 0x7F, 0x25);   // contact 3, down, right edge and bottom edge
        (r[6], r[53]) = (0x50, 2);                                         // contact 5, lifted
        var finger = Assert.Single(TouchReport.Fingers(r)!);
        Assert.Equal((3, new System.Drawing.PointF(1, 1)), (finger.Key, finger.Value));
        Assert.Null(TouchReport.Fingers(new byte[54]));
        Assert.Null(TouchReport.Fingers([0x0D, 1]));
        Assert.Equal(new System.Drawing.PointF(1, 0), TouchReport.Turned(new(0, 0), 1));   // left end up: the panel's top left is top right
        Assert.Equal(new System.Drawing.PointF(1, 1), TouchReport.Turned(new(0, 0), 2));
        Assert.Equal(new System.Drawing.PointF(0, 1), TouchReport.Turned(new(0, 0), 3));
    }

    [Fact]
    public void Instance_id_comes_from_the_interface_path() =>
        Assert.Equal(@"HID\VID_1209&PID_5854&MI_00&Col01\8&37a156f3&0&0000", Logic.InstanceId(Touch));

    [Theory]
    [InlineData(Touch, true)]
    [InlineData(@"\\?\HID#VID_27C0&PID_0859&MI_00&Col01#8&6045f65&0&0000#{x}", true)]
    [InlineData(@"\\?\HID#VID_046D&PID_C53A&MI_00#8&1&0&0000#{x}", false)]
    [InlineData(@"\\?\VIRTUAL_DIGITIZER", false)]
    public void Only_the_xeneon_edges_touch_counts(string path, bool expected) => Assert.Equal(expected, Logic.IsXeneonTouch(path));

    [Fact]
    public void Touch_target_follows_the_monitor()
    {
        static TouchTarget Target(Snapshot s) => s.Target(Logic.Xeneon(s, Known));
        Assert.Equal(TouchTarget.XeneonEdge, Target(Snap(Real, Lg, Real)));
        Assert.Equal(TouchTarget.OtherMonitor, Target(Snap(Lg, Lg, Real)));
        Assert.Equal(TouchTarget.OtherMonitor, Target(Snap("", Lg, Real)));
        Assert.Equal(TouchTarget.NoTouch, Target(Snap(null, Lg, Real)));
        Assert.Equal(TouchTarget.XeneonEdge, Target(Snap(Placeholder, Lg, Placeholder)));   // overridden
        Assert.Equal(TouchTarget.OtherMonitor, Target(Snap(Lg, Lg)));
    }

    [Fact]
    public void A_placeholder_that_offers_the_native_resolution_is_overridden()
    {
        var s = Snap(Lg, Lg, Placeholder);
        Assert.Equal(Picture.Overridden, Logic.PictureOf(s with { Monitors = [.. s.Monitors.Select(m => m with { OffersNative = true })] }, Known));
    }

    [Theory]
    [InlineData(false, false, true)]
    [InlineData(true, false, false)]   // the override has put the resolution right
    [InlineData(true, true, true)]     // but the user may still ask for the real EDID
    public void The_app_resets_the_input_by_itself_only_for_a_wrong_resolution(bool offersNative, bool asked, bool expected) =>
        Assert.Equal(expected, Logic.NeedsReset(new(1, Placeholder, OffersNative: offersNative), asked));

    [Fact]
    public void The_override_is_the_xeneon_edges_edid()
    {
        var hex = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "xeneon-edge-hdmi.hex"));
        var blocks = Logic.EdidBlocks(hex);
        Assert.Equal(2, blocks.Length);
        Assert.Equal(new byte[] { 0x0E, 0x58, 0x00, 0xED }, blocks[0][8..12]);
        Assert.Throws<FormatException>(() => Logic.EdidBlocks(hex.Trim()[..^2] + "00"));
    }

    [Fact]
    public void Placeholder_on_the_known_output_is_the_xeneon_edge()
    {
        Assert.Equal(Placeholder, Logic.FindPlaceholder(Snap(Lg, Lg, OtherPlaceholder, Placeholder), Known)?.Path);
        Assert.Equal(Picture.Placeholder, Logic.PictureOf(Snap(Lg, Lg, Placeholder), Known));
    }

    [Fact]
    public void A_placeholder_on_a_new_output_waits_for_the_user()
    {
        var s = Snap(Lg, Lg, OtherPlaceholder);
        Assert.Null(Logic.Xeneon(s, Known));
        Assert.Null(Logic.Xeneon(s, []));
        Assert.Equal(Picture.Unsure, Logic.PictureOf(s, Known));
        Assert.Equal(OtherPlaceholder, Logic.FindUnsure(s, Known)?.Path);
        Assert.Equal(OtherPlaceholder, Logic.FindPlaceholder(s, [.. Known, Logic.Connector(OtherPlaceholder)])?.Path);   // the user chose it

        Assert.Null(Logic.FindUnsure(Snap(Lg, OtherPlaceholder, Placeholder), []));       // several: don't guess
        Assert.Null(Logic.FindUnsure(Snap(Lg, Lg, Placeholder), Known));                  // known: no need to ask
        Assert.Equal(Picture.Absent, Logic.PictureOf(Snap(null, Lg, OtherPlaceholder), Known));   // no Xeneon Edge touch
        Assert.Equal(Picture.Real, Logic.PictureOf(Snap(Real, Real, OtherPlaceholder), Known));
    }

    [Fact]
    public void A_placeholder_without_xeneon_touch_is_another_device()
    {
        Assert.Equal([Placeholder], Logic.Strangers(Snap(null, Lg, Placeholder)).Select(m => m.Path));
        Assert.Empty(Logic.Strangers(Snap(Lg, Lg, Placeholder)));
        Assert.Empty(Logic.Strangers(Snap(null, Lg, Real)));
        var off = Snap(null, Lg) with { Unused = [new(0, Placeholder)] };
        Assert.Equal(Picture.Absent, Logic.PictureOf(off, Known));   // and is never turned on
    }

    [Fact]
    public void Someone_elses_placeholder_is_left_alone()
    {
        Assert.Null(Logic.FindPlaceholder(Snap(null, Lg, Placeholder), Known));       // no Xeneon Edge touch: not connected here
        Assert.Null(Logic.FindPlaceholder(Snap(Real, Real, OtherPlaceholder), Known)); // the Xeneon Edge is already fine
    }

    [Fact]
    public void A_xeneon_edge_outside_the_desktop_is_off()
    {
        static Snapshot With(Snapshot s, string unused) => s with { Unused = [new(0, unused)] };
        Assert.Equal(Picture.Off, Logic.PictureOf(With(Snap(Lg, Lg), Real), Known));
        Assert.Equal(Picture.Off, Logic.PictureOf(With(Snap(Lg, Lg), Placeholder), Known));
        Assert.Equal(Picture.Absent, Logic.PictureOf(With(Snap(Lg, Lg), OtherPlaceholder), Known));
        Assert.Equal(Picture.Real, Logic.PictureOf(With(Snap(Real, Lg, Real), Placeholder), Known));
    }

    [Fact]
    public void A_layout_is_the_same_under_either_edid_and_survives_saving()
    {
        static SortedDictionary<string, System.Drawing.Point>? Of(string xeneon, int x, int y)
        {
            var edge = new MonitorInfo(2, xeneon);
            return Layout.Of([(new(1, Lg), new(0, 0)), (edge, new(x, y))], edge);
        }
        var layout = Of(Real, 1276, -720)!;
        var set = Layout.SetName(layout.Keys);
        Assert.Equal(set, Layout.SetName(Of(Placeholder, 5, 5)!.Keys));
        Assert.Equal(layout, Layout.Read(set, Layout.Write(layout)));
        Assert.Null(Of(Real, 0, 0));             // duplicated displays
        Assert.Null(Layout.Read(set, "0,0"));
        Assert.Null(Layout.Read(set, "1,1|2,2"));   // no main display
        Assert.Null(Layout.Read(set, null));
    }
}
