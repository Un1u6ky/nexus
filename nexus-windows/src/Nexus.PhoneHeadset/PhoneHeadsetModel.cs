using System.Diagnostics;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Nexus.PhoneNotifications;

namespace Nexus.PhoneHeadset;

/// <summary>
/// App-side owner of the bundled NexusPhoneHeadset helper. The helper uses Windows' PhoneLineTransportDevice
/// and PhoneCall APIs under package identity; it is spawned only while the setting is on. Closing its stdin
/// makes it return an active call's audio to the phone instead of hanging up.
/// </summary>
public sealed class PhoneHeadsetModel : IDisposable
{
    readonly object gate = new();
    readonly Action<Action>? dispatch;
    readonly string settingsPath;
    readonly string helperPath;
    readonly PhoneHeadsetPackage? package;
    readonly PhoneHeadsetSettings settings;
    Process? process;
    StreamWriter? input;
    Guid token;
    bool running;
    bool stopping;
    bool connectSent;
    bool preparingPackage;
    bool disposed;
    bool packageInstalled;
    bool installingPackage;
    string? packageInstallError;
    HeadsetState state = new();
    string? errorCode;

    public event Action? Changed;
    public event Action<HeadsetState>? CallChanged;

    public PhoneHeadsetModel(string? helperPath = null, string? settingsPath = null, Action<Action>? dispatch = null)
    {
        this.settingsPath = settingsPath ?? PhoneHeadsetSettings.DefaultPath;
        if (helperPath is null)
        {
            package = new PhoneHeadsetPackage(Path.Combine(AppContext.BaseDirectory, "Helpers", "PhoneHeadset"));
            packageInstalled = package.IsInstalled();
            this.helperPath = package.HelperPath;
        }
        else
        {
            this.helperPath = helperPath;
        }
        this.dispatch = dispatch;
        settings = PhoneHeadsetSettings.Load(this.settingsPath);
    }

    public string HelperPath => helperPath;
    public bool HasHelper => File.Exists(helperPath);
    public bool CanInstallPackage => package?.CanInstall == true;
    public bool PackageInstalled { get { lock (gate) return packageInstalled; } }
    public bool InstallingPackage { get { lock (gate) return installingPackage; } }
    public string? PackageInstallError { get { lock (gate) return packageInstallError; } }
    public bool Enabled => settings.Enabled;
    public string? PhoneId => settings.PhoneId;
    public string? PhoneName => settings.PhoneName;
    public bool Running { get { lock (gate) return running; } }
    public string? ErrorCode { get { lock (gate) return errorCode; } }
    public string? Error => ErrorCode is null ? null : HeadsetErrors.Text(ErrorCode);
    public bool ShowCallWindow
    {
        get => PhoneNotificationSettings.Load().ShowCallWindow;
        set
        {
            var loaded = PhoneNotificationSettings.Load();
            if (loaded.ShowCallWindow == value)
            {
                return;
            }

            loaded.ShowCallWindow = value;
            loaded.Save();
            Notify();
        }
    }

    public HeadsetState State
    {
        get { lock (gate) return state.Copy(); }
    }

    /// <summary>Called when Nexus starts, including a launch in the tray. Launches only when enabled.</summary>
    public void Start() => Start(updateHelper: true);

    void Start(bool updateHelper)
    {
        if (!settings.Enabled)
        {
            return;
        }

        lock (gate)
        {
            if (disposed || !settings.Enabled || preparingPackage || installingPackage || running || process is not null)
            {
                return;
            }

            if (package is not null && !packageInstalled)
            {
                errorCode = package.CanInstall ? HeadsetErrors.Package : HeadsetErrors.Missing;
                state = new HeadsetState();
                NotifyLocked();
                return;
            }

            if (updateHelper && package is { CanInstall: true })
            {
                preparingPackage = true;
                _ = Task.Run(() =>
                {
                    var ready = false;
                    try
                    {
                        package.UpdateHelper();
                        ready = true;
                    }
                    catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                    {
                        Trace.WriteLine(error);
                    }
                    finally
                    {
                        lock (gate)
                        {
                            preparingPackage = false;
                            if (ready)
                                Start(updateHelper: false);
                            else
                            {
                                errorCode = HeadsetErrors.Generic;
                                NotifyLocked();
                            }
                        }
                    }
                });
                return;
            }

            if (!File.Exists(helperPath))
            {
                errorCode = HeadsetErrors.Missing;
                state = new HeadsetState();
                NotifyLocked();
                return;
            }

            try
            {
                var info = new ProcessStartInfo
                {
                    FileName = helperPath,
                    WorkingDirectory = Path.GetDirectoryName(helperPath)!,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardInput = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardInputEncoding = Encoding.UTF8,
                };
                var started = new Process { StartInfo = info, EnableRaisingEvents = true };
                var currentToken = Guid.NewGuid();
                token = currentToken;
                started.OutputDataReceived += (_, line) =>
                {
                    if (!string.IsNullOrWhiteSpace(line.Data))
                    {
                        ReceiveLine(currentToken, line.Data);
                    }
                };
                started.ErrorDataReceived += (_, line) => Trace.WriteLine(line.Data);
                started.Exited += (_, _) => Exited(currentToken, started);
                if (!started.Start())
                {
                    errorCode = HeadsetErrors.Generic;
                    NotifyLocked();
                    return;
                }

                process = started;
                input = started.StandardInput;
                input.AutoFlush = true;
                running = true;
                stopping = false;
                connectSent = false;
                errorCode = null;
                state = new HeadsetState();
                started.BeginOutputReadLine();
                started.BeginErrorReadLine();
                WriteLocked(HeadsetWireFormat.Command("refresh"));
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or Win32Exception)
            {
                process = null;
                input = null;
                running = false;
                errorCode = HeadsetErrors.Generic;
            }

            NotifyLocked();
        }
    }

    public async Task InstallPackageAsync()
    {
        lock (gate)
        {
            if (package is not { CanInstall: true } || disposed || installingPackage || packageInstalled)
                return;

            installingPackage = true;
            packageInstallError = null;
        }

        Notify();
        try
        {
            await Task.Run(package.InstallAsync);
        }
        catch (Win32Exception error) when (error.NativeErrorCode == 1223)
        {
            lock (gate)
                packageInstallError = "Phone headset installation was cancelled.";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or COMException
            or CryptographicException or InvalidOperationException or Win32Exception or EntryPointNotFoundException)
        {
            Trace.WriteLine(error);
            lock (gate)
                packageInstallError = "Windows could not install the phone headset package.";
        }
        finally
        {
            lock (gate)
            {
                packageInstalled = package.IsInstalled();
                installingPackage = false;
                if (packageInstalled)
                    errorCode = null;
            }

            Notify();
        }

        if (PackageInstalled)
            Start();
    }

    public void SetEnabled(bool enabled)
    {
        var changed = false;
        lock (gate)
        {
            if (settings.Enabled == enabled)
            {
                return;
            }

            changed = true;
            settings.Enabled = enabled;
            settings.Save(settingsPath);
        }

        if (!changed)
        {
            return;
        }

        if (enabled)
        {
            Start();
        }
        else
        {
            Stop();
        }
    }

    public void SelectPhone(string? id, string? name = null)
    {
        lock (gate)
        {
            if (settings.PhoneId == id)
            {
                return;
            }

            settings.PhoneId = id;
            settings.PhoneName = name;
            settings.Save(settingsPath);
            connectSent = false;
            if (running && !string.IsNullOrEmpty(id))
            {
                connectSent = true;
                WriteLocked(HeadsetWireFormat.Command("connect", id));
            }
            else if (running)
            {
                WriteLocked(HeadsetWireFormat.Command("refresh"));
            }
        }

        Notify();
    }

    public void Refresh()
    {
        var wasRunning = false;
        lock (gate)
        {
            if (running)
            {
                wasRunning = true;
                if (state.Link == "failed" && settings.PhoneId is { Length: > 0 } wanted)
                {
                    connectSent = true;
                    WriteLocked(HeadsetWireFormat.Command("connect", wanted));
                }
                else
                {
                    WriteLocked(HeadsetWireFormat.Command("refresh"));
                }
            }
        }

        if (wasRunning)
        {
            Notify();
        }
        else if (settings.Enabled)
        {
            Start();
        }
    }

    public void Answer() => Send(HeadsetWireFormat.Command("answer"));
    public void Decline() => Send(HeadsetWireFormat.Command("decline"));
    public void End() => Send(HeadsetWireFormat.Command("end"));
    public void Hold() => Send(HeadsetWireFormat.Command("hold"));
    public void RouteToMac() => Send(HeadsetWireFormat.Command("routeToMac"));
    public void Mute(bool muted) => Send(HeadsetWireFormat.Command("mute", muted: muted));
    public void Tone(string digit) => Send(HeadsetWireFormat.Command("tone", digit: digit));

    public void Send(string line)
    {
        lock (gate)
        {
            if (!running || input is null)
            {
                return;
            }

            WriteLocked(line);
        }

        Notify();
    }

    void WriteLocked(string line)
    {
        try
        {
            input?.WriteLine(line);
        }
        catch (Exception error) when (error is IOException or ObjectDisposedException or InvalidOperationException)
        {
            errorCode = HeadsetErrors.Stopped;
        }
    }

    void ReceiveLine(Guid source, string line)
    {
        var wire = HeadsetWireFormat.Parse(line);
        if (wire is null)
        {
            return;
        }

        lock (gate)
        {
            if (source != token)
            {
                return;
            }

            if (wire.Type == "error")
            {
                errorCode = string.IsNullOrEmpty(wire.ErrorCode) ? HeadsetErrors.Generic : wire.ErrorCode;
                if (errorCode == HeadsetErrors.Package && package is not null)
                    packageInstalled = false;
                state = new HeadsetState
                {
                    Phones = [.. wire.Phones],
                    Link = wire.Link,
                    Call = wire.Call,
                    Caller = wire.Caller,
                    Audio = wire.Audio,
                    Muted = wire.Muted,
                    CanHold = wire.CanHold,
                    AudioFailed = wire.AudioFailed,
                };
                NotifyLocked();
                return;
            }

            errorCode = null;
            var previous = state;
            var next = new HeadsetState
            {
                Phones = [.. wire.Phones],
                Link = wire.Link,
                Call = wire.Call,
                Caller = wire.Caller,
                Audio = wire.Audio,
                Muted = wire.Muted,
                CanHold = wire.CanHold,
                AudioFailed = wire.AudioFailed,
            };
            state = next;

            if (!connectSent && next.Link == "idle" && settings.PhoneId is { Length: > 0 } wanted
                && next.Phones.Any(phone => phone.Id == wanted))
            {
                connectSent = true;
                WriteLocked(HeadsetWireFormat.Command("connect", wanted));
            }

            if (previous.Call != next.Call)
            {
                var call = next.Copy();
                Post(() => CallChanged?.Invoke(call));
            }

            NotifyLocked();
        }
    }

    void Exited(Guid source, Process finished)
    {
        lock (gate)
        {
            if (source != token)
            {
                return;
            }

            if (process == finished)
            {
                process = null;
                input = null;
            }

            running = false;
            if (settings.Enabled && !stopping && errorCode is null)
            {
                errorCode = HeadsetErrors.Stopped;
            }

            if (!stopping)
            {
                state = new HeadsetState
                {
                    Phones = [.. state.Phones],
                    Link = "failed",
                    Call = "idle",
                };
            }

            NotifyLocked();
        }
    }

    void Stop()
    {
        Process? current;
        StreamWriter? writer;
        lock (gate)
        {
            stopping = true;
            token = Guid.NewGuid();
            current = process;
            writer = input;
            process = null;
            input = null;
            running = false;
            connectSent = false;
            state = new HeadsetState { Phones = [.. state.Phones] };
            try
            {
                writer?.WriteLine(HeadsetWireFormat.Command("shutdown"));
                writer?.Close();
            }
            catch (Exception error) when (error is IOException or ObjectDisposedException)
            {
            }
        }

        if (current is not null)
        {
            try
            {
                if (!current.WaitForExit(2000))
                {
                    current.Kill(true);
                    current.WaitForExit(1000);
                }
            }
            catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception)
            {
            }

            current.Dispose();
        }

        lock (gate)
        {
            stopping = false;
        }

        Notify();
    }

    void NotifyLocked() => Notify();

    void Notify()
    {
        if (dispatch is not null)
        {
            dispatch(() => Changed?.Invoke());
            return;
        }

        var context = SynchronizationContext.Current;
        if (context is not null)
        {
            context.Post(_ => Changed?.Invoke(), null);
        }
        else
        {
            Changed?.Invoke();
        }
    }

    void Post(Action action)
    {
        if (dispatch is not null)
        {
            dispatch(action);
            return;
        }

        var context = SynchronizationContext.Current;
        if (context is not null)
        {
            context.Post(_ => action(), null);
        }
        else
        {
            action();
        }
    }

    public void Dispose()
    {
        var runningNow = false;
        lock (gate)
        {
            disposed = true;
            runningNow = process is not null;
        }

        if (runningNow)
        {
            Stop();
        }
    }
}
