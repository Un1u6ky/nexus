using Nexus.AppUpdate;
using Xunit;

public sealed class AppUpdaterTests : IDisposable
{
    readonly string folder = Path.Combine(Path.GetTempPath(), "nexus-update-" + Guid.NewGuid().ToString("N"));

    public AppUpdaterTests() => Directory.CreateDirectory(folder);

    public void Dispose() => Directory.Delete(folder, true);

    [Fact]
    public void Setup_is_told_apart_by_its_uninstaller()
    {
        var exe = Path.Combine(folder, "Nexus.App.exe");
        File.WriteAllText(exe, "app");
        Assert.Equal(InstallKind.Portable, AppUpdater.Detect(exe));
        Assert.Equal("windows-portable", AppUpdater.KindName(InstallKind.Portable));
        File.WriteAllText(Path.Combine(folder, "unins000.exe"), "uninstaller");
        Assert.Equal(InstallKind.Setup, AppUpdater.Detect(exe));
        Assert.Equal("windows-setup", AppUpdater.KindName(InstallKind.Setup));
    }

    [Fact]
    public void Portable_swap_puts_the_new_file_in_place_and_keeps_the_old_one_until_the_next_start()
    {
        var exe = Path.Combine(folder, "Nexus-1.0-Portable.exe");
        File.WriteAllText(exe, "old");
        File.WriteAllText(exe + ".update", "new");
        File.WriteAllText(exe + ".old", "older");

        AppUpdater.Swap(exe, exe + ".update");

        Assert.Equal("new", File.ReadAllText(exe));
        Assert.Equal("old", File.ReadAllText(exe + ".old"));
        Assert.False(File.Exists(exe + ".update"));

        AppUpdater.RemoveLeftovers(exe);
        Assert.False(File.Exists(exe + ".old"));
        Assert.Equal("new", File.ReadAllText(exe));
    }

    [Fact]
    public void A_failed_swap_leaves_the_old_exe_where_it_was()
    {
        var exe = Path.Combine(folder, "Nexus.App.exe");
        File.WriteAllText(exe, "old");
        Assert.ThrowsAny<IOException>(() => AppUpdater.Swap(exe, Path.Combine(folder, "missing.update")));
        Assert.Equal("old", File.ReadAllText(exe));
    }

    [Fact]
    public void Portable_download_goes_next_to_the_exe_and_setup_into_temp()
    {
        var exe = Path.Combine(folder, "Nexus.App.exe");
        File.WriteAllText(exe, "app");
        var file = new UpdateFile("Nexus-1.1-Setup.exe", 3, new string('0', 64), "https://github.com/x");
        Assert.Equal(exe + ".update", new AppUpdater(exe, "1.0", new HttpClient()).DownloadPath(file));
        File.WriteAllText(Path.Combine(folder, "unins000.exe"), "uninstaller");
        Assert.StartsWith(Path.GetTempPath(), new AppUpdater(exe, "1.0", new HttpClient()).DownloadPath(file));
    }

    [Fact]
    public void Nothing_is_requested_until_check_is_called()
    {
        var handler = new CountingHandler();
        _ = new AppUpdater(Path.Combine(folder, "Nexus.App.exe"), "1.0", new HttpClient(handler));
        AppUpdater.RemoveLeftovers(Path.Combine(folder, "Nexus.App.exe"));
        Assert.Equal(0, handler.Requests);
    }

    sealed class CountingHandler : HttpMessageHandler
    {
        public int Requests;

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref Requests);
            return Task.FromResult(new HttpResponseMessage(System.Net.HttpStatusCode.NotFound));
        }
    }
}
