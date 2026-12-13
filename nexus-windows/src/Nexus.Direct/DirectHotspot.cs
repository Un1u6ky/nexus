using System.Net.NetworkInformation;
using System.Net.Sockets;
using Windows.Devices.WiFiDirect;
using Windows.Security.Credentials;

namespace Nexus.Direct;

/// One Wi-Fi Direct group. Never change the user's Mobile Hotspot or enable sharing.
public sealed class DirectHotspot : IAsyncDisposable
{
    readonly WiFiDirectAdvertisementPublisher publisher = new();
    readonly TaskCompletionSource started = new(TaskCreationOptions.RunContinuationsAsynchronously);
    readonly TaskCompletionSource stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public Task Stopped => stopped.Task;

    public Guid Attempt { get; internal set; }
    public Guid Peer { get; internal set; }
    public byte[] Address { get; private set; } = [];

    // An autonomous GO is safe on an unused Wi-Fi adapter. Refuse to borrow a
    // radio carrying a connection if the driver cannot guarantee concurrency.
    public static bool Available => !NetworkInterface.GetAllNetworkInterfaces().Any(n =>
        n.OperationalStatus == OperationalStatus.Up && (n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 ||
        n.Description.Contains("Wi-Fi Direct", StringComparison.OrdinalIgnoreCase)));

    static IEnumerable<NetworkInterface> Groups() => NetworkInterface.GetAllNetworkInterfaces().Where(n =>
        n.OperationalStatus == OperationalStatus.Up && n.Description.Contains("Wi-Fi Direct", StringComparison.OrdinalIgnoreCase));

    DirectHotspot(string ssid, string password)
    {
        var ad = publisher.Advertisement;
        ad.IsAutonomousGroupOwnerEnabled = true;
        ad.LegacySettings.IsEnabled = true;
        ad.LegacySettings.Ssid = ssid;
        ad.LegacySettings.Passphrase = new PasswordCredential { Password = password };
        publisher.StatusChanged += Changed;
    }

    public static async Task<DirectHotspot> StartAsync(string ssid, string password, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        if (!Available) throw new InvalidOperationException("Wi-Fi in use");
        var group = new DirectHotspot(ssid, password);
        try
        {
            group.publisher.Start();
            await group.started.Task.WaitAsync(TimeSpan.FromSeconds(10), cancel);
            for (var i = 0; i < 40 && !group.Stopped.IsCompleted; i++)
            {
                var ip = Groups().SelectMany(n => n.GetIPProperties().UnicastAddresses)
                    .FirstOrDefault(a => a.Address.AddressFamily == AddressFamily.InterNetwork && a.Address.GetAddressBytes()[0] != 169);
                if (ip != null)
                {
                    group.Address = ip.Address.GetAddressBytes();
                    return group;
                }
                await Task.Delay(200, cancel);
            }
            throw new InvalidOperationException("Wi-Fi Direct address missing");
        }
        catch
        {
            await group.DisposeAsync();
            throw;
        }
    }

    void Changed(WiFiDirectAdvertisementPublisher sender, WiFiDirectAdvertisementPublisherStatusChangedEventArgs args)
    {
        if (args.Status == WiFiDirectAdvertisementPublisherStatus.Started)
            started.TrySetResult();
        if (args.Status is WiFiDirectAdvertisementPublisherStatus.Stopped or WiFiDirectAdvertisementPublisherStatus.Aborted)
        {
            stopped.TrySetResult();
            started.TrySetException(new InvalidOperationException($"Wi-Fi Direct: {args.Status} ({args.Error})"));
        }
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            if (!Stopped.IsCompleted)
            {
                publisher.Stop();
                if (publisher.Status is not (WiFiDirectAdvertisementPublisherStatus.Stopped or WiFiDirectAdvertisementPublisherStatus.Aborted))
                    await Stopped.WaitAsync(TimeSpan.FromSeconds(5));
            }
        }
        finally
        {
            publisher.StatusChanged -= Changed;
        }
    }
}
