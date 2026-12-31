using System.ComponentModel;
using System.Diagnostics;
using Microsoft.Win32;

namespace XeneonTouch;

/// <summary>
/// Points the Xeneon Edge's touch at its own screen. Windows keeps the choice under HKLM\SOFTWARE\Microsoft\Wisp\Pen\Digimon
/// (the same value "Tablet PC Settings > Setup" writes), so saving it needs an administrator. Windows reads it when the
/// touch device or the display connects, so the touch device is restarted in software to apply it.
/// </summary>
static class TouchMap
{
    public const string Argument = "--map-touch";
    const string DigimonKey = @"SOFTWARE\Microsoft\Wisp\Pen\Digimon";

    enum Result { Done = 0, NoDisplay = 2, NoTouch = 3, RestartFailed = 4, Error = 5, NotApplied = 6 }

    /// <summary>Runs this exe as administrator to save the mapping. Returns null when it worked, else what went wrong.</summary>
    public static string? RunElevated()
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, Argument) { UseShellExecute = true, Verb = "runas" })!;
            p.WaitForExit();
            var result = (Result)p.ExitCode;
            Log.Write($"map touch: {result}");
            return result switch
            {
                Result.Done => null,
                Result.NoDisplay => "The Xeneon Edge's screen isn't connected.",
                Result.NoTouch => "The Xeneon Edge's touch isn't connected.",
                Result.RestartFailed => "The mapping is saved. Replug the touch cable to apply it.",
                Result.NotApplied => "The mapping is saved, but Windows still sends touch elsewhere. Replug the touch cable.",
                _ => "Saving the mapping failed.",
            };
        }
        catch (Win32Exception e) when (e.NativeErrorCode == 1223)   // ERROR_CANCELLED: the admin prompt was declined
        {
            Log.Write("map touch: admin prompt declined");
            return "Windows needs your OK in the admin prompt to save the mapping.";
        }
    }

    /// <summary>The elevated part. Takes no input: it finds the devices itself, so it can't be pointed at anything else.</summary>
    public static int SaveAndApply()
    {
        try
        {
            var s = Native.TakeSnapshot();
            if (s.Real is not { } display) return (int)Result.NoDisplay;
            if (s.Touch.Count == 0) return (int)Result.NoTouch;

            using (var key = Registry.LocalMachine.CreateSubKey(DigimonKey))
                foreach (var t in s.Touch) key.SetValue("20-" + t.Path, display.Path, RegistryValueKind.String);

            foreach (var t in s.Touch)
                if (!Restart(Logic.InstanceId(t.Path))) return (int)Result.RestartFailed;

            for (int i = 0; i < 10; i++)
            {
                Thread.Sleep(500);
                if (Native.TakeSnapshot().Target == TouchTarget.XeneonEdge) return (int)Result.Done;
            }
            return (int)Result.NotApplied;
        }
        catch (Exception) { return (int)Result.Error; }
    }

    static bool Restart(string instanceId)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "pnputil.exe")) { CreateNoWindow = true, UseShellExecute = false };
        start.ArgumentList.Add("/restart-device");
        start.ArgumentList.Add(instanceId);
        using var p = Process.Start(start)!;
        p.WaitForExit();
        return p.ExitCode == 0;
    }
}
