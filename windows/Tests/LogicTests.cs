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
        Assert.Equal(Ids.ControllerUsb, Usb("CONTROLLER"));
        Assert.Equal(Ids.Display, Pnp("DISPLAY"));
        Assert.Equal(Ids.Placeholder, Pnp("PLACEHOLDER"));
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
        Assert.Equal(TouchTarget.XeneonEdge, Snap(Real, Lg, Real).Target);
        Assert.Equal(TouchTarget.OtherMonitor, Snap(Lg, Lg, Real).Target);
        Assert.Equal(TouchTarget.OtherMonitor, Snap("", Lg, Real).Target);
        Assert.Equal(TouchTarget.NoTouch, Snap(null, Lg, Real).Target);
    }

    [Fact]
    public void Placeholder_on_the_known_output_is_the_xeneon_edge()
    {
        Assert.Equal(Placeholder, Logic.FindPlaceholder(Snap(Lg, Lg, OtherPlaceholder, Placeholder), Known)?.Path);
        Assert.Equal(Picture.Placeholder, Logic.PictureOf(Snap(Lg, Lg, Placeholder), Known));
    }

    [Fact]
    public void A_single_placeholder_on_a_new_output_counts_but_several_do_not()
    {
        Assert.Equal(Placeholder, Logic.FindPlaceholder(Snap(Lg, Lg, Placeholder), [])?.Path);
        Assert.Null(Logic.FindPlaceholder(Snap(Lg, OtherPlaceholder, Placeholder), []));
    }

    [Fact]
    public void Someone_elses_placeholder_is_left_alone()
    {
        Assert.Null(Logic.FindPlaceholder(Snap(null, Lg, Placeholder), Known));       // no Xeneon Edge touch: not connected here
        Assert.Null(Logic.FindPlaceholder(Snap(Real, Real, OtherPlaceholder), Known)); // the Xeneon Edge is already fine
    }
}
