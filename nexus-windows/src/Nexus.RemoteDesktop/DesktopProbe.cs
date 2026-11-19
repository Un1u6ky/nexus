using System.Net;
using System.Text;

namespace Nexus.RemoteDesktop;

/// The probe and its answer. mDNS does not cross a mesh network such as Tailscale,
/// so the viewer asks each trusted computer at the address the file session already knows.
public static class DesktopProbeMessage
{
    /// An answer older than this no longer lists the computer.
    public static readonly TimeSpan Lifetime = TimeSpan.FromSeconds(15);

    /// The probe payload: the viewer's id as 36 characters, then its 65-byte public key, as in a hello.
    public static byte[] Request(Guid id, byte[] publicKey)
    {
        var payload = new List<byte>(101);
        payload.AddRange(Encoding.UTF8.GetBytes(id.ToString("D")));
        payload.AddRange(publicKey);
        return payload.ToArray();
    }

    /// The answer payload: the host's id as 36 characters, then its mode, empty or "display".
    public static byte[] Reply(Guid id, string mode)
    {
        var payload = new List<byte>(48);
        payload.AddRange(Encoding.UTF8.GetBytes(id.ToString("D")));
        payload.AddRange(Encoding.UTF8.GetBytes(mode));
        return payload.ToArray();
    }

    public static (Guid Id, string Mode)? Answer(byte[] payload)
    {
        if (payload.Length < 36 || payload.Length > 64 || !Guid.TryParse(Encoding.UTF8.GetString(payload, 0, 36), out var id))
        {
            return null;
        }

        return (id, Encoding.UTF8.GetString(payload, 36, payload.Length - 36));
    }

    /// Each IPv4 address the file session knows for a trusted computer that is online.
    public static List<(Guid Id, string Host)> Targets(IReadOnlyList<DesktopComputer> computers)
    {
        var targets = new List<(Guid Id, string Host)>();
        foreach (var computer in computers)
        {
            if (!computer.Online || computer.Phone || string.IsNullOrWhiteSpace(computer.Host))
            {
                continue;
            }

            foreach (var part in computer.Host.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                if (DesktopTarget.Ipv4(part))
                {
                    targets.Add((computer.Id, part));
                }
            }
        }

        return targets;
    }

    /// mDNS answers first; a probe answer fills in a computer mDNS did not reach.
    public static List<DesktopPeer> Merge(IReadOnlyList<DesktopPeer> discovered, IReadOnlyList<DesktopPeer> probed)
    {
        var merged = discovered.ToList();
        foreach (var peer in probed)
        {
            if (merged.All(known => known.Id != peer.Id))
            {
                merged.Add(peer);
            }
        }

        return merged;
    }
}

/// Sends the probe from its own socket and keeps the answers.
public sealed class DesktopProbe : IDisposable
{
    readonly object gate = new();
    readonly Dictionary<string, Guid> expected = new();
    readonly Dictionary<Guid, (DesktopPeer Peer, long At)> seen = new();
    DesktopSocket? socket;
    Thread? thread;
    bool running;

    public event Action<IReadOnlyList<DesktopPeer>>? PeersChanged;

    /// Turns the rotating id in an answer into the trusted computer's id.
    public Func<Guid, Guid>? ResolvePresence { get; set; }

    public void Send(IReadOnlyList<(Guid Id, string Host)> targets, Guid localId, byte[]? publicKey)
    {
        if (publicKey is not { Length: 65 })
        {
            return;
        }

        lock (gate)
        {
            expected.Clear();
            foreach (var target in targets)
            {
                expected.TryAdd(target.Host, target.Id);
            }

            var wanted = targets.Select(target => target.Id).ToHashSet();
            foreach (var id in seen.Keys.ToList())
            {
                if (!wanted.Contains(id) || Expired(seen[id].At))
                {
                    seen.Remove(id);
                }
            }
        }

        Publish();
        if (targets.Count == 0)
        {
            return;
        }

        var opened = Open();
        if (opened is null)
        {
            return;
        }

        var packet = new DesktopPacket { Kind = DesktopPacketKind.Probe, Payload = DesktopProbeMessage.Request(localId, publicKey) };
        foreach (var target in targets)
        {
            if (IPAddress.TryParse(target.Host, out var address))
            {
                opened.Send(packet, new IPEndPoint(address, DesktopTarget.Port));
            }
        }
    }

    DesktopSocket? Open()
    {
        lock (gate)
        {
            if (socket is not null)
            {
                return socket;
            }

            try
            {
                var made = new DesktopSocket();
                made.Bind();
                socket = made;
                running = true;
                thread = new Thread(() => ReceiveLoop(made)) { IsBackground = true, Name = "nexus-desktop-probe" };
                thread.Start();
                return made;
            }
            catch (Exception)
            {
                return null;
            }
        }
    }

    void ReceiveLoop(DesktopSocket listening)
    {
        var buffer = new byte[2048];
        while (true)
        {
            lock (gate)
            {
                if (!running || socket != listening)
                {
                    return;
                }
            }

            try
            {
                if (!listening.TryReceive(buffer, out var packet, out var remote) || packet is null || remote is null)
                {
                    continue;
                }

                if (packet.Kind != DesktopPacketKind.Present || DesktopProbeMessage.Answer(packet.Payload) is not { } answer)
                {
                    continue;
                }

                var host = remote.Address.ToString();
                var answered = ResolvePresence?.Invoke(answer.Id) ?? answer.Id;
                lock (gate)
                {
                    // Only the computer that was asked at this address may answer for it.
                    if (!expected.TryGetValue(host, out var id) || id != answered)
                    {
                        continue;
                    }

                    seen[answered] = (new DesktopPeer { Id = answered, Name = "", Host = host, Port = DesktopTarget.Port, Mode = answer.Mode }, Environment.TickCount64);
                }

                Publish();
            }
            catch (Exception)
            {
                return;
            }
        }
    }

    static bool Expired(long at) => Environment.TickCount64 - at >= (long)DesktopProbeMessage.Lifetime.TotalMilliseconds;

    void Publish()
    {
        List<DesktopPeer> found;
        lock (gate)
        {
            found = seen.Values.Where(entry => !Expired(entry.At)).Select(entry => entry.Peer).ToList();
        }

        PeersChanged?.Invoke(found);
    }

    public void Dispose()
    {
        DesktopSocket? closing;
        lock (gate)
        {
            running = false;
            closing = socket;
            socket = null;
        }

        closing?.Dispose();
    }
}
