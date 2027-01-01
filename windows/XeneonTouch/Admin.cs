using System.ComponentModel;
using System.Diagnostics;
using System.Security.Principal;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>
/// The parts that need an administrator. The app runs without: it starts this exe again as administrator for Setup and
/// Remove (a prompt), and through a scheduled task for Apply (no prompt, once set up). None of them takes any input; they
/// find the Xeneon Edge themselves, so they can't be pointed at anything else. The task runs the copy in Program Files,
/// which only an administrator can change.
/// </summary>
static class Admin
{
    public const string Apply = "--apply", Setup = "--setup", Remove = "--remove";
    public const string SignIn = "--sign-in";   // not elevated: how the sign-in task starts the app

    const string TaskName = "XeneonTouch", SignInTaskName = "XeneonTouch sign-in";
    const string DisplayKey = @"SYSTEM\CurrentControlSet\Enum\DISPLAY\";
    const string DigimonKey = @"SOFTWARE\Microsoft\Wisp\Pen\Digimon";

    static readonly string InstallFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Xeneon Touch");
    public static readonly string InstalledExe = Path.Combine(InstallFolder, "XeneonTouch.exe");

    // ---- Called by the app

    public static bool RunningInstalled => string.Equals(Environment.ProcessPath, InstalledExe, StringComparison.OrdinalIgnoreCase);

    public static bool IsSetUp() => File.Exists(InstalledExe) && Run("schtasks.exe", "/query", "/tn", TaskName) == 0;

    /// <summary>Starts Apply through the scheduled task. It finishes on its own a moment later.</summary>
    public static bool StartApply() => Run("schtasks.exe", "/run", "/tn", TaskName) == 0;

    /// <summary>Runs one of the commands behind an administrator prompt. Null when it worked, else what to tell the user.</summary>
    public static string? RunElevated(string command)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, command) { UseShellExecute = true, Verb = "runas" })!;
            p.WaitForExit();
            Log.Write($"{command}: exit code {p.ExitCode}");
            return p.ExitCode == 0 ? null : "It didn't work. The log has the details.";
        }
        catch (Win32Exception e) when (e.NativeErrorCode == 1223)   // ERROR_CANCELLED
        {
            return "Windows needs your OK in the administrator prompt.";
        }
    }

    /// <summary>Video outputs the Xeneon Edge has been on, from Windows' device history.</summary>
    public static IReadOnlyCollection<string> KnownConnectors()
    {
        using var key = Registry.LocalMachine.OpenSubKey(DisplayKey + Ids.Display);
        return key?.GetSubKeyNames() ?? [];
    }

    public static bool HasOverride(string connector)
    {
        using var key = Registry.LocalMachine.OpenSubKey(OverrideKey(connector));
        return key != null;
    }

    /// <summary>The placeholder has been seen on this output, and has no override there.</summary>
    public static bool LacksOverride(string connector)
    {
        using var key = Registry.LocalMachine.OpenSubKey(Path.GetDirectoryName(OverrideKey(connector))!);
        return key != null && !HasOverride(connector);
    }

    // ---- As administrator

    public static int Execute(string command)
    {
        try
        {
            switch (command)
            {
                case Apply: RemoveFromStrangers(); DoApply(); break;
                case Setup: DoSetup(); break;
                case Remove: DoRemove(); break;
            }
            return 0;
        }
        catch (Exception e)
        {
            Log.Write($"{command} failed: {e}");
            return 1;
        }
    }

    /// <summary>Points touch at the Xeneon Edge, and adds the override to its output if it has none.</summary>
    static void DoApply()
    {
        var known = KnownConnectors();
        var s = Native.TakeSnapshot();
        if (Logic.Xeneon(s, known) is not { } xeneon) return;
        if (s.Touch.Count > 0 && LacksOverride(Logic.Connector(xeneon.Path))) AddOverride(Logic.Connector(xeneon.Path));
        // Not while the placeholder still needs a recovery: the screen is about to change, and that watches the touch device.
        if (Logic.PictureOf(s, known) != Picture.Placeholder && s.Target(xeneon) == TouchTarget.OtherMonitor) MapTouch(s, xeneon);
    }

    /// <summary>
    /// Removes the override from outputs where a placeholder is up with no Xeneon Edge touch connected: it is another device.
    /// The app waits a minute before it asks for this. The touch device can drop out for a moment, so make sure here too.
    /// </summary>
    static void RemoveFromStrangers()
    {
        List<string> found = [];
        for (int i = 0; i < 20; i++)
        {
            var now = Logic.Strangers(Native.TakeSnapshot()).Select(m => Logic.Connector(m.Path)).Where(HasOverride);
            found = i == 0 ? [.. now] : [.. now.Intersect(found, StringComparer.OrdinalIgnoreCase)];
            if (found.Count == 0) return;
            Thread.Sleep(500);
        }
        RemoveOverrides(found);
    }

    static void DoSetup()
    {
        if (!RunningInstalled)
        {
            Directory.CreateDirectory(InstallFolder);
            CopyInstalled();
        }
        foreach (var connector in KnownConnectors()) AddOverride(connector);
        CreateApplyTask();
        CreateSignInTask();
        DoApply();
    }

    /// <summary>
    /// Windows can't replace a program while it runs. The app has closed by now, but the scheduled task may be running the
    /// installed copy: it takes up to 10 s. Nor can it replace a read-only file, and a copy keeps that mark: a program started
    /// from inside a zip can have it.
    /// </summary>
    static void CopyInstalled()
    {
        for (int tries = 1; ; tries++)
            try
            {
                if (File.Exists(InstalledExe)) File.SetAttributes(InstalledExe, FileAttributes.Normal);
                File.Copy(Environment.ProcessPath!, InstalledExe, overwrite: true);
                File.SetAttributes(InstalledExe, FileAttributes.Normal);
                return;
            }
            catch (IOException e) when (tries < 30)
            {
                if (tries == 1) Log.Write("waiting to replace the installed copy: " + e.Message);
                Thread.Sleep(500);
            }
    }

    static void DoRemove()
    {
        Run("schtasks.exe", "/delete", "/tn", TaskName, "/f");
        Run("schtasks.exe", "/delete", "/tn", SignInTaskName, "/f");
        RemoveOverrides();

        // Touch mapped to the placeholder goes back to the real screen, which is how Windows' own tool would leave it.
        using (var key = Registry.LocalMachine.OpenSubKey(DigimonKey, writable: true))
            foreach (var name in key?.GetValueNames() ?? [])
                if (key!.GetValue(name) is string path && Logic.IsXeneonTouch(name[(name.IndexOf('-') + 1)..]) && Logic.PnpId(path) == Ids.Placeholder)
                    key.SetValue(name, path.Replace(Ids.Placeholder, Ids.Display, StringComparison.OrdinalIgnoreCase));

        if (Directory.Exists(InstallFolder)) DeleteInstallFolder();
    }

    /// <summary>
    /// Deletes the installed copy once it has stopped (it may be what's running now): a hidden command prompt tries
    /// for a minute. Not at the next restart, which would also delete a copy installed again before then.
    /// </summary>
    static void DeleteInstallFolder()
    {
        var attempts = $"for /l %i in (1,1,60) do @((if not exist \"{InstallFolder}\" exit) & rmdir /s /q \"{InstallFolder}\" 2>nul & ping -n 2 127.0.0.1 >nul)";
        Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"), $"/d /c {attempts}")
        {
            CreateNoWindow = true, UseShellExecute = false, WorkingDirectory = Environment.SystemDirectory,
        })?.Dispose();
    }

    /// <summary>
    /// Removes the override from these outputs, or from every output, where it is ours. Not only from KnownConnectors: older
    /// versions could add one elsewhere.
    /// </summary>
    static void RemoveOverrides(IReadOnlyCollection<string>? only = null)
    {
        var ours = OverrideBlocks();
        using var outputs = Registry.LocalMachine.OpenSubKey(DisplayKey + Ids.Placeholder);
        foreach (var connector in outputs?.GetSubKeyNames() ?? [])
        {
            if (only != null && !only.Contains(connector, StringComparer.OrdinalIgnoreCase)) continue;
            using (var key = Registry.LocalMachine.OpenSubKey(OverrideKey(connector)))
                if (key?.GetValue("0") is not byte[] first || !first.AsSpan().SequenceEqual(ours[0])) continue;
            Registry.LocalMachine.DeleteSubKeyTree(OverrideKey(connector));
            Log.Write($"override removed for {connector}");
        }
    }

    static byte[][] OverrideBlocks()
    {
        using var hex = new StreamReader(typeof(Admin).Assembly.GetManifestResourceStream("edid.hex")!);
        return Logic.EdidBlocks(hex.ReadToEnd());
    }

    static string OverrideKey(string connector) => $@"{DisplayKey}{Ids.Placeholder}\{connector}\Device Parameters\EDID_OVERRIDE";

    /// <summary>
    /// Has Windows use the Xeneon Edge's real EDID when the placeholder shows up on this output. Windows reads it when the
    /// display connects. Only possible once the placeholder has been seen there, as Windows makes its key then.
    /// </summary>
    static void AddOverride(string connector)
    {
        using var parameters = Registry.LocalMachine.OpenSubKey(Path.GetDirectoryName(OverrideKey(connector))!, writable: true);
        if (parameters == null) return;
        var blocks = OverrideBlocks();
        using var key = parameters.CreateSubKey("EDID_OVERRIDE");
        for (int i = 0; i < blocks.Length; i++) key.SetValue(i.ToString(), blocks[i], RegistryValueKind.Binary);
        Log.Write($"override added for {connector}");
    }

    /// <summary>
    /// Windows keeps the touch-to-monitor choice in this key (the value "Tablet PC Settings > Setup" writes). It reads it
    /// when the touch device or the display connects, so the touch device is restarted in software to apply it.
    /// </summary>
    static void MapTouch(Snapshot s, MonitorInfo xeneon)
    {
        using (var key = Registry.LocalMachine.CreateSubKey(DigimonKey))
            foreach (var t in s.Touch) key.SetValue("20-" + t.Path, xeneon.Path, RegistryValueKind.String);
        foreach (var t in s.Touch)
        {
            int result = Run("pnputil.exe", "/restart-device", Logic.InstanceId(t.Path));
            Log.Write($"touch mapped to {Logic.PnpId(xeneon.Path)}, touch device restart: {result}");
        }
    }

    /// <summary>Apply, started by the app without a prompt.</summary>
    static void CreateApplyTask() => CreateTask(TaskName, "Points the Xeneon Edge's touch at its screen. Started by Xeneon Touch.", Apply, "",
        $"<UserId>{WindowsIdentity.GetCurrent().User!.Value}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>HighestAvailable</RunLevel>",
        "IgnoreNew", "PT1M");

    /// <summary>
    /// Starts the app for whoever signs in, without administrator rights. Windows starts apps from the Run key late and one by
    /// one; a task doesn't wait for that. The app leaves again at once if the user hasn't turned on "Start at sign-in", so
    /// changing that needs no administrator.
    /// </summary>
    static void CreateSignInTask() => CreateTask(SignInTaskName, "Starts Xeneon Touch at sign-in, if it's turned on in its menu.", SignIn,
        "<LogonTrigger><Enabled>true</Enabled></LogonTrigger>",
        "<GroupId>S-1-5-32-545</GroupId><RunLevel>LeastPrivilege</RunLevel>",   // Users
        "Parallel", "PT0S");

    static void CreateTask(string name, string description, string argument, string trigger, string principal, string instances, string timeLimit)
    {
        var xml = $"""
            <?xml version="1.0" encoding="UTF-16"?>
            <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
              <RegistrationInfo><Description>{System.Security.SecurityElement.Escape(description)}</Description></RegistrationInfo>
              <Triggers>{trigger}</Triggers>
              <Principals><Principal id="Author">{principal}</Principal></Principals>
              <Settings>
                <MultipleInstancesPolicy>{instances}</MultipleInstancesPolicy>
                <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
                <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
                <AllowStartOnDemand>true</AllowStartOnDemand>
                <ExecutionTimeLimit>{timeLimit}</ExecutionTimeLimit>
                <Priority>4</Priority>
              </Settings>
              <Actions Context="Author"><Exec><Command>"{System.Security.SecurityElement.Escape(InstalledExe)}"</Command><Arguments>{argument}</Arguments></Exec></Actions>
            </Task>
            """;
        // In Program Files, not the temp folder, so nothing else can change it before schtasks reads it.
        var file = Path.Combine(InstallFolder, "task.xml");
        File.WriteAllText(file, xml, System.Text.Encoding.Unicode);
        try
        {
            if (Run("schtasks.exe", "/create", "/tn", name, "/xml", file, "/f") != 0) throw new InvalidOperationException($"couldn't create the scheduled task {name}");
        }
        finally { File.Delete(file); }
    }

    static int Run(string tool, params string[] arguments)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, tool), arguments)
        {
            CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true,
        };
        using var p = Process.Start(start)!;
        p.OutputDataReceived += (_, _) => { };
        p.BeginOutputReadLine();
        var error = p.StandardError.ReadToEnd().Trim();
        p.WaitForExit();
        if (p.ExitCode != 0 && arguments[0] != "/query") Log.Write($"{tool} {arguments[0]}: {p.ExitCode} {error}");
        return p.ExitCode;
    }
}
