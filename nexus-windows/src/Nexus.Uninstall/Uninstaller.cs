using System.ComponentModel;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Microsoft.Win32;

namespace Nexus.Uninstall;

/// Runs UninstallPlan on this PC: the registry, PowerShell, and the one administrator prompt.
public static class Uninstaller
{
    public static string DataDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");

    /// This PC as it is now. `displaySetup` is NexusDisplaySetup.exe of this copy, when it carries one.
    public static UninstallProbe Probe(bool displayDriverInstalled, string? displaySetup)
    {
        var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "Nexus.App.exe");
        var registry = new WindowsUserRegistry();
        return new UninstallProbe(
            DataDirectory,
            exe,
            UninstallPlan.Uninstaller(exe, File.Exists),
            UninstallPlan.ExtractFolder(exe, AppContext.BaseDirectory),
            displayDriverInstalled,
            displaySetup is not null && File.Exists(displaySetup) ? displaySetup : null,
            PackageInstalled(UninstallPlan.MenuPackage),
            registry.KeyExists,
            MachineKeyExists,
            path => File.Exists(path) || Directory.Exists(path),
            PackageInstalled(UninstallPlan.PhoneHeadsetPackage),
            LocalHeadsetCertificates());
    }

    public static IReadOnlyList<UninstallItem> Present(UninstallProbe probe, bool forgetIdentity)
    {
        var registry = new WindowsUserRegistry();
        return UninstallPlan.Present(probe, forgetIdentity, name => registry.GetValue(UninstallPlan.RunKey, name));
    }

    public enum AdministratorResult
    {
        Done,
        Refused,
        Failed,
    }

    /// Runs the script elevated after one Windows prompt. Blocks; call it off the UI thread.
    public static AdministratorResult RunAsAdministrator(string script)
    {
        var file = Path.Combine(Path.GetTempPath(), $"nexus-uninstall-admin-{Guid.NewGuid():N}.ps1");
        try
        {
            File.WriteAllText(file, script);
            using var process = Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"{file}\"") // not UI
            {
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            });
            if (process is null)
            {
                return AdministratorResult.Failed;
            }

            process.WaitForExit();
            return process.ExitCode == 0 ? AdministratorResult.Done : AdministratorResult.Failed;
        }
        catch (Win32Exception)
        {
            // ERROR_CANCELLED: the person said no at the prompt.
            return AdministratorResult.Refused;
        }
        catch (Exception)
        {
            return AdministratorResult.Failed;
        }
        finally
        {
            try { File.Delete(file); } catch (Exception) { }
        }
    }

    /// This user's part that can go while Nexus runs: the registry and the Explorer menu package.
    public static IReadOnlyList<UninstallItem> RemoveUserParts(IReadOnlyList<UninstallItem> items)
    {
        var failed = UninstallPlan.RemoveUserRegistry(items, new WindowsUserRegistry()).ToList();
        if (items.Any(item => item.Kind == UninstallKind.ExplorerMenu) && !RunPowerShell(UninstallPlan.MenuPackageScript))
        {
            failed.Add(items.First(item => item.Kind == UninstallKind.ExplorerMenu));
        }

        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
        return failed;
    }

    /// Starts the script that waits for this process to quit, then removes the data and the app.
    public static bool StartAfterExit(string script)
    {
        try
        {
            var file = Path.Combine(Path.GetTempPath(), $"nexus-uninstall-{Guid.NewGuid():N}.ps1");
            File.WriteAllText(file, script);
            Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"{file}\"") // not UI
            {
                CreateNoWindow = true,
                UseShellExecute = false,
            })?.Dispose();
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// The installer's uninstall (Nexus.App.exe --uninstall-cleanup): the same list, with one administrator prompt
    /// only when a driver is there. The data folder and the device key stay, so a reinstall keeps its pairings;
    /// Settings › Uninstall Nexus removes them.
    public static void CleanupForInstaller(bool displayDriverInstalled, string? displaySetup)
    {
        var probe = Probe(displayDriverInstalled, displaySetup);
        var items = Present(probe, forgetIdentity: false)
            .Where(item => item.Kind is not (UninstallKind.Data or UninstallKind.Identity or UninstallKind.App))
            .ToArray();
        if (UninstallPlan.AdministratorScript(items, probe) is { } script)
        {
            RunAsAdministrator(script);
        }

        RemoveUserParts(items);
        if (probe.PhoneHeadsetPackageInstalled)
        {
            RunPowerShell(UninstallPlan.PhoneHeadsetPackageScript);
        }
    }

    static bool RunPowerShell(string command)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command -") // not UI
            {
                CreateNoWindow = true,
                UseShellExecute = false,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            });
            if (process is null)
            {
                return false;
            }

            process.StandardInput.WriteLine(command);
            process.StandardInput.Close();
            process.StandardOutput.ReadToEnd();
            process.StandardError.ReadToEnd();
            process.WaitForExit();
            return process.ExitCode == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }

    static bool PackageInstalled(string packageName)
    {
        // The package registration leaves this key for each registered package family.
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages");
            return key?.GetSubKeyNames().Any(name => name.StartsWith(packageName + "_", StringComparison.OrdinalIgnoreCase)) == true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    static IReadOnlyList<string> LocalHeadsetCertificates()
    {
        var folder = Path.Combine(DataDirectory, "phone-headset", "packages");
        if (!Directory.Exists(folder))
            return [];

        try
        {
            using var store = new X509Store(StoreName.TrustedPeople, StoreLocation.LocalMachine);
            store.Open(OpenFlags.ReadOnly);
            var matches = new List<string>();
            foreach (var path in Directory.EnumerateFiles(folder, UninstallPlan.PhoneHeadsetPackage + ".cer", SearchOption.AllDirectories))
            {
                using var cert = X509CertificateLoader.LoadCertificateFromFile(path);
                if (cert.Subject == "CN=Nexus Phone Headset (this PC)"
                    && store.Certificates.Find(X509FindType.FindByThumbprint, cert.Thumbprint, validOnly: false).Count != 0)
                {
                    matches.Add(cert.Thumbprint);
                }
            }
            return matches;
        }
        catch (Exception error) when (error is CryptographicException or UnauthorizedAccessException or IOException)
        {
            Trace.WriteLine(error);
            return [];
        }
    }

    static bool MachineKeyExists(string key)
    {
        try
        {
            using var opened = Registry.LocalMachine.OpenSubKey(key);
            return opened is not null;
        }
        catch (Exception)
        {
            return false;
        }
    }

    [System.Runtime.InteropServices.DllImport("shell32.dll")]
    static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}

sealed class WindowsUserRegistry : IUserRegistry
{
    public bool KeyExists(string key)
    {
        try
        {
            using var opened = Registry.CurrentUser.OpenSubKey(key);
            return opened is not null;
        }
        catch (Exception)
        {
            return false;
        }
    }

    public string? GetValue(string key, string name)
    {
        using var opened = Registry.CurrentUser.OpenSubKey(key);
        return opened?.GetValue(name) as string;
    }

    public void DeleteValue(string key, string name)
    {
        using var opened = Registry.CurrentUser.OpenSubKey(key, writable: true);
        opened?.DeleteValue(name, throwOnMissingValue: false);
    }

    public void DeleteTree(string key) => Registry.CurrentUser.DeleteSubKeyTree(key, throwOnMissingSubKey: false);
}
