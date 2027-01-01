using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace XeneonTouch;

/// <summary>
/// Whether GitHub has a newer version of this app: a release, or the newest build of the dev branch. Dev builds are private
/// drafts, so those are found through the public list of build artifacts. Nothing is downloaded or installed.
/// </summary>
static partial class Updates
{
    public const string Page = "https://github.com/scyto/xeneon-touch/releases";
    const string Api = "https://api.github.com/repos/scyto/xeneon-touch", Package = "XeneonTouch-Windows-";

    /// <summary>1.2.3 for v1.2.3, null for anything else.</summary>
    public static Version? Release(string label) => ReleaseLabel().IsMatch(label) && Version.TryParse(label[1..], out var v) ? v : null;

    [GeneratedRegex(@"^v\d+\.\d+\.\d+\z", RegexOptions.CultureInvariant)] private static partial Regex ReleaseLabel();
    [GeneratedRegex(@"^[0-9a-f]{40}\z")] private static partial Regex Commit();

    /// <summary>The newest release that has this app. Pre-releases count: until the Mac app is notarised, all of them are.</summary>
    public static string? NewestRelease(string json)
    {
        using var list = JsonDocument.Parse(json);
        return list.RootElement.EnumerateArray()
            .Where(r => !r.GetProperty("draft").GetBoolean() && r.GetProperty("assets").EnumerateArray()
                .Any(a => a.GetProperty("name").GetString() is { } name && name.StartsWith(Package, StringComparison.Ordinal) && name.EndsWith(".zip", StringComparison.Ordinal)))
            .Select(r => r.GetProperty("tag_name").GetString()!).Where(tag => Release(tag) != null).MaxBy(Release);
    }

    /// <summary>
    /// The commit of the dev branch's newest Windows build. The list has the newest first. It holds other branches' builds too,
    /// and those of a pull request from dev, which carry the name of a commit that isn't on dev.
    /// </summary>
    public static string? NewestDevCommit(string json)
    {
        using var list = JsonDocument.Parse(json);
        foreach (var a in list.RootElement.GetProperty("artifacts").EnumerateArray())
            if (a.GetProperty("workflow_run") is { ValueKind: JsonValueKind.Object } run && run.GetProperty("head_branch").GetString() == "dev" &&
                run.GetProperty("head_repository_id").GetInt64() == run.GetProperty("repository_id").GetInt64() &&
                run.GetProperty("head_sha").GetString() is { } sha && Commit().IsMatch(sha) && a.GetProperty("name").GetString() == $"{Package}dev-{sha[..7]}")
                return sha;
        return null;
    }

    /// <summary>
    /// The label of a newer version, or null. <paramref name="version"/> is the last release this app was built on.
    /// <paramref name="get"/> returns null for what GitHub doesn't know.
    /// </summary>
    public static async Task<string?> Find(string label, Version version, bool devBuilds, Func<string, Task<string?>> get)
    {
        if (!devBuilds)
            return await get("/releases?per_page=30") is { } releases && NewestRelease(releases) is { } release && Release(release) > version ? release : null;

        if (await get("/actions/artifacts?per_page=100") is not { } builds || NewestDevCommit(builds) is not { } commit) return null;
        var newest = $"dev-{commit[..7]}";
        if (newest == label) return null;
        // Page 2 leaves out the changed files. A build of a commit GitHub doesn't know can't be compared: offer the newest.
        if (await get($"/compare/{label.Replace("dev-", "").Replace("-dirty", "")}...{commit}?per_page=1&page=2") is { } json)
        {
            using var comparison = JsonDocument.Parse(json);
            if (comparison.RootElement.GetProperty("status").GetString() is "behind" or "identical") return null;
        }
        return newest;
    }

    static readonly Lazy<HttpClient> client = new(() =>
    {
        var c = new HttpClient { Timeout = TimeSpan.FromSeconds(30), MaxResponseContentBufferSize = 8 << 20 };
        c.DefaultRequestHeaders.Add("User-Agent", "XeneonTouch");
        c.DefaultRequestHeaders.Add("Accept", "application/vnd.github+json");
        return c;
    });

    public static async Task<string?> Get(string path)
    {
        using var response = await client.Value.GetAsync(Api + path);
        if (response.StatusCode == HttpStatusCode.NotFound) return null;
        response.EnsureSuccessStatusCode();
        return await response.Content.ReadAsStringAsync();
    }
}
