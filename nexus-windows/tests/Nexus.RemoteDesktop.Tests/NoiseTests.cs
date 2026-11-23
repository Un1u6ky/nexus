using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

/// Random and damaged NXRD packets, as anyone on the LAN can send them: no reader throws, so the host's receive loop
/// never meets an exception from a packet. The seed is fixed, so a failure repeats.
public class NoiseTests
{
    internal static byte[] Damaged(Random random, IReadOnlyList<byte[]> seeds)
    {
        if (random.Next(8) == 0)
        {
            var noise = new byte[random.Next(1300)];
            random.NextBytes(noise);
            return noise;
        }

        var bytes = (byte[])seeds[random.Next(seeds.Count)].Clone();
        for (var flips = 1 + random.Next(4); flips > 0 && bytes.Length > 0; flips--)
        {
            bytes[random.Next(bytes.Length)] = (byte)random.Next(256);
        }

        return random.Next(4) switch
        {
            0 => bytes[..random.Next(bytes.Length + 1)],
            1 => bytes.Concat(Enumerable.Range(0, random.Next(64)).Select(_ => (byte)random.Next(256))).ToArray(),
            _ => bytes,
        };
    }

    [Fact]
    public void DamagedPacketsNeverThrow()
    {
        var random = new Random(0x4E585244);
        var key = Enumerable.Repeat((byte)5, 32).ToArray();
        var rotating = Guid.NewGuid();
        var frame = new byte[4000];
        random.NextBytes(frame);
        var publicKey = new byte[65];
        random.NextBytes(publicKey);
        var seeds = DesktopPacket.ProtectedVideoPackets(3, 1, 1, 64, 64, true, frame).Select(packet => packet.Encode()).ToList();
        seeds.Add(new DesktopPacket { Kind = DesktopPacketKind.Hello, Payload = DesktopHandshake.Hello(rotating, DesktopHandshake.Nonce()) }.Encode());
        seeds.Add(new DesktopPacket { Kind = DesktopPacketKind.Present, Payload = DesktopProbeMessage.Reply(rotating, "display") }.Encode());
        seeds.Add(new DesktopPacket { Kind = DesktopPacketKind.Probe, Payload = DesktopProbeMessage.Request(rotating, publicKey) }.Encode());
        seeds.Add(DesktopGuard.Protect(new DesktopPacket { Kind = DesktopPacketKind.Keepalive, Session = 3 }, key).Encode());
        var unit = VideoPayload.Pack(new[] { new byte[] { 0, 0, 0, 1, 0x40, 1, 2 } }, new byte[] { 0, 0, 0, 1, 0x26, 1, 9 });
        seeds.Add(unit);

        var assembler = new FrameAssembler();
        var decoded = 0;
        for (var round = 0; round < 60_000; round++)
        {
            var data = Damaged(random, seeds);
            _ = UdpSeal.Open(key, data[..Math.Min(28, data.Length)], data);
            _ = DesktopHandshake.ReadHello(data, out _, out _);
            _ = DesktopProbeMessage.Answer(data);
            _ = VideoPayload.Unpack(data);
            if (DesktopPacket.Decode(data) is not { } packet)
            {
                continue;
            }

            decoded++;
            _ = DesktopGuard.Reveal(packet, key);
            _ = DesktopHandshake.ReadHello(packet.Payload, out _, out _);
            _ = DesktopProbeMessage.Answer(packet.Payload);
            if (assembler.Ingest(packet) is { } whole)
            {
                Assert.True(whole.Payload.Length <= packet.FragmentCount * DesktopPacket.MaxDatagram);
            }
        }

        Assert.True(decoded > 1000, "the damaged packets reach the readers behind the header");
    }
}
