using Nexus.Uninstall;
using Xunit;

public class UninstallPlanTests
{
    sealed class FakeRegistry : IUserRegistry
    {
        public readonly HashSet<string> Keys = new(StringComparer.OrdinalIgnoreCase);
        public readonly Dictionary<string, string> Values = new(StringComparer.OrdinalIgnoreCase);

        public bool KeyExists(string key) => Keys.Contains(key);
        public string? GetValue(string key, string name) => Values.TryGetValue(key + "|" + name, out var value) ? value : null;
        public void DeleteValue(string key, string name) => Values.Remove(key + "|" + name);
        public void DeleteTree(string key) => Keys.RemoveWhere(existing => existing.Equals(key, StringComparison.OrdinalIgnoreCase) || existing.StartsWith(key + @"\", StringComparison.OrdinalIgnoreCase));
    }

    const string Data = @"C:\Users\me\AppData\Local\Nexus";
    const string Exe = @"C:\Users\me\AppData\Local\Programs\Nexus\Nexus.App.exe";

    static UninstallProbe Probe(HashSet<string> paths, FakeRegistry registry, bool driver = false, bool menuPackage = false, string? uninstaller = null) =>
        new(Data, Exe, uninstaller, null, driver, driver ? @"C:\x\NexusDisplay\NexusDisplaySetup.exe" : null, menuPackage,
            registry.KeyExists, key => key == UninstallPlan.CameraClass && paths.Contains("HKLM"), paths.Contains);

    [Fact]
    public void EveryKeyTheInstallerRemovesIsInTheList()
    {
        var iss = File.ReadAllText(Path.Combine(Root(), "installer", "Nexus.iss"));
        var listed = UninstallPlan.Everything(Data, Exe).SelectMany(item => item.RegistryKeys).ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var key in new[] { UninstallPlan.RunKey, UninstallPlan.ToastClass, UninstallPlan.ToastAppId, UninstallPlan.MenuKeys[0], UninstallPlan.MenuKeys[1] })
        {
            Assert.Contains(key, iss, StringComparison.OrdinalIgnoreCase);
            Assert.Contains(key, listed);
        }

        Assert.Contains("--uninstall-cleanup", iss);
        Assert.Contains(UninstallPlan.MenuPackage, iss);
    }

    [Fact]
    public void CameraIsListedUnderTheIdItRegisters()
    {
        var camera = File.ReadAllText(Path.Combine(Root(), "src", "Nexus.RemoteCamera", "NexusCamera.cpp"));
        var id = UninstallPlan.CameraClass[(UninstallPlan.CameraClass.LastIndexOf('\\') + 1)..];
        Assert.Contains($"kSourceId[] = L\"{id}\"", camera);
        Assert.Contains(UninstallPlan.CameraFolder.Replace(@"\", @"\\"), camera);
    }

    [Fact]
    public void OnlyWhatIsThereIsListed()
    {
        var registry = new FakeRegistry();
        Assert.Equal([UninstallKind.App], UninstallPlan.Present(Probe([], registry), true, _ => null).Select(item => item.Kind));

        registry.Keys.Add(UninstallPlan.ToastAppId);
        registry.Keys.Add(UninstallPlan.MenuKeys[0]);
        var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { Data, Path.Combine(Data, "identity.json"), "HKLM" };
        var present = UninstallPlan.Present(Probe(paths, registry, driver: true), true, name => name == UninstallPlan.RunValue ? "\"x\" --tray" : null)
            .Select(item => item.Kind).ToHashSet();
        Assert.Equal(
            new HashSet<UninstallKind> { UninstallKind.DisplayDriver, UninstallKind.Camera, UninstallKind.Autostart, UninstallKind.Notifications, UninstallKind.ExplorerMenu, UninstallKind.Identity, UninstallKind.Data, UninstallKind.App },
            present);

        var kept = UninstallPlan.Present(Probe(paths, registry), false, _ => null).Select(item => item.Kind);
        Assert.DoesNotContain(UninstallKind.Identity, kept);
    }

    [Fact]
    public void OneAdministratorScriptRemovesTheDriverAndTheCamera()
    {
        var paths = new HashSet<string> { "HKLM" };
        var probe = Probe(paths, new FakeRegistry(), driver: true);
        var items = UninstallPlan.Present(probe, true, _ => null);
        var script = UninstallPlan.AdministratorScript(items, probe)!;
        Assert.Contains(@"& 'C:\x\NexusDisplay\NexusDisplaySetup.exe' uninstall 'C:\x\NexusDisplay'", script);
        Assert.Contains(@"Registry::HKEY_LOCAL_MACHINE\" + UninstallPlan.CameraClass, script);
        Assert.Contains(UninstallPlan.CameraFolder, script);
        Assert.Contains("Stop-Service -Name FrameServer", script);
        Assert.Contains("MoveFileEx", script);
        Assert.Null(UninstallPlan.AdministratorScript(items.Where(item => !item.NeedsAdministrator).ToArray(), probe));
        Assert.Equal("'it''s'", UninstallPlan.Quote("it's"));
    }

    [Fact]
    public void ThisUsersRegistryIsCleared()
    {
        var registry = new FakeRegistry();
        registry.Keys.UnionWith([UninstallPlan.ToastClass + @"\LocalServer32", UninstallPlan.ToastAppId, UninstallPlan.MenuKeys[1] + @"\command", UninstallPlan.CameraClass + @"\InprocServer32", @"Software\Classes\Other"]);
        registry.Values[UninstallPlan.RunKey + "|" + UninstallPlan.RunValue] = "\"x\" --tray";
        registry.Values[UninstallPlan.RunKey + "|Other"] = "other";
        var failed = UninstallPlan.RemoveUserRegistry(UninstallPlan.Everything(Data, Exe), registry);
        Assert.Empty(failed);
        Assert.Equal([@"Software\Classes\Other"], registry.Keys);
        Assert.Equal(["other"], registry.Values.Values);
    }

    [Fact]
    public void HeadsetAdministratorCleanupRemovesItsLocalCertificate()
    {
        var probe = Probe([], new FakeRegistry()) with
        {
            PhoneHeadsetPackageInstalled = true,
            PhoneHeadsetCertificates = ["ABC123"],
        };
        var items = UninstallPlan.Present(probe, false, _ => null);
        var headset = Assert.Single(items, item => item.Kind == UninstallKind.PhoneHeadset);
        Assert.True(headset.NeedsAdministrator);
        var script = UninstallPlan.AdministratorScript([headset], probe);
        Assert.NotNull(script);
        Assert.Contains("certutil.exe", script);
        Assert.Contains("-delstore TrustedPeople 'ABC123'", script);
        Assert.Contains("Remove-AppxPackage", UninstallPlan.PhoneHeadsetPackageScript);
        var portable = UninstallPlan.AfterExitScript(42, [headset], probe with { Uninstaller = null }, keepIdentity: false);
        Assert.Contains("Remove-AppxPackage", portable);
    }

    [Fact]
    public void AfterExitKeepsTheKeyWhenAskedAndRemovesTheApp()
    {
        var probe = Probe([Data], new FakeRegistry(), uninstaller: @"C:\P\unins000.exe");
        var items = UninstallPlan.Present(probe, false, _ => null);
        var installed = UninstallPlan.AfterExitScript(42, items, probe, keepIdentity: true);
        Assert.Contains("Wait-Process -Id 42", installed);
        Assert.Contains("$keep = @('identity.json', 'trust.json')", installed);
        Assert.Contains(@"Start-Process -FilePath 'C:\P\unins000.exe' -ArgumentList '/SILENT'", installed);
        Assert.DoesNotContain("Remove-Item -LiteralPath '" + Exe, installed);

        var portable = UninstallPlan.AfterExitScript(42, items, probe with { Uninstaller = null, ExtractFolder = @"C:\T\.net\Nexus.App\abc" }, keepIdentity: false);
        Assert.Contains("$keep = @()", portable);
        Assert.Contains("Remove-Item -LiteralPath '" + Exe + "' -Force", portable);
        Assert.Contains(@"Remove-Item -LiteralPath 'C:\T\.net\Nexus.App\abc' -Recurse -Force", portable);
    }

    [Fact]
    public void TheUnpackedFolderIsFoundOnlyForASingleFileExe()
    {
        var sep = Path.DirectorySeparatorChar;
        var temp = Path.Combine(Path.GetTempPath(), ".net", "Nexus.App", "abc") + sep;
        Assert.Equal(temp.TrimEnd(sep), UninstallPlan.ExtractFolder(Path.Combine(Path.GetTempPath(), "Downloads", "Nexus.exe"), temp));
        var own = Path.Combine(Path.GetTempPath(), "Programs", "Nexus");
        Assert.Null(UninstallPlan.ExtractFolder(Path.Combine(own, "Nexus.App.exe"), own + sep));
        Assert.Equal(Path.Combine(own, "unins000.exe"), UninstallPlan.Uninstaller(Path.Combine(own, "Nexus.App.exe"), _ => true));
        Assert.Null(UninstallPlan.Uninstaller(Path.Combine(own, "Nexus.App.exe"), _ => false));
    }

    static string Root([System.Runtime.CompilerServices.CallerFilePath] string here = "") =>
        Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, "..", ".."));
}
