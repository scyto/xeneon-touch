using XeneonTouch;
using Xunit;

public class UpdatesTests
{
    const string Merged = "1111111111111111111111111111111111111111", Newest = "2222222222222222222222222222222222222222";

    static string Release(string tag, string asset, bool draft = false) =>
        $$"""{"tag_name":"{{tag}}","draft":{{(draft ? "true" : "false")}},"assets":[{"name":"{{asset}}"}]}""";

    static string Build(string name, string sha, string branch = "dev", int from = 1) =>
        $$$"""{"name":"{{{name}}}","workflow_run":{"repository_id":1,"head_repository_id":{{{from}}},"head_branch":"{{{branch}}}","head_sha":"{{{sha}}}"}}""";

    static Task<string?> Find(string label, bool dev, string list, string? status = null) =>
        Updates.Find(label, new(0, 2, 10), dev, path => Task.FromResult(
            path.StartsWith("/compare/") ? status == null ? null : $$"""{"status":"{{status}}"}""" : dev ? $$"""{"artifacts":[{{list}}]}""" : $"[{list}]"));

    [Theory]
    [InlineData("v0.3.0", "XeneonTouch-Windows-v0.3.0.zip", false, "v0.3.0")]
    [InlineData("v0.2.10", "XeneonTouch-Windows-v0.2.10.zip", false, null)]   // this one
    [InlineData("v0.2.9", "XeneonTouch-Windows-v0.2.9.zip", false, null)]
    [InlineData("v0.3.0", "XeneonTouch-0.3.0.zip", false, null)]              // Mac only
    [InlineData("v0.3.0", "XeneonTouch-Windows-v0.3.0.zip", true, null)]
    [InlineData("dev-build", "XeneonTouch-Windows-dev-1a2b3c4.zip", false, null)]
    public async Task OffersNewerReleasesWithThisApp(string tag, string asset, bool draft, string? offered) =>
        Assert.Equal(offered, await Find("dev-1a2b3c4", dev: false, Release(tag, asset, draft)));

    [Fact]
    public async Task ComparesReleasesByNumber() => Assert.Equal("v0.11.0", await Find("v0.2.10", dev: false,
        string.Join(",", new[] { "v0.9.0", "v0.11.0", "v0.10.0" }.Select(t => Release(t, $"XeneonTouch-Windows-{t}.zip")))));

    [Theory]
    [InlineData("dev-1a2b3c4", "ahead", "dev-2222222")]
    [InlineData("dev-1a2b3c4", "diverged", "dev-2222222")]
    [InlineData("dev-1a2b3c4", "behind", null)]        // a pull request's build, on top of dev
    [InlineData("dev-1a2b3c4", null, "dev-2222222")]   // not on GitHub
    [InlineData("dev-2222222", "ahead", null)]
    public async Task OffersNewerDevBuilds(string label, string? status, string? offered) =>
        Assert.Equal(offered, await Find(label, dev: true, Build("XeneonTouch-Windows-dev-2222222", Newest), status));

    [Fact]
    public void DevBuildsComeFromDev() => Assert.Equal(Newest, Updates.NewestDevCommit($$"""
        {"artifacts":[{{string.Join(",",
            """{"name":"XeneonTouch-Windows-dev-1111111","workflow_run":null}""",
            Build("app", Merged), Build("XeneonTouch-Windows-dev-1a2b3c4", Merged),          // the second: a pull request from dev
            Build("XeneonTouch-Windows-dev-1111111", Merged, branch: "other"), Build("XeneonTouch-Windows-dev-1111111", Merged, from: 2),
            Build("XeneonTouch-Windows-dev-2222222", Newest), Build("XeneonTouch-Windows-dev-1111111", Merged))}}]}
        """));
}
