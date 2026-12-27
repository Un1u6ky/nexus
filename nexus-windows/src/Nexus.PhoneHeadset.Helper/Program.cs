using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Nexus.PhoneHeadset;
using Windows.ApplicationModel.Calls;
using Windows.Devices.Enumeration;

namespace Nexus.PhoneHeadset.Helper;

/// <summary>
/// Console helper that uses Windows' PhoneLineTransportDevice / PhoneCall APIs. Nexus starts it only while
/// "Use this computer as phone headset" is on, talks to it over newline-delimited JSON, and closes stdin to
/// stop it. The helper returns call audio to the phone before exiting; it never hangs up a call on shutdown.
/// </summary>
static class Program
{
    const int ApModelErrorNoPackage = 15700;
    static readonly CancellationTokenSource stop = new();
    static readonly ConcurrentQueue<string> commands = new();
    static readonly object output = new();
    static readonly List<Guid> lineIds = [];
    static readonly Dictionary<string, PhoneLineTransportDevice> transports = [];
    static PhoneLineTransportDevice? selected;
    static string selectedId = "";
    static PhoneLineWatcher? watcher;
    static PhoneCall? currentCall;
    static string currentCallId = "";
    static PhoneCallStatus? lastCallStatus;
    static string lastLine = "";
    static bool routeTried;
    static readonly HeadsetState state = new();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern int GetCurrentPackageFullName(ref int length, StringBuilder? name);

    static bool HasPackageIdentity()
    {
        var length = 0;
        try
        {
            var result = GetCurrentPackageFullName(ref length, null);
            return result != ApModelErrorNoPackage;
        }
        catch (DllNotFoundException)
        {
            return false;
        }
    }

    static async Task<int> Main()
    {
        try
        {
            Console.InputEncoding = new UTF8Encoding(false);
            Console.OutputEncoding = new UTF8Encoding(false);
        }
        catch (IOException)
        {
        }

        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 20348))
        {
            PublishError(HeadsetErrors.Unsupported);
            return 1;
        }

        if (!HasPackageIdentity())
        {
            PublishError(HeadsetErrors.Package);
            return 1;
        }

        try
        {
            await RefreshPhonesAsync();
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            PublishError(HeadsetErrors.Bluetooth);
        }

        _ = Task.Run(ReadCommands);
        try
        {
            while (!stop.IsCancellationRequested)
            {
                while (commands.TryDequeue(out var line))
                {
                    await HandleAsync(line);
                }

                if (selected is not null)
                {
                    await PollAsync();
                }

                await Task.Delay(500, stop.Token);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            PublishError(HeadsetErrors.Command);
        }
        finally
        {
            await ShutdownAsync();
        }

        return 0;
    }

    static void ReadCommands()
    {
        while (true)
        {
            var line = Console.In.ReadLine();
            if (line is null)
            {
                stop.Cancel();
                return;
            }

            if (!string.IsNullOrWhiteSpace(line))
            {
                commands.Enqueue(line);
            }
        }
    }

    static void Publish()
    {
        var line = HeadsetWireFormat.Serialize(HeadsetWire.From(state));
        if (line == lastLine)
        {
            return;
        }

        lastLine = line;
        lock (output)
        {
            Console.Out.WriteLine(line);
            Console.Out.Flush();
        }
    }

    static void PublishError(string code)
    {
        var line = HeadsetWireFormat.Serialize(HeadsetWire.From(state, code, HeadsetErrors.Text(code)));
        lock (output)
        {
            Console.Out.WriteLine(line);
            Console.Out.Flush();
        }
    }

    static async Task RefreshPhonesAsync()
    {
        var selector = PhoneLineTransportDevice.GetDeviceSelector(PhoneLineTransport.Bluetooth);
        var found = await DeviceInformation.FindAllAsync(selector).AsTask(stop.Token);
        var phones = new List<HeadsetPhone>();
        foreach (var info in found)
        {
            if (string.IsNullOrWhiteSpace(info.Id))
            {
                continue;
            }

            var name = string.IsNullOrWhiteSpace(info.Name) ? info.Id : info.Name;
            phones.Add(new HeadsetPhone(info.Id, name));
        }

        state.Phones = phones;
        Publish();
    }

    static async Task HandleAsync(string line)
    {
        string? type;
        string? id;
        bool? muted;
        string? digit;
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            type = root.TryGetProperty("type", out var typeValue) ? typeValue.GetString() : null;
            id = root.TryGetProperty("id", out var idValue) ? idValue.GetString() : null;
            muted = root.TryGetProperty("muted", out var mutedValue) && mutedValue.ValueKind is JsonValueKind.True or JsonValueKind.False ? mutedValue.GetBoolean() : null;
            digit = root.TryGetProperty("digit", out var digitValue) ? digitValue.GetString() : null;
        }
        catch (JsonException)
        {
            return;
        }

        try
        {
            switch (type)
            {
                case "refresh":
                    await RefreshPhonesAsync();
                    break;
                case "connect":
                    if (!string.IsNullOrWhiteSpace(id))
                    {
                        await ConnectAsync(id);
                    }

                    break;
                case "answer":
                    if (currentCall is not null && lastCallStatus == PhoneCallStatus.Incoming)
                    {
                        await currentCall.AcceptIncomingAsync();
                        await RouteToThisPcAsync();
                        await PollAsync();
                    }

                    break;
                case "decline":
                    if (currentCall is not null && lastCallStatus == PhoneCallStatus.Incoming)
                    {
                        await currentCall.RejectIncomingAsync();
                        await PollAsync();
                    }

                    break;
                case "end":
                    if (currentCall is not null && lastCallStatus is PhoneCallStatus.Incoming or PhoneCallStatus.Dialing or PhoneCallStatus.Talking or PhoneCallStatus.Held)
                    {
                        await currentCall.EndAsync();
                        await PollAsync();
                    }

                    break;
                case "mute":
                    if (currentCall is not null && muted is bool wantMuted)
                    {
                        if (wantMuted)
                        {
                            await currentCall.MuteAsync();
                        }
                        else
                        {
                            await currentCall.UnmuteAsync();
                        }

                        await PollAsync();
                    }

                    break;
                case "hold":
                    if (currentCall is not null && state.CanHold)
                    {
                        if (lastCallStatus == PhoneCallStatus.Talking)
                        {
                            await currentCall.HoldAsync();
                        }
                        else if (lastCallStatus == PhoneCallStatus.Held)
                        {
                            await currentCall.ResumeFromHoldAsync();
                        }

                        await PollAsync();
                    }

                    break;
                case "tone":
                    if (currentCall is not null && lastCallStatus is PhoneCallStatus.Talking or PhoneCallStatus.Held && TryKey(digit, out var key))
                    {
                        await currentCall.SendDtmfKeyAsync(key, DtmfToneAudioPlayback.DoNotPlay);
                    }

                    break;
                case "routeToMac":
                    await RouteToThisPcAsync();
                    break;
                case "shutdown":
                    stop.Cancel();
                    break;
            }
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            PublishError(HeadsetErrors.Command);
        }
    }

    static bool TryKey(string? digit, out DtmfKey key)
    {
        key = DtmfKey.D0;
        if (digit is not { Length: 1 })
        {
            return false;
        }

        switch (digit[0])
        {
            case '0': key = DtmfKey.D0; return true;
            case '1': key = DtmfKey.D1; return true;
            case '2': key = DtmfKey.D2; return true;
            case '3': key = DtmfKey.D3; return true;
            case '4': key = DtmfKey.D4; return true;
            case '5': key = DtmfKey.D5; return true;
            case '6': key = DtmfKey.D6; return true;
            case '7': key = DtmfKey.D7; return true;
            case '8': key = DtmfKey.D8; return true;
            case '9': key = DtmfKey.D9; return true;
            case '*': key = DtmfKey.Star; return true;
            case '#': key = DtmfKey.Pound; return true;
            default: return false;
        }
    }

    static async Task ConnectAsync(string id)
    {
        if (state.Call != "idle")
        {
            PublishError(HeadsetErrors.Command);
            return;
        }

        await DisconnectAsync();
        PhoneLineTransportDevice? transport;
        if (transports.TryGetValue(id, out transport) || (transport = PhoneLineTransportDevice.FromId(id)) is not null)
        {
            transports[id] = transport;
        }
        else
        {
            state.Link = "failed";
            state.Phones = state.Phones.ToList();
            PublishError(HeadsetErrors.Bluetooth);
            return;
        }

        state.Link = "connecting";
        state.Audio = false;
        state.AudioFailed = false;
        Publish();
        var failure = HeadsetErrors.Access;
        try
        {
            var access = await transport.RequestAccessAsync().AsTask(stop.Token);
            if (access != DeviceAccessStatus.Allowed)
            {
                Console.Error.WriteLine($"Phone transport access: {access}");
                state.Link = "failed";
                PublishError(HeadsetErrors.Access);
                return;
            }

            failure = HeadsetErrors.Registration;
            if (!transport.IsRegistered())
            {
                transport.RegisterApp();
            }

            if (!transport.IsRegistered())
            {
                Console.Error.WriteLine("Phone transport RegisterApp left the app unregistered.");
                state.Link = "failed";
                PublishError(HeadsetErrors.Registration);
                return;
            }

            failure = HeadsetErrors.Connect;
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(45));
            var connected = await transport.ConnectAsync().AsTask(timeout.Token);
            if (!connected)
            {
                state.Link = "failed";
                PublishError(HeadsetErrors.Connect);
                return;
            }
        }
        catch (OperationCanceledException)
        {
            state.Link = "failed";
            PublishError(HeadsetErrors.Connect);
            return;
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            Console.Error.WriteLine($"Phone transport {failure}: 0x{error.HResult:X8}");
            state.Link = "failed";
            PublishError(failure);
            return;
        }

        selected = transport;
        selectedId = id;
        state.Link = "connected";
        Publish();
        await WatchLinesAsync();
    }

    static async Task WatchLinesAsync()
    {
        if (watcher is not null)
        {
            watcher.Stop();
            watcher = null;
        }

        try
        {
            var store = await PhoneCallManager.RequestStoreAsync().AsTask(stop.Token);
            watcher = store.RequestLineWatcher();
            watcher.LineAdded += (_, args) =>
            {
                lock (lineIds)
                {
                    if (!lineIds.Contains(args.LineId))
                    {
                        lineIds.Add(args.LineId);
                    }
                }
            };
            watcher.LineRemoved += (_, args) =>
            {
                lock (lineIds)
                {
                    lineIds.Remove(args.LineId);
                }
            };
            watcher.LineUpdated += (_, args) =>
            {
                lock (lineIds)
                {
                    if (!lineIds.Contains(args.LineId))
                    {
                        lineIds.Add(args.LineId);
                    }
                }
            };
            lock (lineIds)
            {
                lineIds.Clear();
            }

            watcher.Start();
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            PublishError(HeadsetErrors.Command);
        }
    }

    static Task DisconnectAsync()
    {
        routeTried = false;
        currentCall = null;
        currentCallId = "";
        lastCallStatus = null;
        if (watcher is not null)
        {
            try { watcher.Stop(); } catch (Exception) { }
            watcher = null;
        }

        if (selected is not null)
        {
            try
            {
                if (selected.IsRegistered())
                {
                    selected.UnregisterApp();
                }
            }
            catch (Exception error) when (error is COMException or InvalidOperationException)
            {
            }

            selected = null;
            selectedId = "";
        }

        state.Call = "idle";
        state.Caller = "";
        state.Audio = false;
        state.Muted = false;
        state.CanHold = false;
        state.AudioFailed = false;
        if (state.Link == "connected")
        {
            state.Link = "idle";
        }

        return Task.CompletedTask;
    }

    static string TransportAddress(string? id)
    {
        var match = Regex.Match(id ?? "", "[&#_]([0-9A-Fa-f]{12})_");
        return match.Success ? match.Groups[1].Value.ToUpperInvariant() : "";
    }

    static bool SameTransport(string? lineId, string transportId)
    {
        if (string.IsNullOrEmpty(lineId))
        {
            return false;
        }

        if (string.Equals(lineId, transportId, StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        var lineAddress = TransportAddress(lineId);
        return lineAddress.Length > 0 && lineAddress == TransportAddress(transportId);
    }

    static async Task PollAsync()
    {
        if (selected is null)
        {
            return;
        }

        Guid[] ids;
        lock (lineIds)
        {
            ids = [.. lineIds];
        }

        PhoneCall? found = null;
        try
        {
            foreach (var lineId in ids)
            {
                var line = await PhoneLine.FromIdAsync(lineId);
                if (line is null || line.Transport != PhoneLineTransport.Bluetooth || !SameTransport(line.TransportDeviceId, selectedId))
                {
                    continue;
                }

                var result = await line.GetAllActivePhoneCallsAsync().AsTask(stop.Token);
                foreach (var call in result.AllActivePhoneCalls)
                {
                    if (call.Status is PhoneCallStatus.Incoming or PhoneCallStatus.Dialing or PhoneCallStatus.Talking or PhoneCallStatus.Held)
                    {
                        found = call;
                        break;
                    }
                }

                if (found is not null)
                {
                    break;
                }
            }
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException or InvalidOperationException)
        {
            PublishError(HeadsetErrors.Command);
            return;
        }

        if (found is null)
        {
            currentCall = null;
            currentCallId = "";
            lastCallStatus = null;
            routeTried = false;
            state.Call = "idle";
            state.Caller = "";
            state.Audio = false;
            state.Muted = false;
            state.CanHold = false;
            state.AudioFailed = false;
            Publish();
            return;
        }

        if (currentCallId != found.CallId)
        {
            currentCallId = found.CallId;
            routeTried = false;
            state.Caller = "";
        }

        currentCall = found;

        lastCallStatus = found.Status;
        state.Call = found.Status switch
        {
            PhoneCallStatus.Incoming => "incoming",
            PhoneCallStatus.Dialing => "outgoing",
            PhoneCallStatus.Talking => "active",
            PhoneCallStatus.Held => "held",
            _ => "idle",
        };
        state.Muted = found.IsMuted;
        state.Audio = found.AudioDevice == PhoneCallAudioDevice.LocalDevice;
        state.AudioFailed = false;
        try
        {
            var info = await found.GetPhoneCallInfoAsync().AsTask(stop.Token);
            state.Caller = string.IsNullOrWhiteSpace(info.DisplayName) ? info.PhoneNumber ?? "" : info.DisplayName;
            state.CanHold = info.IsHoldSupported;
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
        }

        if (state.Call == "active" && !state.Audio && !routeTried)
        {
            await RouteToThisPcAsync();
            await PollAsync();
            return;
        }

        Publish();
    }

    static Task RouteToThisPcAsync()
    {
        if (currentCall is null)
        {
            return Task.CompletedTask;
        }

        try
        {
            var status = currentCall.ChangeAudioDevice(PhoneCallAudioDevice.LocalDevice);
            state.Audio = status == PhoneCallOperationStatus.Succeeded;
            state.AudioFailed = !state.Audio;
            if (state.Audio)
            {
                routeTried = true;
            }
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            state.AudioFailed = true;
        }

        Publish();
        return Task.CompletedTask;
    }

    static async Task ShutdownAsync()
    {
        if (currentCall is not null)
        {
            try
            {
                // Closing Nexus returns the call to the phone; the call itself stays up there.
                currentCall.ChangeAudioDevice(PhoneCallAudioDevice.RemoteDevice);
            }
            catch (Exception error) when (error is COMException or InvalidOperationException)
            {
            }
        }

        if (selected is not null)
        {
            try
            {
                if (selected.IsRegistered())
                {
                    selected.UnregisterApp();
                }
            }
            catch (Exception error) when (error is COMException or InvalidOperationException)
            {
            }
        }

        if (watcher is not null)
        {
            try { watcher.Stop(); } catch (Exception) { }
            watcher = null;
        }

        await Task.CompletedTask;
    }
}
