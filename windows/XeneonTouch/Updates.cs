using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace XeneonTouch;

/// <summary>A newer version on GitHub. Its label is v0.3.0 or dev-1a2b3c4, and the checksum is the one GitHub lists.</summary>
record AvailableUpdate(string Label, string Tag, string Asset, string? Sha256)
{
    const string Releases = "https://github.com/scyto/xeneon-touch/releases";
    public string Page => $"{Releases}/tag/{Tag}";
    public string Download => $"{Releases}/download/{Tag}/{Asset}";
}

/// <summary>What went wrong with an update, in words for the user.</summary>
class UpdateException(string message) : Exception(message);

/// <summary>
/// Whether GitHub has a newer version of this app, and getting it: a release, or a dev build (a pre-release tagged
/// windows-dev-&lt;sha&gt;, see scripts/publish-dev.sh).
/// </summary>
static partial class Updates
{
    const string Api = "https://api.github.com/repos/scyto/xeneon-touch", DevTag = "windows-dev-", Exe = "XeneonTouch.exe";

    /// <summary>1.2.3 for v1.2.3, null for anything else.</summary>
    public static Version? Release(string label) => ReleaseLabel().IsMatch(label) && Version.TryParse(label[1..], out var v) ? v : null;

    [GeneratedRegex(@"^v\d+\.\d+\.\d+\z", RegexOptions.CultureInvariant)] private static partial Regex ReleaseLabel();
    [GeneratedRegex(@"^windows-dev-[0-9a-f]{7,40}\z")] private static partial Regex DevBuildTag();

    /// <summary>The newest release or dev build that has this app. Pre-releases count: until the Mac app is notarised, all of them are.</summary>
    public static AvailableUpdate? Newest(string json, bool devBuilds)
    {
        List<(AvailableUpdate Update, string Published)> found = [];
        using var list = JsonDocument.Parse(json);
        foreach (var r in list.RootElement.EnumerateArray())
        {
            var tag = r.GetProperty("tag_name").GetString()!;
            if (r.GetProperty("draft").GetBoolean() || !(devBuilds ? DevBuildTag().IsMatch(tag) : Release(tag) != null)) continue;
            var label = devBuilds ? "dev-" + tag[DevTag.Length..] : tag;
            var name = $"XeneonTouch-Windows-{(devBuilds ? label : label[1..])}.zip";
            foreach (var a in r.GetProperty("assets").EnumerateArray())
                if (a.GetProperty("name").GetString() == name)
                    found.Add((new(label, tag, name, a.TryGetProperty("digest", out var d) && d.GetString() is { } digest && digest.StartsWith("sha256:", StringComparison.Ordinal) ? digest[7..] : null),
                        r.GetProperty("published_at").GetString() ?? ""));
        }
        return (devBuilds ? found.OrderBy(f => f.Published, StringComparer.Ordinal) : found.OrderBy(f => Release(f.Update.Label))).LastOrDefault().Update;
    }

    /// <summary>
    /// A newer version, or null. <paramref name="version"/> is the last release this app was built on.
    /// <paramref name="get"/> returns null for what GitHub doesn't know.
    /// </summary>
    public static async Task<AvailableUpdate?> Find(string label, Version version, bool devBuilds, Func<string, Task<string?>> get)
    {
        if (await get("/releases?per_page=50") is not { } releases || Newest(releases, devBuilds) is not { } newest || newest.Label == label) return null;
        if (!devBuilds) return Release(newest.Label) > version ? newest : null;

        // Page 2 leaves out the changed files. A build of a commit GitHub doesn't know can't be compared: offer the newest.
        if (await get($"/compare/{label.Replace("dev-", "").Replace("-dirty", "")}...{newest.Label["dev-".Length..]}?per_page=1&page=2") is { } json)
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
        return c;
    });

    public static async Task<string?> Get(string path)
    {
        using var response = await client.Value.GetAsync(Api + path);
        if (response.StatusCode == HttpStatusCode.NotFound) return null;
        response.EnsureSuccessStatusCode();
        return await response.Content.ReadAsStringAsync();
    }

    /// <summary>Downloads the update into an empty folder and checks it against GitHub's checksum. Returns the new program.</summary>
    public static async Task<string> Fetch(AvailableUpdate update, string folder)
    {
        if (update.Sha256 == null) throw new UpdateException("GitHub lists no checksum for it.");
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
        Directory.CreateDirectory(folder);
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        using var response = await client.Value.GetAsync(update.Download, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
        response.EnsureSuccessStatusCode();
        // Kept open from the check to unpacking, so nothing can change it in between.
        using var zip = new FileStream(Path.Combine(folder, "update.zip"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
        await response.Content.CopyToAsync(zip, timeout.Token);
        zip.Position = 0;
        var hash = Convert.ToHexStringLower(await SHA256.HashDataAsync(zip, timeout.Token));
        if (hash != update.Sha256) throw new UpdateException("The download is damaged.");
        zip.Position = 0;
        using var archive = new ZipArchive(zip, ZipArchiveMode.Read);
        var exe = Path.Combine(folder, Exe);
        (archive.GetEntry(Exe) ?? throw new UpdateException("The download doesn't have the app.")).ExtractToFile(exe);
        return exe;
    }
}
