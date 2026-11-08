using Windows.Devices.Bluetooth;
using Windows.Devices.Enumeration;

namespace Nexus.PhoneNotifications;

/// <summary>
/// Whether an iPhone paired with this PC over classic Bluetooth (calls, music, Phone Link) is connected now.
/// Dynamic Lock follows the same link. It holds while the iPhone is locked or Nexus on it is in the background,
/// when neither Nexus nor ANCS hears the phone, and drops once the phone is out of reach.
/// </summary>
public sealed class ClassicIphoneLink : IDisposable
{
    static readonly TimeSpan Refresh = TimeSpan.FromSeconds(30);
    readonly object gate = new();
    readonly List<BluetoothDevice> devices = new();
    CancellationTokenSource? stop;

    /// True while any paired iPhone is connected over classic Bluetooth.
    public bool Connected
    {
        get
        {
            lock (gate)
            {
                foreach (var device in devices)
                {
                    try
                    {
                        if (device.ConnectionStatus == BluetoothConnectionStatus.Connected)
                        {
                            return true;
                        }
                    }
                    catch (Exception)
                    {
                    }
                }

                return false;
            }
        }
    }

    public void Start()
    {
        if (stop is not null)
        {
            return;
        }

        var cancel = new CancellationTokenSource();
        stop = cancel;
        _ = Task.Run(() => LoopAsync(cancel.Token));
    }

    public void Stop()
    {
        stop?.Cancel();
        stop?.Dispose();
        stop = null;
        Clear();
    }

    public void Dispose() => Stop();

    async Task LoopAsync(CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            await ListAsync(cancel).ConfigureAwait(false);
            try
            {
                await Task.Delay(Refresh, cancel).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    /// The paired list can change while Nexus runs, so it is read again now and then.
    async Task ListAsync(CancellationToken cancel)
    {
        var found = new List<BluetoothDevice>();
        try
        {
            var paired = await DeviceInformation.FindAllAsync(BluetoothDevice.GetDeviceSelectorFromPairingState(true)).AsTask(cancel).ConfigureAwait(false);
            foreach (var item in paired.Where(item => IphoneFinder.LooksLikeIphone(item.Name)))
            {
                try
                {
                    if (await BluetoothDevice.FromIdAsync(item.Id).AsTask(cancel).ConfigureAwait(false) is { } device)
                    {
                        found.Add(device);
                    }
                }
                catch (Exception) when (!cancel.IsCancellationRequested)
                {
                }
            }
        }
        catch (Exception) when (!cancel.IsCancellationRequested)
        {
        }
        catch (OperationCanceledException)
        {
        }

        if (cancel.IsCancellationRequested)
        {
            foreach (var device in found)
            {
                device.Dispose();
            }

            return;
        }

        lock (gate)
        {
            foreach (var device in devices)
            {
                device.Dispose();
            }

            devices.Clear();
            devices.AddRange(found);
        }
    }

    void Clear()
    {
        lock (gate)
        {
            foreach (var device in devices)
            {
                device.Dispose();
            }

            devices.Clear();
        }
    }
}
