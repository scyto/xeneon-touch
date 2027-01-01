using System.Reflection;

namespace XeneonTouch;

static class Log
{
    public static readonly string Version =
        typeof(Log).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "unknown";

    /// <summary>The last release this was built on.</summary>
    public static readonly Version Release =
        System.Version.TryParse(typeof(Log).Assembly.GetCustomAttribute<AssemblyFileVersionAttribute>()?.Version, out var v) ? v : new(0, 0, 0);

    public static readonly string File = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "XeneonTouch", "log.txt");

    static readonly Lock gate = new();

    /// <summary>Adds a line. Past 1 MB the log starts again, keeping the previous one as log.old.txt.</summary>
    public static void Write(string line)
    {
        lock (gate)
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(File)!);
                if (new FileInfo(File) is { Exists: true, Length: > 1_000_000 })
                    System.IO.File.Move(File, Path.ChangeExtension(File, ".old.txt"), overwrite: true);
                System.IO.File.AppendAllText(File, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.f} {line}{Environment.NewLine}");
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
