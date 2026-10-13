using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Nexus.App;

static class ContextMenuRegistration
{
    const string PackageName = "Nexus.ContextMenu";

    public static void Ensure()
    {
        var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "Nexus.App.exe");
        var folder = Path.Combine(AppContext.BaseDirectory, "context-menu");
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "host.txt"), exe);
            if (RegisterPackage(folder))
            {
                RemoveClassic();
                Notify();
                return;
            }
        }
        catch (Exception exception)
        {
            WriteLog(folder, exception.ToString());
        }

        RegisterClassic(exe);
        Notify();
    }

    static bool RegisterPackage(string folder)
    {
        var manifest = Path.Combine(folder, "AppxManifest.xml");
        if (!File.Exists(manifest) || !File.Exists(Path.Combine(folder, "Nexus.Shell.comhost.dll")) || !File.Exists(Path.Combine(folder, "Nexus.Menu.exe")))
        {
            WriteLog(folder, "Context menu files are missing.");
            return false;
        }

        var script = """
            $ErrorActionPreference = 'Stop'
            $folder = $env:NEXUS_MENU
            $manifest = Join-Path $folder 'AppxManifest.xml'
            $existing = Get-AppxPackage -Name 'Nexus.ContextMenu' -ErrorAction SilentlyContinue
            if ($existing -and [string]::Equals($existing.InstallLocation.TrimEnd('\'), $folder.TrimEnd('\'), 'OrdinalIgnoreCase')) {
                exit 0
            }
            if ($existing) {
                Remove-AppxPackage -Package $existing.PackageFullName
            }
            Add-AppxPackage -Register -Path $manifest -ExternalLocation $folder -ForceUpdateFromAnyVersion
            exit 0
            """;
        var scriptPath = Path.Combine(folder, "register.ps1");
        File.WriteAllText(scriptPath, script);
        var start = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + scriptPath + "\"",
            CreateNoWindow = true,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        start.Environment["NEXUS_MENU"] = folder;
        using var process = Process.Start(start);
        if (process is null)
        {
            return false;
        }

        var output = process.StandardOutput.ReadToEnd() + process.StandardError.ReadToEnd();
        process.WaitForExit();
        if (process.ExitCode != 0)
        {
            WriteLog(folder, output);
            return false;
        }

        return true;
    }

    static void RegisterClassic(string exe)
    {
        var command = $"\"{exe}\" --send \"%1\"";
        var icon = exe + ",0";
        foreach (var path in new[] { @"Software\Classes\*\shell\Nexus", @"Software\Classes\Directory\shell\Nexus" })
        {
            using var key = Registry.CurrentUser.CreateSubKey(path);
            key.SetValue(null, "Nexus");
            key.SetValue("Icon", icon);
            using var commandKey = key.CreateSubKey("command");
            commandKey.SetValue(null, command);
        }
    }

    static void RemoveClassic()
    {
        foreach (var path in new[] { @"Software\Classes\*\shell\Nexus", @"Software\Classes\Directory\shell\Nexus" })
        {
            try
            {
                Registry.CurrentUser.DeleteSubKeyTree(path, false);
            }
            catch (Exception)
            {
            }
        }
    }

    static void Notify()
    {
        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
    }

    static void WriteLog(string folder, string message)
    {
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "register.log"), message);
        }
        catch (Exception)
        {
        }
    }

    [DllImport("shell32.dll")]
    static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}
