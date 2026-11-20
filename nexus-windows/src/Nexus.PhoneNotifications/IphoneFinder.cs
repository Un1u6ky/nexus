using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Enumeration;
using Windows.Storage.Streams;

namespace Nexus.PhoneNotifications;

/// <summary>A Bluetooth LE device the picker offers.</summary>
public sealed record IphoneCandidate(string Id, string Name, bool Paired)
{
    public bool LooksLikeIphone => IphoneFinder.LooksLikeIphone(Name);

    /// Puts the picker's English into the window's language. The app sets it.
    public static Func<string, string> Translate { get; set; } = text => text;

    /// The ComboBox shows this text as it is, so it is translated here and not by the window's walk.
    public override string ToString() => Paired ? Name : Translate($"{Name} (not paired)");
}

/// <summary>
/// Lists paired Bluetooth LE devices and, for a few seconds, iPhones nearby that can be paired:
/// an iPhone advertises its name while Bluetooth settings are open, and the Nexus app advertises while it is on screen.
/// </summary>
public static class IphoneFinder
{
    /// The Nexus radio service and company id the iPhone app advertises (see BluetoothNearby in the app).
    static readonly Guid NexusRadio = Guid.Parse("E7584E58-5553-426C-4500-4E6578757301");
    const ushort NexusCompany = 0x4E58;
    const byte NexusIos = 4;

    public static bool LooksLikeIphone(string? name) =>
        !string.IsNullOrWhiteSpace(name)
        && (name.Contains("iPhone", StringComparison.OrdinalIgnoreCase) || name.Contains("iPad", StringComparison.OrdinalIgnoreCase));

    /// iPhones first, then the other paired devices, each by name.
    public static IReadOnlyList<IphoneCandidate> Order(IEnumerable<IphoneCandidate> items) => items
        .GroupBy(item => item.Id)
        .Select(group => group.OrderByDescending(item => item.Paired).First())
        .OrderByDescending(item => item.LooksLikeIphone)
        .ThenByDescending(item => item.Paired)
        .ThenBy(item => item.Name, StringComparer.CurrentCultureIgnoreCase)
        .ToList();

    /// <paramref name="notIphone"/> says whether a name belongs to a known device that is not an iPhone
    /// (a trusted Android phone or computer), so it is left out of the list.
    public static async Task<IReadOnlyList<IphoneCandidate>> FindAsync(TimeSpan scan, Func<string, bool>? notIphone = null, CancellationToken cancel = default)
    {
        var found = new List<IphoneCandidate>();
        try
        {
            var paired = await DeviceInformation.FindAllAsync(BluetoothLEDevice.GetDeviceSelectorFromPairingState(true)).AsTask(cancel);
            found.AddRange(paired.Select(item => new IphoneCandidate(item.Id, string.IsNullOrWhiteSpace(item.Name) ? "Bluetooth device" : item.Name, true)));
        }
        catch (Exception) when (!cancel.IsCancellationRequested)
        {
        }

        if (scan > TimeSpan.Zero)
        {
            found.AddRange(await ScanAsync(scan, cancel));
        }

        return Order(Keep(found, notIphone));
    }

    /// Leaves out a known device that is not an iPhone, unless its name says iPhone.
    public static IEnumerable<IphoneCandidate> Keep(IEnumerable<IphoneCandidate> items, Func<string, bool>? notIphone) =>
        notIphone is null ? items : items.Where(item => item.LooksLikeIphone || !notIphone(item.Name));

    static async Task<List<IphoneCandidate>> ScanAsync(TimeSpan scan, CancellationToken cancel)
    {
        var heard = new Dictionary<ulong, (BluetoothAddressType Type, string Name)>();
        // Android, Mac, Windows, and Linux advertise the same Nexus service; Nexus data that names
        // another platform keeps that address out, also when its service came in a separate event.
        var others = new HashSet<ulong>();
        // Addresses whose Nexus data names an iPhone. A Mac advertises the Nexus service without that data
        // (macOS drops it), so a device that only carries the service must also be named like an iPhone.
        var iphones = new HashSet<ulong>();
        var watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        watcher.Received += (_, args) =>
        {
            var name = args.Advertisement.LocalName ?? "";
            if (NexusPlatform(args.Advertisement) is byte platform && platform != NexusIos)
            {
                lock (heard)
                {
                    others.Add(args.BluetoothAddress);
                    heard.Remove(args.BluetoothAddress);
                }

                return;
            }

            var ios = IsNexusIphone(args.Advertisement);
            var nexus = args.Advertisement.ServiceUuids.Contains(NexusRadio) || ios;
            if (!nexus && !LooksLikeIphone(name))
            {
                return;
            }

            lock (heard)
            {
                if (others.Contains(args.BluetoothAddress))
                {
                    return;
                }

                if (ios)
                {
                    iphones.Add(args.BluetoothAddress);
                }

                if (!heard.TryGetValue(args.BluetoothAddress, out var known) || string.IsNullOrEmpty(known.Name))
                {
                    heard[args.BluetoothAddress] = (args.BluetoothAddressType, name);
                }
            }
        };

        try
        {
            watcher.Start();
            await Task.Delay(scan, cancel);
        }
        catch (Exception)
        {
        }
        finally
        {
            watcher.Stop();
        }

        List<KeyValuePair<ulong, (BluetoothAddressType Type, string Name)>> snapshot;
        HashSet<ulong> marked;
        lock (heard)
        {
            snapshot = heard.ToList();
            marked = new HashSet<ulong>(iphones);
        }

        var result = new List<IphoneCandidate>();
        foreach (var (address, (type, name)) in snapshot)
        {
            try
            {
                using var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address, type).AsTask(cancel);
                if (device is null || device.DeviceInformation.Pairing.IsPaired)
                {
                    continue;
                }

                var label = !string.IsNullOrWhiteSpace(device.Name) ? device.Name : string.IsNullOrWhiteSpace(name) ? "iPhone" : name;
                if (!Offered(marked.Contains(address), device.Name, name))
                {
                    continue;
                }

                result.Add(new IphoneCandidate(device.DeviceId, label, false));
            }
            catch (Exception) when (!cancel.IsCancellationRequested)
            {
            }
        }

        return result;
    }

    /// Whether a device heard nearby is offered: Nexus data that names an iPhone, or a name that says iPhone or iPad.
    /// A Mac, which advertises the Nexus service under the name "Mac", is not.
    public static bool Offered(bool markedIphone, string? deviceName, string? advertisedName) =>
        markedIphone || LooksLikeIphone(deviceName) || LooksLikeIphone(advertisedName);

    static bool IsNexusIphone(BluetoothLEAdvertisement advertisement) => NexusPlatform(advertisement) == NexusIos;

    /// The platform byte of Nexus data in the advertisement, or null when there is none.
    static byte? NexusPlatform(BluetoothLEAdvertisement advertisement)
    {
        foreach (var item in advertisement.ManufacturerData)
        {
            if (item.CompanyId != NexusCompany || item.Data.Length < 2)
            {
                continue;
            }

            using var reader = DataReader.FromBuffer(item.Data);
            var version = reader.ReadByte();
            var platform = reader.ReadByte();
            if (version == 2)
            {
                return platform;
            }
        }

        return null;
    }

    /// Bonds with the iPhone. The iPhone shows a pairing request, then asks to allow notifications for this PC.
    /// <paramref name="showPin"/> gets the six digits when both sides show a code.
    public static async Task<string?> PairAsync(string deviceId, Action<string>? showPin = null)
    {
        try
        {
            var info = await DeviceInformation.CreateFromIdAsync(deviceId);
            if (info.Pairing.IsPaired)
            {
                return null;
            }

            var custom = info.Pairing.Custom;
            void Requested(DeviceInformationCustomPairing sender, DevicePairingRequestedEventArgs args)
            {
                if (args.PairingKind is DevicePairingKinds.ConfirmPinMatch or DevicePairingKinds.DisplayPin && !string.IsNullOrEmpty(args.Pin))
                {
                    showPin?.Invoke(args.Pin);
                }

                args.Accept();
            }

            custom.PairingRequested += Requested;
            try
            {
                var result = await custom.PairAsync(
                    DevicePairingKinds.ConfirmOnly | DevicePairingKinds.ConfirmPinMatch | DevicePairingKinds.DisplayPin,
                    DevicePairingProtectionLevel.Encryption);
                return result.Status switch
                {
                    DevicePairingResultStatus.Paired or DevicePairingResultStatus.AlreadyPaired => null,
                    DevicePairingResultStatus.RejectedByHandler or DevicePairingResultStatus.AuthenticationFailure => "The iPhone did not confirm pairing.",
                    DevicePairingResultStatus.AuthenticationTimeout or DevicePairingResultStatus.ConnectionRejected => "The iPhone did not answer. Unlock it and keep it near this PC.",
                    // The status name (Failed, NoSupportedProfiles…) means nothing to a person, so it stays out of the text.
                    _ => "Pairing failed. Keep Nexus open on the iPhone, press Search, and try again.",
                };
            }
            finally
            {
                custom.PairingRequested -= Requested;
            }
        }
        catch (Exception error)
        {
            return $"Pairing failed: {error.Message}";
        }
    }
}
