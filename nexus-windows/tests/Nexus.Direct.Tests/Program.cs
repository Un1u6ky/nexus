using System.Net.NetworkInformation;
using System.Net.Sockets;
using Nexus;
using Nexus.Direct;

// Opt-in hardware test. No listener, automatic pairing or file acceptance.
if (args is not ["--radio"]) return 2;
try
{
    var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
    if (!File.Exists(Path.Combine(folder, "identity.json"))) return 2;
    using var core = new NexusClient(folder, "Nexus", Path.Combine(folder, "incoming"), false, false, true);
    var peer = core.Trusted().Single(p => p.Platform == "macos" && p.Trust == NexusTrust.Trusted);
    using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(70));
    Console.WriteLine("BLE scan started.");
    var before = ActiveGroups().Select(n => n.Id).ToHashSet();
    await using (var hotspot = await DirectGattHost.AcceptAsync(core, peer.Id, cancel.Token))
    {
        Console.WriteLine("Authenticated. Wi-Fi Direct started. Ready packet delivered.");
        bool up = false;
        for (var i = 0; i < 15; i++)
        {
            await Task.Delay(1000, cancel.Token);
            if (hotspot.Stopped.IsCompleted) throw new InvalidOperationException("Group stopped early");
            if (!up && ActiveGroups().Any(n => !before.Contains(n.Id)))
            {
                Console.WriteLine("New Wi-Fi Direct adapter up with IPv4.");
                up = true;
            }
        }
        if (!up) throw new InvalidOperationException("No new Wi-Fi Direct IPv4 interface");
    }
    for (var i = 0; i < 10 && ActiveGroups().Any(n => !before.Contains(n.Id)); i++) await Task.Delay(500);
    if (ActiveGroups().Any(n => !before.Contains(n.Id))) throw new InvalidOperationException("Group still active");
    Console.WriteLine("Wi-Fi Direct stopped.");
    return 0;
}
catch (Exception error)
{
    Console.Error.WriteLine($"{error.GetType().Name} {error.HResult:X}: {error.Message}");
    return 1;
}

static IEnumerable<NetworkInterface> ActiveGroups() =>
    NetworkInterface.GetAllNetworkInterfaces().Where(n => n.OperationalStatus == OperationalStatus.Up &&
        n.Description.Contains("Wi-Fi Direct", StringComparison.OrdinalIgnoreCase) &&
        n.GetIPProperties().UnicastAddresses.Any(a => a.Address.AddressFamily == AddressFamily.InterNetwork));
