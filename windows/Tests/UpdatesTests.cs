using XeneonTouch;
using Xunit;

public class UpdatesTests
{
    static string Release(string tag, string asset, bool draft = false, string published = "2027-01-01T00:00:00Z") =>
        $$"""{"tag_name":"{{tag}}","draft":{{(draft ? "true" : "false")}},"published_at":"{{published}}","assets":[{"name":"xeneon_bridge.uf2","digest":null},{"name":"{{asset}}","digest":"sha256:ab12"}]}""";

    static async Task<string?> Find(string label, bool dev, string list, string? status = null) =>
        (await Updates.Find(label, new(0, 2, 10), dev, path => Task.FromResult(
            path.StartsWith("/compare/") ? status == null ? null : $$"""{"status":"{{status}}"}""" : $"[{list}]")))?.Label;

    [Theory]
    [InlineData("v0.3.0", "XeneonTouch-Windows-0.3.0.zip", false, "v0.3.0")]
    [InlineData("v0.2.10", "XeneonTouch-Windows-0.2.10.zip", false, null)]   // this one
    [InlineData("v0.2.9", "XeneonTouch-Windows-0.2.9.zip", false, null)]
    [InlineData("v0.3.0", "XeneonTouch-0.3.0.zip", false, null)]             // Mac only
    [InlineData("v0.3.0", "XeneonTouch-Windows-0.3.0.zip", true, null)]
    [InlineData("windows-dev-1a2b3c4", "XeneonTouch-Windows-dev-1a2b3c4.zip", false, null)]
    public async Task OffersNewerReleasesWithThisApp(string tag, string asset, bool draft, string? offered) =>
        Assert.Equal(offered, await Find("dev-1a2b3c4", dev: false, Release(tag, asset, draft)));

    [Fact]
    public async Task ComparesReleasesByNumber() => Assert.Equal("v0.11.0", await Find("v0.2.10", dev: false,
        string.Join(",", new[] { "v0.9.0", "v0.11.0", "v0.10.0" }.Select(t => Release(t, $"XeneonTouch-Windows-{t[1..]}.zip")))));

    [Theory]
    [InlineData("dev-1a2b3c4", "ahead", "dev-2222222")]
    [InlineData("dev-1a2b3c4", "diverged", "dev-2222222")]
    [InlineData("dev-1a2b3c4", "behind", null)]        // a pull request's build, on top of dev
    [InlineData("dev-1a2b3c4", null, "dev-2222222")]   // not on GitHub
    [InlineData("dev-2222222", "ahead", null)]
    public async Task OffersNewerDevBuilds(string label, string? status, string? offered) =>
        Assert.Equal(offered, await Find(label, dev: true, Release("windows-dev-2222222", "XeneonTouch-Windows-dev-2222222.zip"), status));

    [Fact]
    public void TakesTheNewestDevBuildOfThisApp() => Assert.Equal(new AvailableUpdate("dev-2222222", "windows-dev-2222222", "XeneonTouch-Windows-dev-2222222.zip", "ab12"),
        Updates.Newest("[" + string.Join(",",
            Release("windows-dev-1111111", "XeneonTouch-Windows-dev-1111111.zip"),
            Release("windows-dev-2222222", "XeneonTouch-Windows-dev-2222222.zip", published: "2027-01-02T00:00:00Z"),
            Release("mac-dev-3333333", "XeneonTouch-dev-3333333.zip", published: "2027-01-03T00:00:00Z"),
            Release("windows-dev-../../x", "XeneonTouch-Windows-dev-../../x.zip", published: "2027-01-04T00:00:00Z"),
            Release("v0.3.0", "XeneonTouch-Windows-0.3.0.zip", published: "2027-01-05T00:00:00Z")) + "]", devBuilds: true));
}
