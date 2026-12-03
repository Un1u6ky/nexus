using System.Diagnostics;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Nexus.AppUpdate;

/// How this copy of Nexus was put on the PC. Setup leaves its uninstaller next to Nexus.App.exe.
public enum InstallKind
{
    Setup,
    Portable,
}

public sealed record UpdateFile(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("size")] long Size,
    [property: JsonPropertyName("sha256")] string Sha256,
    [property: JsonPropertyName("url")] string Url);

/// What Check for updates found, as the core read it from the signed latest.json.
public sealed record UpdateOffer(
    [property: JsonPropertyName("available")] bool Available,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("date")] string Date,
    [property: JsonPropertyName("notes")] string Notes,
    [property: JsonPropertyName("release_url")] string ReleaseUrl,
    [property: JsonPropertyName("manual")] bool Manual,
    [property: JsonPropertyName("file")] UpdateFile? File);

/// A failure in words for the window. Message is English and goes through L.T where it is shown.
public sealed class UpdateException(string message) : Exception(message);

/// Settings › About › Check for updates and Update. Nexus goes to the internet only from these two buttons:
/// nothing here runs at start or on a timer. Only github.com is asked, with a plain GET and the User-Agent "Nexus".
public sealed class AppUpdater
{
    public const string NoNetwork = "Could not reach GitHub. Check the internet connection and try again.";
    public const string NoList = "The newest Nexus release has no update list yet.";
    public const string NoWrite = "Nexus cannot write next to its own file. Move it to a folder you can write to, or install it with Setup.";
    public const string StartFailed = "The update could not be started.";
    const int ManifestLimit = 256 * 1024;

    readonly HttpClient http;
    readonly string exePath;
    readonly string currentVersion;
    byte[]? manifest;
    byte[]? signature;

    public AppUpdater(string exePath, string currentVersion, HttpClient? http = null)
    {
        this.exePath = exePath;
        this.currentVersion = currentVersion;
        this.http = http ?? CreateClient();
        Kind = Detect(exePath);
    }

    public InstallKind Kind { get; }

    public static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromMinutes(10) };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Nexus", null));
        return client;
    }

    public static InstallKind Detect(string exePath)
    {
        var folder = Path.GetDirectoryName(exePath) ?? "";
        return File.Exists(Path.Combine(folder, "unins000.exe")) ? InstallKind.Setup : InstallKind.Portable;
    }

    public static string KindName(InstallKind kind) => kind == InstallKind.Setup ? "windows-setup" : "windows-portable";

    /// Downloads latest.json and its signature and lets the core check them. The two files are kept for Update.
    public async Task<UpdateOffer> CheckAsync(CancellationToken cancel = default)
    {
        byte[] json;
        byte[] sig;
        try
        {
            json = await GetSmallAsync(NexusUpdateCore.ManifestUrl, cancel);
            sig = await GetSmallAsync(NexusUpdateCore.SignatureUrl, cancel);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException)
        {
            throw new UpdateException(NoNetwork);
        }

        var text = CoreCall(() => NexusUpdateCore.Check(json, sig, currentVersion, KindName(Kind)));
        manifest = json;
        signature = sig;
        return JsonSerializer.Deserialize<UpdateOffer>(text) ?? throw new UpdateException("The update list could not be read.");
    }

    async Task<byte[]> GetSmallAsync(string url, CancellationToken cancel)
    {
        using var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel);
        if (response.StatusCode == System.Net.HttpStatusCode.NotFound)
        {
            // GitHub answers, but the newest release carries no latest.json.
            throw new UpdateException(NoList);
        }
        response.EnsureSuccessStatusCode();
        await using var stream = await response.Content.ReadAsStreamAsync(cancel);
        using var buffer = new MemoryStream();
        var chunk = new byte[16384];
        int read;
        while ((read = await stream.ReadAsync(chunk, cancel)) > 0)
        {
            buffer.Write(chunk, 0, read);
            if (buffer.Length > ManifestLimit)
            {
                throw new UpdateException("The update list could not be read.");
            }
        }

        return buffer.ToArray();
    }

    /// Where the file goes: Setup into the temp folder, the portable exe next to itself, so the swap is a rename.
    public string DownloadPath(UpdateFile file) => Kind == InstallKind.Setup
        ? Path.Combine(Path.GetTempPath(), "Nexus-update", file.Name)
        : exePath + ".update";

    /// Downloads the offered file with progress from 0 to 1 and checks it against the signed list.
    /// A file that does not match is deleted.
    public async Task<string> DownloadAsync(UpdateOffer offer, IProgress<double>? progress, CancellationToken cancel = default)
    {
        if (offer.File is not { } file || manifest is null || signature is null)
        {
            throw new UpdateException("The update list could not be read.");
        }

        var path = DownloadPath(file);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            await using (var output = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                try
                {
                    using var response = await http.GetAsync(file.Url, HttpCompletionOption.ResponseHeadersRead, cancel);
                    response.EnsureSuccessStatusCode();
                    await using var input = await response.Content.ReadAsStreamAsync(cancel);
                    var buffer = new byte[1 << 16];
                    long done = 0;
                    int read;
                    while ((read = await input.ReadAsync(buffer, cancel)) > 0)
                    {
                        done += read;
                        if (done > file.Size)
                        {
                            break;
                        }

                        await output.WriteAsync(buffer.AsMemory(0, read), cancel);
                        progress?.Report(file.Size == 0 ? 1 : (double)done / file.Size);
                    }
                }
                catch (Exception e) when (e is HttpRequestException or IOException || (e is TaskCanceledException && !cancel.IsCancellationRequested))
                {
                    throw new UpdateException(NoNetwork);
                }
            }

            CoreCall(() => NexusUpdateCore.VerifyFile(manifest, signature, file.Name, path));
            return path;
        }
        catch (UnauthorizedAccessException)
        {
            TryDelete(path);
            throw new UpdateException(NoWrite);
        }
        catch
        {
            TryDelete(path);
            throw;
        }
    }

    /// Starts the checked update. Setup runs silently, closes this Nexus itself, and starts it again in the tray.
    /// The portable exe is renamed to .old (Windows lets a running exe be renamed), the new one takes its name,
    /// and starts once this process has gone. The caller exits after a portable install.
    public void Install(string downloaded)
    {
        try
        {
            if (Kind == InstallKind.Setup)
            {
                Process.Start(new ProcessStartInfo(downloaded, "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART") { UseShellExecute = false }); // not UI
                return;
            }

            Swap(exePath, downloaded);
            Process.Start(new ProcessStartInfo(exePath, $"--after-update {Environment.ProcessId}") { UseShellExecute = false }); // not UI
        }
        catch (UnauthorizedAccessException)
        {
            throw new UpdateException(NoWrite);
        }
        catch (Exception e) when (e is IOException or System.ComponentModel.Win32Exception)
        {
            throw new UpdateException(StartFailed);
        }
    }

    /// The portable swap: target becomes target.old, downloaded becomes target. When the second step fails the
    /// first is undone, so a copy of Nexus is always left at target.
    public static void Swap(string target, string downloaded)
    {
        var old = target + ".old";
        if (File.Exists(old))
        {
            File.Delete(old);
        }

        File.Move(target, old);
        try
        {
            File.Move(downloaded, target);
        }
        catch
        {
            File.Move(old, target);
            throw;
        }
    }

    /// At start: the exe left by the last portable update and an unfinished download. Never touches anything else.
    public static void RemoveLeftovers(string exePath)
    {
        TryDelete(exePath + ".old");
        TryDelete(exePath + ".update");
    }

    /// Started by the old portable Nexus with --after-update: wait until it has gone, so the new one is the
    /// first instance.
    public static void WaitForPrevious(int processId)
    {
        try
        {
            using var previous = Process.GetProcessById(processId);
            previous.WaitForExit(15000);
        }
        catch (ArgumentException)
        {
        }
        catch (InvalidOperationException)
        {
        }
    }

    static T CoreCall<T>(Func<T> call)
    {
        try
        {
            return call();
        }
        catch (NexusException e)
        {
            throw new UpdateException(e.Message);
        }
        catch (DllNotFoundException)
        {
            throw new UpdateException("The update list could not be read.");
        }
    }

    static void CoreCall(Action call) => CoreCall(() =>
    {
        call();
        return 0;
    });

    static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception)
        {
        }
    }
}
