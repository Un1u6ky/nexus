using System.Threading.Channels;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Security.Cryptography;
using Windows.Storage.Streams;

namespace Nexus.PhoneNotifications;

/// <summary>
/// Reads the notifications of one paired iPhone over ANCS and asks for its actions.
/// The connection is kept by Windows (GattSession.MaintainConnection) and set up again after every reconnect.
/// Events come on a thread-pool thread.
/// </summary>
public sealed class AncsClient : IDisposable
{
    static readonly TimeSpan AnswerLimit = TimeSpan.FromSeconds(6);
    static readonly TimeSpan RetryDelay = TimeSpan.FromSeconds(15);

    readonly object gate = new();
    readonly AncsAssembler assembler = new();
    readonly Dictionary<string, string> appNames = new();
    readonly HashSet<uint> live = new();
    readonly SemaphoreSlim wake = new(0, int.MaxValue);
    readonly SemaphoreSlim controlGate = new(1, 1);
    Channel<AncsEvent> fetches = Channel.CreateUnbounded<AncsEvent>();
    TaskCompletionSource<AncsResponse>? answer;
    CancellationTokenSource? stop;
    Task? running;
    BluetoothLEDevice? device;
    GattSession? session;
    GattDeviceService? service;
    GattCharacteristic? notificationSource;
    GattCharacteristic? controlPoint;
    GattCharacteristic? dataSource;
    int generation;
    string status = "Off.";

    /// A new or changed notification with its text.
    public event Action<PhoneNotification>? Posted;

    /// The iPhone removed a notification.
    public event Action<uint>? Removed;

    /// The connection was set up again; the iPhone sends its notifications anew with new numbers.
    public event Action? Cleared;

    public event Action? Changed;

    /// Windows has no Bluetooth LE pairing under the chosen id. Raised on each try, about every 15 seconds.
    public event Action? NotPaired;

    public string Status
    {
        get { lock (gate) return status; }
    }

    public bool Connected { get; private set; }

    /// The chosen iPhone's Bluetooth address as Windows knows it from the pairing, or null.
    public ulong? Address
    {
        get
        {
            try
            {
                return device?.BluetoothAddress;
            }
            catch (Exception)
            {
                return null;
            }
        }
    }

    public string? DeviceId { get; private set; }

    public void Start(string deviceId)
    {
        Stop();
        var cancel = new CancellationTokenSource();
        lock (gate)
        {
            stop = cancel;
            DeviceId = deviceId;
            fetches = Channel.CreateUnbounded<AncsEvent>();
        }

        SetStatus("Connecting to the iPhone…");
        var reader = fetches.Reader;
        running = Task.WhenAll(
            Task.Run(() => RunAsync(deviceId, cancel.Token)),
            Task.Run(() => FetchLoopAsync(reader, cancel.Token)));
    }

    public void Stop()
    {
        CancellationTokenSource? cancel;
        lock (gate)
        {
            cancel = stop;
            stop = null;
            DeviceId = null;
            fetches.Writer.TryComplete();
        }

        cancel?.Cancel();
        // One run at a time: the old run owns the device fields until it has stopped. Nothing it awaits needs this thread.
        try
        {
            running?.Wait(TimeSpan.FromSeconds(5));
        }
        catch (Exception)
        {
        }

        running = null;
        cancel?.Dispose();
        Teardown();
        if (device is not null)
        {
            device.ConnectionStatusChanged -= ConnectionChanged;
            device.Dispose();
            device = null;
        }

        session?.Dispose();
        session = null;
        SetStatus("Off.");
    }

    public void Dispose() => Stop();

    /// Positive is Answer or OK, negative is Decline or Clear. Returns an error text, or null when the iPhone took it.
    public async Task<string?> PerformAsync(uint uid, AncsAction action)
    {
        var point = controlPoint;
        if (point is null || !Connected)
        {
            return "The iPhone is not connected.";
        }

        await controlGate.WaitAsync().ConfigureAwait(false);
        try
        {
            return await WriteAsync(point, Ancs.PerformAction(uid, action)).ConfigureAwait(false);
        }
        finally
        {
            controlGate.Release();
        }
    }

    async Task RunAsync(string deviceId, CancellationToken cancel)
    {
        // Windows can miss the paired device for a while (the radio starting, the pairing made again), so
        // a miss is tried again instead of ending the run.
        while (true)
        {
            try
            {
                device = await BluetoothLEDevice.FromIdAsync(deviceId).AsTask(cancel).ConfigureAwait(false);
            }
            catch (Exception) when (!cancel.IsCancellationRequested)
            {
            }
            catch (OperationCanceledException)
            {
            }

            if (cancel.IsCancellationRequested)
            {
                device?.Dispose();
                device = null;
                return;
            }

            if (device is not null)
            {
                break;
            }

            SetStatus("This iPhone is not paired with this PC. Pair it again.");
            NotPaired?.Invoke();
            try
            {
                await Task.Delay(RetryDelay, cancel).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }

        device.ConnectionStatusChanged += ConnectionChanged;
        try
        {
            session = await GattSession.FromDeviceIdAsync(device.BluetoothDeviceId).AsTask(cancel).ConfigureAwait(false);
            session.MaintainConnection = true;
        }
        catch (Exception) when (!cancel.IsCancellationRequested)
        {
        }

        while (!cancel.IsCancellationRequested)
        {
            if (!Connected)
            {
                var problem = await SetupAsync(cancel).ConfigureAwait(false);
                if (problem is not null)
                {
                    SetStatus(problem);
                }
            }

            try
            {
                await wake.WaitAsync(Connected ? Timeout.InfiniteTimeSpan : RetryDelay, cancel).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    void ConnectionChanged(BluetoothLEDevice sender, object args)
    {
        if (DeviceId is null)
        {
            return;
        }

        if (sender.ConnectionStatus == BluetoothConnectionStatus.Disconnected && Connected)
        {
            Teardown();
            SetStatus("The iPhone is out of reach. Nexus reconnects when it is back.");
        }

        wake.Release();
    }

    /// Opens ANCS and subscribes. Returns why it failed, or null once notifications flow.
    async Task<string?> SetupAsync(CancellationToken cancel)
    {
        var phone = device;
        if (phone is null)
        {
            return "This iPhone is not paired with this PC.";
        }

        try
        {
            var found = await phone.GetGattServicesForUuidAsync(Ancs.Service, BluetoothCacheMode.Uncached).AsTask(cancel).ConfigureAwait(false);
            if (found.Status == GattCommunicationStatus.AccessDenied)
            {
                return "Windows denied Bluetooth access. Allow Bluetooth for apps in Windows Settings › Privacy & security.";
            }

            if (found.Status != GattCommunicationStatus.Success || found.Services.Count == 0)
            {
                return phone.ConnectionStatus == BluetoothConnectionStatus.Connected
                    ? "The iPhone does not share notifications with this PC yet. On the iPhone, open Settings › Bluetooth, tap ⓘ next to this PC, and turn on Share System Notifications."
                    : "Waiting for the iPhone. Keep its Bluetooth on and the iPhone near this PC.";
            }

            Teardown();
            var next = found.Services[0];
            var chars = await next.GetCharacteristicsAsync(BluetoothCacheMode.Uncached).AsTask(cancel).ConfigureAwait(false);
            if (chars.Status != GattCommunicationStatus.Success)
            {
                next.Dispose();
                return "Allow notifications on the iPhone: it asks once after pairing.";
            }

            GattCharacteristic? Pick(Guid id) => chars.Characteristics.FirstOrDefault(item => item.Uuid == id);
            var source = Pick(Ancs.NotificationSource);
            var point = Pick(Ancs.ControlPoint);
            var data = Pick(Ancs.DataSource);
            if (source is null || point is null || data is null)
            {
                next.Dispose();
                return "The iPhone's notification service is incomplete.";
            }

            int now;
            lock (gate)
            {
                generation++;
                now = generation;
                service = next;
                notificationSource = source;
                controlPoint = point;
                dataSource = data;
                live.Clear();
                assembler.Reset();
            }

            Cleared?.Invoke();
            data.ValueChanged += DataArrived;
            source.ValueChanged += SourceArrived;
            // The Data Source first, so no answer to an early request is lost.
            var problem = await SubscribeAsync(data).ConfigureAwait(false) ?? await SubscribeAsync(source).ConfigureAwait(false);
            if (problem is not null)
            {
                Teardown();
                return problem;
            }

            if (now != generation)
            {
                return null;
            }

            Connected = true;
            SetStatus($"Connected to {phone.Name}.");
            return null;
        }
        catch (OperationCanceledException)
        {
            return null;
        }
        catch (Exception error)
        {
            Teardown();
            return $"Bluetooth failed: {error.Message}";
        }
    }

    static async Task<string?> SubscribeAsync(GattCharacteristic characteristic)
    {
        var result = await characteristic
            .WriteClientCharacteristicConfigurationDescriptorWithResultAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify)
            .AsTask()
            .ConfigureAwait(false);
        return result.Status switch
        {
            GattCommunicationStatus.Success => null,
            // Insufficient authentication or encryption: the bond is missing or the iPhone has not allowed this PC yet.
            GattCommunicationStatus.ProtocolError when result.ProtocolError is 0x05 or 0x0F =>
                "Allow notifications on the iPhone. If it does not ask, unpair and pair the iPhone again.",
            GattCommunicationStatus.AccessDenied => "Allow notifications on the iPhone: it asks once after pairing.",
            GattCommunicationStatus.Unreachable => "Waiting for the iPhone. Keep its Bluetooth on and the iPhone near this PC.",
            _ => $"The iPhone refused the subscription ({result.Status}).",
        };
    }

    void Teardown()
    {
        GattDeviceService? old;
        TaskCompletionSource<AncsResponse>? pending;
        lock (gate)
        {
            Connected = false;
            if (notificationSource is not null)
            {
                notificationSource.ValueChanged -= SourceArrived;
            }

            if (dataSource is not null)
            {
                dataSource.ValueChanged -= DataArrived;
            }

            old = service;
            service = null;
            notificationSource = null;
            controlPoint = null;
            dataSource = null;
            assembler.Reset();
            pending = answer;
            answer = null;
        }

        pending?.TrySetCanceled();
        old?.Dispose();
    }

    void SourceArrived(GattCharacteristic sender, GattValueChangedEventArgs args)
    {
        if (!Ancs.TryParseEvent(Bytes(args.CharacteristicValue), out var ancs))
        {
            return;
        }

        if (ancs.Kind == AncsEventKind.Removed)
        {
            lock (gate)
            {
                live.Remove(ancs.Uid);
            }

            Removed?.Invoke(ancs.Uid);
            return;
        }

        lock (gate)
        {
            live.Add(ancs.Uid);
            fetches.Writer.TryWrite(ancs);
        }
    }

    void DataArrived(GattCharacteristic sender, GattValueChangedEventArgs args)
    {
        var bytes = Bytes(args.CharacteristicValue);
        AncsResponse? done;
        TaskCompletionSource<AncsResponse>? pending;
        lock (gate)
        {
            done = assembler.Add(bytes);
            pending = done is null ? null : answer;
            if (done is not null)
            {
                answer = null;
            }
        }

        if (done is not null)
        {
            pending?.TrySetResult(done);
        }
    }

    async Task FetchLoopAsync(ChannelReader<AncsEvent> reader, CancellationToken cancel)
    {
        try
        {
            await foreach (var ancs in reader.ReadAllAsync(cancel).ConfigureAwait(false))
            {
                try
                {
                    await FetchAsync(ancs).ConfigureAwait(false);
                }
                catch (Exception) when (!cancel.IsCancellationRequested)
                {
                }
            }
        }
        catch (OperationCanceledException)
        {
        }
    }

    async Task FetchAsync(AncsEvent ancs)
    {
        int asked;
        lock (gate)
        {
            if (!live.Contains(ancs.Uid))
            {
                return;
            }

            asked = generation;
        }

        var response = await AskAsync(Ancs.GetNotificationAttributes(ancs.Uid, Ancs.NotificationAttributes), expectApp: false).ConfigureAwait(false);
        if (response is null)
        {
            return;
        }

        var appId = response.Get(AncsAttribute.AppIdentifier);
        string? app;
        lock (gate)
        {
            appNames.TryGetValue(appId, out app);
        }

        if (app is null && !string.IsNullOrEmpty(appId))
        {
            var named = await AskAsync(Ancs.GetAppAttributes(appId), expectApp: true).ConfigureAwait(false);
            app = named?.Get((AncsAttribute)AncsAppAttribute.DisplayName) ?? "";
            lock (gate)
            {
                appNames[appId] = app;
            }
        }

        lock (gate)
        {
            if (asked != generation || !live.Contains(ancs.Uid))
            {
                return;
            }
        }

        Posted?.Invoke(PhoneNotification.From(ancs, response, app ?? ""));
    }

    /// One Control Point request at a time; the Data Source answer has no request number.
    async Task<AncsResponse?> AskAsync(byte[] request, bool expectApp)
    {
        await controlGate.WaitAsync().ConfigureAwait(false);
        try
        {
            GattCharacteristic? point;
            var waiter = new TaskCompletionSource<AncsResponse>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (gate)
            {
                point = controlPoint;
                if (point is null)
                {
                    return null;
                }

                if (expectApp)
                {
                    assembler.ExpectApp();
                }
                else
                {
                    assembler.ExpectNotification(Ancs.NotificationAttributes);
                }

                answer = waiter;
            }

            if (await WriteAsync(point, request).ConfigureAwait(false) is not null)
            {
                lock (gate)
                {
                    assembler.Reset();
                    answer = null;
                }

                return null;
            }

            try
            {
                return await waiter.Task.WaitAsync(AnswerLimit).ConfigureAwait(false);
            }
            catch (Exception)
            {
                lock (gate)
                {
                    if (ReferenceEquals(answer, waiter))
                    {
                        assembler.Reset();
                        answer = null;
                    }
                }

                return null;
            }
        }
        finally
        {
            controlGate.Release();
        }
    }

    static async Task<string?> WriteAsync(GattCharacteristic point, byte[] request)
    {
        try
        {
            var result = await point
                .WriteValueWithResultAsync(CryptographicBuffer.CreateFromByteArray(request), GattWriteOption.WriteWithResponse)
                .AsTask()
                .ConfigureAwait(false);
            return result.Status switch
            {
                GattCommunicationStatus.Success => null,
                GattCommunicationStatus.ProtocolError => Ancs.ErrorText(result.ProtocolError ?? 0),
                _ => "The iPhone is not connected.",
            };
        }
        catch (Exception error)
        {
            return $"Bluetooth failed: {error.Message}";
        }
    }

    static byte[] Bytes(IBuffer buffer)
    {
        CryptographicBuffer.CopyToByteArray(buffer, out var bytes);
        return bytes ?? Array.Empty<byte>();
    }

    void SetStatus(string text)
    {
        lock (gate)
        {
            if (status == text)
            {
                return;
            }

            status = text;
        }

        Changed?.Invoke();
    }
}
