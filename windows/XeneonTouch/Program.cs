using System.Diagnostics;

namespace XeneonTouch;

static class Program
{
    /// <summary>Set by setup: the installed copy to start once this one has stopped.</summary>
    public static string? RestartAs;

    [STAThread]
    static int Main(string[] args)
    {
        if (args is [Admin.Apply or Admin.Setup or Admin.Remove]) return Admin.Execute(args[0]);

        using (var once = new Mutex(true, @"Local\XeneonTouch", out bool first))
        {
            if (!first)
            {
                MessageBox.Show("Xeneon Touch is already running. To update it, choose Exit in its tray menu first.", "Xeneon Touch");
                return 0;
            }
            Log.Write($"Xeneon Touch {Log.Version} started");
            ApplicationConfiguration.Initialize();
            using (var app = new TrayApp()) Application.Run(app);
            Log.Write("stopped");
        }
        if (RestartAs != null) Process.Start(new ProcessStartInfo(RestartAs) { UseShellExecute = true });
        return 0;
    }
}
