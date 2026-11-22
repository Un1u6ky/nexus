using Nexus.SharedPointer;
using Xunit;

namespace Nexus.SharedPointer.Tests;

/// Random and damaged NXSK and NXSE packets, as anyone on the LAN can send them to UDP 47621: no reader throws, and
/// nothing damaged or replayed is taken. The seed is fixed, so a failure repeats.
public class NoiseTests
{
    [Fact]
    public void DamagedPointerPacketsNeverThrow()
    {
        var random = new Random(0x4E585345);
        var sender = Guid.NewGuid();
        var key = Enumerable.Repeat((byte)3, 32).ToArray();
        var nonce = new byte[16];
        random.NextBytes(nonce);
        var seeds = new List<byte[]>
        {
            PointerSeal.Announce(sender, 2560, 1440, nonce),
            new PointerPacket(PointerKind.Move, sender, 10, 20, 100, 100, 0, false, 0).Encode(),
        };
        for (ulong counter = 1; counter <= 4; counter++)
        {
            seeds.Add(PointerSeal.Seal(key, counter, new PointerPacket(PointerKind.Move, sender, (int)counter, 1, 10, 10, 0, false, 0).Encode()));
        }

        var keys = new Dictionary<Guid, byte[]> { [sender] = key };
        var replay = new PointerReplay();
        var taken = 0;
        for (var round = 0; round < 40_000; round++)
        {
            byte[] bytes;
            if (random.Next(8) == 0)
            {
                bytes = new byte[random.Next(200)];
                random.NextBytes(bytes);
            }
            else
            {
                bytes = (byte[])seeds[random.Next(seeds.Count)].Clone();
                for (var flips = random.Next(3); flips > 0 && bytes.Length > 0; flips--)
                {
                    bytes[random.Next(bytes.Length)] = (byte)random.Next(256);
                }

                if (random.Next(4) == 0)
                {
                    bytes = bytes[..random.Next(bytes.Length + 1)];
                }
            }

            _ = PointerSeal.ReadAnnouncement(bytes, out _, out _, out _, out _);
            _ = PointerPacket.TryDecode(bytes, out _);
            if (PointerSeal.TryOpen(keys, bytes, replay, out _))
            {
                taken++;
            }
        }

        Assert.True(taken <= 4, $"a damaged or replayed sealed packet is never taken: {taken}");
    }
}
