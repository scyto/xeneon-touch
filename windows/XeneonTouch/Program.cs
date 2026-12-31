namespace XeneonTouch;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args is [TouchMap.Argument]) return TouchMap.SaveAndApply();

        using var once = new Mutex(true, @"Local\XeneonTouch", out bool first);
        if (!first) return 0;

        Log.Write($"Xeneon Touch {Log.Version} started");
        ApplicationConfiguration.Initialize();
        Application.Run(new TrayApp());
        Log.Write("stopped");
        return 0;
    }
}
