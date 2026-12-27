namespace Nexus.Uninstall;

public enum UninstallKind
{
    DisplayDriver,
    Camera,
    Autostart,
    Notifications,
    ExplorerMenu,
    Identity,
    Data,
    App,
    PhoneHeadset,
}

/// One thing Nexus left on this PC. Registry keys are under HKEY_CURRENT_USER unless `NeedsAdministrator`.
public sealed record UninstallItem(UninstallKind Kind, bool NeedsAdministrator, IReadOnlyList<string> RegistryKeys, IReadOnlyList<string> Paths)
{
    /// What the confirmation lists, in English; the window translates it.
    public string Title => Kind switch
    {
        UninstallKind.DisplayDriver => "Nexus display driver, its certificate, and its packages",
        UninstallKind.Camera => "Nexus Camera registration",
        UninstallKind.Autostart => "Start with Windows",
        UninstallKind.Notifications => "Notification registration",
        UninstallKind.ExplorerMenu => "Send with Nexus in File Explorer",
        UninstallKind.PhoneHeadset => "Phone headset registration",
        UninstallKind.Identity => "The device key and the list of trusted devices",
        UninstallKind.Data => "Settings, clipboard history, and device details",
        _ => "The Nexus app",
    };
}

/// What this PC has now. The window fills it from the registry, the file system, and the display driver.
public sealed record UninstallProbe(
    string DataDirectory,
    string AppExe,
    string? Uninstaller,
    string? ExtractFolder,
    bool DisplayDriverInstalled,
    string? DisplaySetup,
    bool MenuPackageInstalled,
    Func<string, bool> UserKeyExists,
    Func<string, bool> MachineKeyExists,
    Func<string, bool> PathExists,
    bool PhoneHeadsetPackageInstalled = false,
    IReadOnlyList<string>? PhoneHeadsetCertificates = null);

/// Settings › Uninstall Nexus on Windows. The one list of what Nexus writes on this PC: the button and the
/// installer's uninstall (Nexus.App.exe --uninstall-cleanup) both remove what is in it.
public static class UninstallPlan
{
    public const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string RunValue = "Nexus";
    public const string ToastClass = @"Software\Classes\CLSID\{6E1A4B3C-2F7D-4C59-9B8E-5D0C3A7F1E24}";
    public const string ToastAppId = @"Software\Classes\AppUserModelId\Nexus.App";
    /// Nexus Camera's Media Foundation source (NexusCamera.cpp registers it under both roots).
    public const string CameraClass = @"Software\Classes\CLSID\{E4A1C7B2-6D58-4F93-9A20-3C8E5B1D7F04}";
    public const string CameraFolder = @"C:\ProgramData\Nexus";
    public const string MenuPackage = "Nexus.ContextMenu";
    public const string PhoneHeadsetPackage = "Nexus.PhoneHeadset";
    public static readonly string[] MenuKeys = [@"Software\Classes\*\shell\Nexus", @"Software\Classes\Directory\shell\Nexus"];
    public static readonly string[] IdentityFiles = ["identity.json", "trust.json"];

    public static IReadOnlyList<UninstallItem> Everything(string dataDirectory, string appExe) =>
    [
        new(UninstallKind.DisplayDriver, true, [], []),
        new(UninstallKind.Camera, true, [CameraClass], [CameraFolder]),
        new(UninstallKind.Autostart, false, [RunKey], []),
        new(UninstallKind.Notifications, false, [ToastClass, ToastAppId], []),
        new(UninstallKind.ExplorerMenu, false, MenuKeys, []),
        new(UninstallKind.PhoneHeadset, false, [], []),
        new(UninstallKind.Identity, false, [], IdentityFiles.Select(name => Path.Combine(dataDirectory, name)).ToArray()),
        new(UninstallKind.Data, false, [], [dataDirectory]),
        new(UninstallKind.App, false, [], [appExe]),
    ];

    /// The items this PC has. Without `forgetIdentity` the key and the trust list stay and are not listed.
    public static IReadOnlyList<UninstallItem> Present(UninstallProbe probe, bool forgetIdentity, Func<string, string?> runValue) =>
        Everything(probe.DataDirectory, probe.AppExe).Where(item => item.Kind switch
        {
            UninstallKind.DisplayDriver => probe.DisplayDriverInstalled && probe.DisplaySetup is not null,
            UninstallKind.Camera => probe.MachineKeyExists(CameraClass) || probe.UserKeyExists(CameraClass) || probe.PathExists(CameraFolder),
            UninstallKind.Autostart => runValue(RunValue) is not null,
            UninstallKind.Notifications => item.RegistryKeys.Any(probe.UserKeyExists),
            UninstallKind.ExplorerMenu => probe.MenuPackageInstalled || item.RegistryKeys.Any(probe.UserKeyExists),
            UninstallKind.PhoneHeadset => probe.PhoneHeadsetPackageInstalled || probe.PhoneHeadsetCertificates is { Count: > 0 },
            UninstallKind.Identity => forgetIdentity && item.Paths.Any(probe.PathExists),
            UninstallKind.Data => probe.PathExists(probe.DataDirectory),
            _ => true,
        }).Select(item => item.Kind == UninstallKind.PhoneHeadset && probe.PhoneHeadsetCertificates is { Count: > 0 }
            ? item with { NeedsAdministrator = true }
            : item).ToArray();

    /// Single quotes for PowerShell.
    public static string Quote(string text) => "'" + text.Replace("'", "''") + "'";

    /// The script run once as administrator, or null when nothing needs one. The virtual monitor must be unplugged first.
    public static string? AdministratorScript(IReadOnlyList<UninstallItem> items, UninstallProbe probe)
    {
        var lines = new List<string>();
        if (items.Any(item => item.Kind == UninstallKind.DisplayDriver) && probe.DisplaySetup is { } setup)
        {
            // Removes the device, every Nexus Display driver package (with force), and the certificate.
            lines.Add($"& {Quote(setup)} uninstall {Quote(Path.GetDirectoryName(setup)!)}");
        }

        if (items.Any(item => item.Kind == UninstallKind.Camera))
        {
            lines.Add($"Remove-Item -LiteralPath {Quote(@"Registry::HKEY_LOCAL_MACHINE\" + CameraClass)} -Recurse -Force -ErrorAction SilentlyContinue");
            // The Camera Frame Server keeps NexusCamera.dll loaded; a file it still holds goes at the next restart.
            lines.Add("Stop-Service -Name FrameServer, FrameServerMonitor -Force -ErrorAction SilentlyContinue");
            lines.Add($"Remove-Item -LiteralPath {Quote(CameraFolder)} -Recurse -Force -ErrorAction SilentlyContinue");
            lines.Add($"if (Test-Path -LiteralPath {Quote(CameraFolder)}) {{");
            lines.Add("  Add-Type -Namespace Nexus -Name Native -MemberDefinition '[DllImport(\"kernel32.dll\", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool MoveFileEx(string from, string to, int flags);'");
            lines.Add($"  Get-ChildItem -LiteralPath {Quote(CameraFolder)} -Recurse -Force -File | ForEach-Object {{ [Nexus.Native]::MoveFileEx($_.FullName, [NullString]::Value, 4) | Out-Null }}");
            lines.Add($"  [Nexus.Native]::MoveFileEx({Quote(CameraFolder)}, [NullString]::Value, 4) | Out-Null");
            lines.Add("}");
        }

        if (items.Any(item => item.Kind == UninstallKind.PhoneHeadset) && probe.PhoneHeadsetCertificates is { } certificates)
        {
            foreach (var thumbprint in certificates)
            {
                lines.Add($"& (Join-Path $env:SystemRoot 'System32\\certutil.exe') -delstore TrustedPeople {Quote(thumbprint)}");
                lines.Add("if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }");
            }
        }

        return lines.Count == 0 ? null : string.Join("\r\n", lines) + "\r\nexit 0\r\n";
    }

    /// This user's registry part: autostart, notifications, the classic Explorer menu, and Nexus Camera's HKCU class.
    /// Returns the items that could not be removed.
    public static IReadOnlyList<UninstallItem> RemoveUserRegistry(IReadOnlyList<UninstallItem> items, IUserRegistry registry)
    {
        var failed = new List<UninstallItem>();
        foreach (var item in items)
        {
            try
            {
                switch (item.Kind)
                {
                    case UninstallKind.Autostart:
                        registry.DeleteValue(RunKey, RunValue);
                        break;
                    case UninstallKind.Notifications:
                    case UninstallKind.ExplorerMenu:
                        foreach (var key in item.RegistryKeys)
                        {
                            registry.DeleteTree(key);
                        }

                        break;
                    case UninstallKind.Camera:
                        registry.DeleteTree(CameraClass);
                        break;
                }
            }
            catch (Exception)
            {
                failed.Add(item);
            }
        }

        return failed;
    }

    /// The PowerShell that removes the Explorer menu package. No password: it was registered for this user.
    public static string MenuPackageScript =>
        $"Get-AppxPackage -Name {Quote(MenuPackage)} | Remove-AppxPackage -ErrorAction SilentlyContinue";

    public static string PhoneHeadsetPackageScript =>
        $"Get-AppxPackage -Name {Quote(PhoneHeadsetPackage)} | Remove-AppxPackage -ErrorAction SilentlyContinue";

    /// Runs once Nexus has quit: removes the data folder (keeping the key and the trust list when asked), then the
    /// app. An installed Nexus runs its own uninstaller; a portable one deletes its exe and its unpacked files.
    public static string AfterExitScript(int pid, IReadOnlyList<UninstallItem> items, UninstallProbe probe, bool keepIdentity)
    {
        var lines = new List<string>
        {
            "$ErrorActionPreference = 'SilentlyContinue'",
            $"Wait-Process -Id {pid} -Timeout 60",
            "Start-Sleep -Seconds 1",
        };
        if (probe.Uninstaller is null && items.Any(item => item.Kind == UninstallKind.PhoneHeadset))
        {
            lines.Add(PhoneHeadsetPackageScript);
        }
        if (items.Any(item => item.Kind == UninstallKind.Data))
        {
            var keep = keepIdentity ? string.Join(", ", IdentityFiles.Select(Quote)) : "";
            lines.Add($"$data = {Quote(probe.DataDirectory)}");
            lines.Add($"$keep = @({keep})");
            lines.Add("Get-ChildItem -LiteralPath $data -Force | Where-Object { $keep -notcontains $_.Name } | Remove-Item -Recurse -Force");
            lines.Add("if (-not (Get-ChildItem -LiteralPath $data -Force)) { Remove-Item -LiteralPath $data -Force }");
        }

        if (probe.Uninstaller is { } uninstaller)
        {
            lines.Add($"Start-Process -FilePath {Quote(uninstaller)} -ArgumentList '/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait");
        }
        else
        {
            lines.Add($"Remove-Item -LiteralPath {Quote(probe.AppExe)} -Force");
            if (probe.ExtractFolder is { } folder)
            {
                lines.Add($"Remove-Item -LiteralPath {Quote(folder)} -Recurse -Force");
            }
        }

        lines.Add("Remove-Item -LiteralPath $PSCommandPath -Force");
        return string.Join("\r\n", lines) + "\r\n";
    }

    /// The single-file exe unpacks itself into %TEMP%\.net\...; that folder goes with a portable Nexus. Null when
    /// Nexus runs from its own folder (an installed or a developer build).
    public static string? ExtractFolder(string appExe, string baseDirectory)
    {
        var exeFolder = Path.GetDirectoryName(Path.GetFullPath(appExe))?.TrimEnd('\\', '/') ?? "";
        var extract = Path.GetFullPath(baseDirectory).TrimEnd('\\', '/');
        var separator = Path.DirectorySeparatorChar;
        return !string.Equals(exeFolder, extract, StringComparison.OrdinalIgnoreCase)
            && extract.Contains($"{separator}.net{separator}", StringComparison.OrdinalIgnoreCase)
            ? extract
            : null;
    }

    /// Inno Setup's uninstaller next to the exe, when Nexus was installed.
    public static string? Uninstaller(string appExe, Func<string, bool> exists)
    {
        var folder = Path.GetDirectoryName(appExe);
        if (folder is null)
        {
            return null;
        }

        var path = Path.Combine(folder, "unins000.exe");
        return exists(path) ? path : null;
    }
}

/// HKEY_CURRENT_USER, so the tests can use a dictionary.
public interface IUserRegistry
{
    bool KeyExists(string key);
    string? GetValue(string key, string name);
    void DeleteValue(string key, string name);
    void DeleteTree(string key);
}
