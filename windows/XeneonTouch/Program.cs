using System.Diagnostics;

namespace XeneonTouch;

static class Program
{
    /// <summary>Set by setup: the installed copy to start once this one has stopped.</summary>
    public static string? RestartAs;

    /// <summary>Started by the installed copy, where the user already chose to update.</summary>
    public const string AskedUpdate = "--update";

    [STAThread]
    static int Main(string[] args)
    {
        if (args is [Admin.Apply or Admin.Setup or Admin.Remove]) return Admin.Execute(args[0]);

        if (args is [Admin.SignIn] && !TrayApp.StartAtSignIn) return 0;

        ApplicationConfiguration.Initialize();
        if (!Admin.RunningInstalled && Admin.IsSetUp()) { Update(ask: args is not [AskedUpdate]); return 0; }

        using (var once = new Mutex(true, @"Local\XeneonTouch", out bool first))
        {
            if (!first)
            {
                if (args is [Admin.SignIn]) return 0;
                MessageBox.Show("Xeneon Touch is already running. Look for its icon in the taskbar's tray.", "Xeneon Touch");
                return 0;
            }
            Log.Write($"Xeneon Touch {Log.Version} started");
            using (var app = new TrayApp()) Application.Run(app);
            Log.Write("stopped");
        }
        if (RestartAs != null) Process.Start(new ProcessStartInfo(RestartAs) { UseShellExecute = true });
        return 0;
    }

    /// <summary>
    /// Replaces the installed copy with this one and starts it. This copy never shows a tray icon: Windows remembers an
    /// icon's place by the program's path, so only the installed copy's icon stays where the user put it.
    /// </summary>
    static void Update(bool ask)
    {
        const string title = "Xeneon Touch";
        var installed = FileVersionInfo.GetVersionInfo(Admin.InstalledExe).ProductVersion;
        if (ask && MessageBox.Show($"Update Xeneon Touch from {installed} to {Log.Version}? Windows will ask for an administrator.", title,
                MessageBoxButtons.OKCancel) != DialogResult.OK) return;

        using (var once = new Mutex(false, @"Local\XeneonTouch"))
        {
            if (EventWaitHandle.TryOpenExisting(TrayApp.ExitEvent, out var exit)) using (exit) exit.Set();
            bool stopped;
            try { stopped = once.WaitOne(TimeSpan.FromSeconds(10)); }
            catch (AbandonedMutexException) { stopped = true; }
            if (!stopped)
            {
                MessageBox.Show("The running copy didn't close. Choose Exit in its tray menu, then try again.", title);
                return;
            }
            var problem = Admin.RunElevated(Admin.Setup);
            if (problem != null) MessageBox.Show($"{problem} Version {installed} is still installed.", title);
            once.ReleaseMutex();
        }
        Process.Start(new ProcessStartInfo(Admin.InstalledExe) { UseShellExecute = true });
    }
}
