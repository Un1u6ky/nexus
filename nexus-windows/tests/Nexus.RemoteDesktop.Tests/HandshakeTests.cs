using System.Net;
using System.Security.Cryptography;
using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

/// The screen handshake (NX-011, NX-020, NX-036), against a host fed by hand on loopback ports. A fake core gives a
/// key only to trusted devices.
public class HandshakeTests
{
    static readonly byte[] PairKey = Enumerable.Repeat((byte)9, 32).ToArray();

    static byte[] CoreKey(Guid id, byte[] context, HashSet<Guid> trusted) =>
        trusted.Contains(id) ? SHA256.HashData(PairKey.Concat(context).ToArray()) : null!;

    sealed class Loop : IDisposable
    {
        public readonly DesktopSocket HostSocket = new();
        public readonly IPEndPoint HostAddress;
        public readonly DesktopHost Host;
        public readonly string AllowFile = Path.Combine(Path.GetTempPath(), "nexus-allow-" + Guid.NewGuid().ToString("N") + ".txt");
        readonly byte[] buffer = new byte[2048];

        public Loop(HashSet<Guid> trusted, Func<Guid, Guid> resolve)
        {
            HostAddress = new IPEndPoint(IPAddress.Loopback, HostSocket.Bind());
            Host = new DesktopHost(new DesktopAllow(AllowFile), HostSocket) { ResolvePresence = resolve };
            Host.SetIdentity(null, (id, context) => CoreKey(id, context, trusted));
        }

        public void Pump()
        {
            var until = Environment.TickCount64 + 1000;
            while (Environment.TickCount64 < until)
            {
                if (HostSocket.TryReceive(buffer, out var packet, out var remote) && packet is not null && remote is not null)
                {
                    Host.Receive(packet, remote);
                    return;
                }
            }
        }

        public void Dispose()
        {
            HostSocket.Dispose();
            File.Delete(AllowFile);
        }
    }

    static DesktopPacket? Next(DesktopSocket socket, int milliseconds = 700)
    {
        var buffer = new byte[2048];
        var until = Environment.TickCount64 + milliseconds;
        while (Environment.TickCount64 < until)
        {
            if (socket.TryReceive(buffer, out var packet, out _) && packet is not null)
            {
                return packet;
            }
        }

        return null;
    }

    [Fact]
    public void ARecordedHelloChangesNothingAndEachSessionHasItsOwnKey()
    {
        var device = Guid.NewGuid();
        var rotating = Guid.NewGuid();
        var trusted = new HashSet<Guid> { device };
        using var loop = new Loop(trusted, seen => seen == rotating ? device : seen);
        using var viewer = new DesktopSocket();
        viewer.Bind();
        using var attacker = new DesktopSocket();
        attacker.Bind();
        loop.Host.Allowed.Remember(device);

        viewer.Send(new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(Guid.NewGuid(), DesktopHandshake.Nonce()) }, loop.HostAddress);
        loop.Pump();
        Assert.Equal(DesktopPacketKind.Reject, Next(viewer)?.Kind);

        var viewerNonce = DesktopHandshake.Nonce();
        var hello = new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, viewerNonce) };
        viewer.Send(hello, loop.HostAddress);
        loop.Pump();
        var challenge = Next(viewer);
        Assert.NotNull(challenge);
        Assert.Equal(DesktopPacketKind.Challenge, challenge!.Kind);
        Assert.Equal(DesktopPacket.NonceSize, challenge.Payload.Length);
        Assert.Null(loop.Host.CurrentViewer);
        var key = CoreKey(device, DesktopHandshake.Context(viewerNonce, challenge.Payload), trusted);

        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = challenge.Session }, RandomNumberGenerator.GetBytes(32)), loop.HostAddress);
        loop.Pump();
        Assert.Null(Next(viewer));
        Assert.Null(loop.Host.CurrentViewer);

        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = challenge.Session }, key), loop.HostAddress);
        loop.Pump();
        var accept = Next(viewer);
        Assert.Equal(DesktopPacketKind.Accept, accept?.Kind);
        Assert.Equal(challenge.Session, accept!.Session);
        Assert.NotNull(DesktopGuard.Reveal(accept, key));
        Assert.Equal(device, loop.Host.CurrentViewer);

        // Someone who recorded the hello sends it again from another address and cannot answer.
        attacker.Send(hello, loop.HostAddress);
        loop.Pump();
        var stolen = Next(attacker);
        Assert.Equal(DesktopPacketKind.Challenge, stolen?.Kind);
        var guessed = CoreKey(device, DesktopHandshake.Context(viewerNonce, new byte[16]), trusted);
        attacker.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = stolen!.Session }, guessed), loop.HostAddress);
        loop.Pump();
        Assert.Null(Next(attacker));
        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = challenge.Session }, key), loop.HostAddress);
        loop.Pump();
        var alive = Next(viewer);
        Assert.Equal(DesktopPacketKind.Keepalive, alive?.Kind);
        Assert.NotNull(DesktopGuard.Reveal(alive!, key));
        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = challenge.Session + 1 }, key), loop.HostAddress);
        loop.Pump();
        Assert.Null(Next(viewer));

        trusted.Clear();
        loop.Host.KeepViewers(Array.Empty<Guid>());
        Assert.Equal(DesktopPacketKind.Reject, Next(viewer)?.Kind);
        Assert.Null(loop.Host.CurrentViewer);
        Assert.False(loop.Host.Allowed.Known(device));
        viewer.Send(new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, DesktopHandshake.Nonce()) }, loop.HostAddress);
        loop.Pump();
        Assert.Equal(DesktopPacketKind.Reject, Next(viewer)?.Kind);

        trusted.Add(device);
        loop.Host.Allowed.Remember(device);
        var again = DesktopHandshake.Nonce();
        viewer.Send(new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, again) }, loop.HostAddress);
        loop.Pump();
        var second = Next(viewer)!;
        var secondKey = CoreKey(device, DesktopHandshake.Context(again, second.Payload), trusted);
        Assert.NotEqual(key, secondKey);
        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = second.Session }, secondKey), loop.HostAddress);
        loop.Pump();
        Assert.Equal(DesktopPacketKind.Accept, Next(viewer)?.Kind);
        loop.Host.ViewerTimeout = 200;
        Thread.Sleep(300);
        loop.Host.DropSilentViewer();
        Assert.Equal(DesktopPacketKind.Reject, Next(viewer)?.Kind);
        Assert.Null(loop.Host.CurrentViewer);
    }

    /// NX-044: the host's receive path fed with a stranger's noise and with damaged copies of the viewer's own
    /// packets. Nothing throws, nobody else gets the screen, and the viewer keeps it with its key.
    [Fact]
    public void NoiseFromAStrangerLeavesTheViewerInControl()
    {
        var device = Guid.NewGuid();
        var rotating = Guid.NewGuid();
        var trusted = new HashSet<Guid> { device };
        using var loop = new Loop(trusted, seen => seen == rotating ? device : seen);
        using var viewer = new DesktopSocket();
        var viewerAddress = new IPEndPoint(IPAddress.Loopback, viewer.Bind());
        using var stranger = new DesktopSocket();
        var strangerAddress = new IPEndPoint(IPAddress.Loopback, stranger.Bind());
        loop.Host.Allowed.Remember(device);

        var viewerNonce = DesktopHandshake.Nonce();
        viewer.Send(new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, viewerNonce) }, loop.HostAddress);
        loop.Pump();
        var challenge = Next(viewer)!;
        var key = CoreKey(device, DesktopHandshake.Context(viewerNonce, challenge.Payload), trusted);
        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = challenge.Session }, key), loop.HostAddress);
        loop.Pump();
        Assert.Equal(DesktopPacketKind.Accept, Next(viewer)?.Kind);

        // No sealed input among the seeds: a copy that a flip left whole would move this PC's pointer.
        var seeds = new List<byte[]>
        {
            DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = challenge.Session }, key).Encode(),
            DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.RequestKeyframe, Session = challenge.Session }, key).Encode(),
            DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Answer, Session = challenge.Session }, key).Encode(),
            new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, viewerNonce) }.Encode(),
            new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(Guid.NewGuid(), DesktopHandshake.Nonce()) }.Encode(),
            new DesktopPacket { Kind = DesktopPacketKind.Probe, Payload = DesktopProbeMessage.Request(Guid.NewGuid(), new byte[65]) }.Encode(),
            new DesktopPacket { Kind = DesktopPacketKind.Reject, Session = challenge.Session }.Encode(),
        };
        var random = new Random(0x4E584852);
        var reached = 0;
        for (var round = 0; round < 40_000; round++)
        {
            if (DesktopPacket.Decode(NoiseTests.Damaged(random, seeds)) is not { } packet)
            {
                continue;
            }

            reached++;
            // An open Reject from the viewer's own address ends its session by design; a stranger's does not.
            var fromViewer = random.Next(2) == 0 && packet.Kind != DesktopPacketKind.Reject;
            loop.Host.Receive(packet, fromViewer ? viewerAddress : strangerAddress);
        }

        Assert.True(reached > 10_000, "the damaged packets reach the host behind the header");
        Assert.Equal(device, loop.Host.CurrentViewer);

        var strangerHeard = new List<DesktopPacketKind>();
        while (Next(stranger, 50) is { } heard)
        {
            strangerHeard.Add(heard.Kind);
        }

        Assert.DoesNotContain(DesktopPacketKind.Accept, strangerHeard);
        Assert.DoesNotContain(DesktopPacketKind.Keepalive, strangerHeard);
        while (Next(viewer, 50) is not null)
        {
        }

        viewer.Send(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = challenge.Session }, key), loop.HostAddress);
        loop.Pump();
        var alive = Next(viewer);
        Assert.Equal(DesktopPacketKind.Keepalive, alive?.Kind);
        Assert.NotNull(DesktopGuard.Reveal(alive!, key));
    }

    [Fact]
    public void AHelloCarriesNoDeviceIdOrKey()
    {
        var rotating = Guid.NewGuid();
        var nonce = DesktopHandshake.Nonce();
        var payload = DesktopHandshake.Hello(rotating, nonce);
        Assert.Equal(36 + DesktopPacket.NonceSize, payload.Length);
        Assert.True(DesktopHandshake.ReadHello(payload, out var id, out var read));
        Assert.Equal(rotating, id);
        Assert.Equal(nonce, read);
        Assert.False(DesktopHandshake.ReadHello(payload.Concat(new byte[65]).ToArray(), out _, out _), "a version 1 hello with a key is not read");
    }
}
