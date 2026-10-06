using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

public class PacketTests
{
    [Fact]
    public void NewerCompleteFrameReplacesUnfinishedOne()
    {
        var replaced = new FrameAssembler();
        var first = new DesktopPacket
        {
            Kind = DesktopPacketKind.Video,
            Session = 1,
            FrameId = 1,
            FragmentIndex = 0,
            FragmentCount = 2,
            Width = 10,
            Height = 10,
            Payload = "old"u8.ToArray(),
        };
        Assert.Null(replaced.Ingest(first));
        AssembledFrame? shown = null;
        foreach (var packet in DesktopPacket.VideoPackets(1, 2, 2, 8, 8, false, "new"u8.ToArray()))
        {
            shown = replaced.Ingest(packet) ?? shown;
        }

        Assert.Equal(2u, shown?.Id);
        Assert.Equal("new"u8.ToArray(), shown?.Payload);
    }

    [Fact]
    public void LateFragmentDoesNotBecomeThePicture()
    {
        var replaced = new FrameAssembler();
        replaced.Ingest(new DesktopPacket
        {
            Kind = DesktopPacketKind.Video,
            Session = 1,
            FrameId = 1,
            FragmentIndex = 0,
            FragmentCount = 2,
            Payload = "old"u8.ToArray(),
        });
        foreach (var packet in DesktopPacket.VideoPackets(1, 2, 2, 8, 8, false, "new"u8.ToArray()))
        {
            replaced.Ingest(packet);
        }

        var late = new DesktopPacket
        {
            Kind = DesktopPacketKind.Video,
            Session = 1,
            FrameId = 1,
            FragmentIndex = 1,
            FragmentCount = 2,
            Payload = "late"u8.ToArray(),
        };
        Assert.Null(replaced.Ingest(late));
        Assert.Null(replaced.CurrentFrameId);
    }

    [Fact]
    public void JpegRoundTripKeepsASolidColor()
    {
        var pixels = new byte[16 * 16 * 4];
        for (var index = 0; index < pixels.Length; index += 4)
        {
            pixels[index] = 20;
            pixels[index + 1] = 30;
            pixels[index + 2] = 220;
            pixels[index + 3] = 255;
        }

        var jpeg = JpegFrame.Encode(pixels, 16, 16, 64, 8, 8);
        Assert.NotNull(jpeg);
        Assert.True(JpegFrame.Decode(jpeg!, out var decoded, out var width, out var height));
        Assert.Equal(8, width);
        Assert.Equal(8, height);
        Assert.True(decoded[2] > 180);
        Assert.True(decoded[0] < 80);
    }

    [Fact]
    public void OneMissingPieceIsRestoredFromTheSparePacket()
    {
        var bulky = new byte[DesktopPacket.ShardSize * 2 + 40];
        for (var index = 0; index < bulky.Length; index++)
        {
            bulky[index] = (byte)(index * 17);
        }

        var packets = Protected(7, 8, 80, 64, 64, true, bulky);
        Assert.Contains(packets, packet => packet.Kind == DesktopPacketKind.Parity);
        var assembler = new FrameAssembler();
        AssembledFrame? restored = null;
        var dropped = false;
        foreach (var packet in packets)
        {
            if (packet.Kind == DesktopPacketKind.Video && !dropped)
            {
                dropped = true;
                continue;
            }

            restored = assembler.Ingest(packet) ?? restored;
        }

        Assert.Equal(bulky, restored?.Payload);
    }

    static DesktopPacket[] Protected(uint session, uint frameId, uint timestamp, ushort width, ushort height, bool keyframe, byte[] payload)
    {
        var chunks = Math.Max(1, (payload.Length + DesktopPacket.ShardSize - 1) / DesktopPacket.ShardSize);
        var safeCount = (ushort)Math.Min(chunks, ushort.MaxValue);
        var video = new DesktopPacket[safeCount];
        var flags = keyframe ? DesktopPacket.KeyframeFlag : (ushort)0;
        var offset = 0;
        for (var index = 0; index < safeCount; index++)
        {
            var end = Math.Min(offset + DesktopPacket.ShardSize, payload.Length);
            var slice = offset < payload.Length ? payload[offset..end] : Array.Empty<byte>();
            video[index] = new DesktopPacket
            {
                Kind = DesktopPacketKind.Video,
                Flags = flags,
                Session = session,
                FrameId = frameId,
                FragmentIndex = (ushort)index,
                FragmentCount = safeCount,
                Timestamp = timestamp,
                Width = width,
                Height = height,
                Payload = slice,
            };
            offset = end;
        }

        var packets = new List<DesktopPacket>();
        var indexGroup = 0;
        while (indexGroup < video.Length)
        {
            var end = Math.Min(indexGroup + DesktopPacket.FecGroup, video.Length);
            var group = video[indexGroup..end];
            packets.AddRange(group);
            packets.Add(Parity(group));
            indexGroup = end;
        }

        return packets.ToArray();
    }

    static DesktopPacket Parity(DesktopPacket[] group)
    {
        var first = group[0];
        var xor = Array.Empty<byte>();
        var finalLength = DesktopPacket.ShardSize;
        foreach (var packet in group)
        {
            var bytes = packet.Payload;
            if (packet.FragmentIndex + 1 == packet.FragmentCount)
            {
                finalLength = bytes.Length;
            }

            if (xor.Length < bytes.Length)
            {
                var grown = new byte[bytes.Length];
                xor.CopyTo(grown, 0);
                xor = grown;
            }

            for (var offset = 0; offset < bytes.Length; offset++)
            {
                xor[offset] ^= bytes[offset];
            }
        }

        var spare = new byte[2 + xor.Length];
        spare[0] = (byte)(finalLength >> 8);
        spare[1] = (byte)finalLength;
        xor.CopyTo(spare, 2);
        return new DesktopPacket
        {
            Kind = DesktopPacketKind.Parity,
            Flags = first.Flags,
            Session = first.Session,
            FrameId = first.FrameId,
            FragmentIndex = first.FragmentIndex,
            FragmentCount = first.FragmentCount,
            Timestamp = first.Timestamp,
            Width = first.Width,
            Height = first.Height,
            Payload = spare,
        };
    }

    [Fact]
    public void PictureFlagSurvivesReassembly()
    {
        var jpeg = new byte[] { 0xFF, 0xD8, 0xFF, 0xD9 };
        var assembler = new FrameAssembler();
        AssembledFrame? frame = null;
        foreach (var packet in DesktopPacket.VideoPackets(4, 9, 30, 16, 16, false, jpeg, picture: true))
        {
            frame = assembler.Ingest(packet) ?? frame;
        }

        Assert.NotNull(frame);
        Assert.True(frame!.IsPicture);
        Assert.False(frame.IsKeyframe);
        Assert.Equal(jpeg, frame.Payload);
    }

    [Fact]
    public void VideoPayloadRoundTrip()
    {
        var packed = VideoPayload.Pack(new byte[][] { new byte[] { 1, 2, 3 }, new byte[] { 9 } }, "sample"u8.ToArray());
        var unpacked = VideoPayload.Unpack(packed);
        Assert.NotNull(unpacked);
        Assert.Equal(new byte[][] { new byte[] { 1, 2, 3 }, new byte[] { 9 } }, unpacked.Value.Sets);
        Assert.Equal("sample"u8.ToArray(), unpacked.Value.Sample);
    }

    [Fact]
    public void PointerMapsWindowPointThroughFrameOntoMonitor()
    {
        var point = DesktopPointer.FramePosition(100, 50, 200, 100, 1920, 1080);
        Assert.Equal((ushort)960, point.X);
        Assert.Equal((ushort)540, point.Y);
        var display = DesktopPointer.DisplayPosition(960, 540, 1920, 1080, new DesktopRect(0, 0, 1000, 500));
        Assert.Equal(500, display.X);
        Assert.Equal(250, display.Y);
    }

    [Fact]
    public void StoppedComputerLeavesAndReturnsWhenSharedAgain()
    {
        var table = new DesktopPeerTable();
        var peer = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 1, 1_000));
        Assert.Single(table.Snapshot());

        Assert.True(table.Remove("Mac._nexusrd._udp.local", 2_000));
        Assert.Empty(table.Snapshot());
        Assert.False(table.Upsert("Mac._nexusrd._udp.local", peer, 1_500, 2_100));
        Assert.Empty(table.Snapshot());

        table.Allow("Mac._nexusrd._udp.local");
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 3_000, 3_000));
        Assert.Equal("Mac", Assert.Single(table.Snapshot()).Name);
    }

    [Fact]
    public void UnconfirmedComputerExpires()
    {
        var table = new DesktopPeerTable();
        var peer = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        table.Upsert("Mac._nexusrd._udp.local", peer, 1, 1_000);
        Assert.False(table.Expire(5_000, 8_000));
        table.Touch("Mac._nexusrd._udp.local", 5_000);
        Assert.True(table.Expire(14_000, 8_000));
        Assert.Empty(table.Snapshot());
    }

    [Fact]
    public void FailedRefreshDropsAComputerThatStoppedSharing()
    {
        var table = new DesktopPeerTable();
        var peer = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 1_000, 1_000));
        Assert.False(table.Miss("Mac._nexusrd._udp.local", 500, 2_000));
        Assert.True(table.Miss("Mac._nexusrd._udp.local", 1_500, 2_000));
        Assert.Empty(table.Snapshot());
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 3_000, 3_000));
        Assert.Equal("Mac", Assert.Single(table.Snapshot()).Name);
    }

    [Fact]
    public void SecondFailedCheckRemovesAComputer()
    {
        var table = new DesktopPeerTable();
        var peer = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        table.Upsert("Mac._nexusrd._udp.local", peer, 1, 1_000);
        Assert.False(table.NoteFailure("Mac._nexusrd._udp.local"));
        Assert.Single(table.Snapshot());
        Assert.True(table.NoteFailure("Mac._nexusrd._udp.local"));
        Assert.Empty(table.Snapshot());
    }

    [Fact]
    public void RefreshDropsAComputerThatWasNotSeenAgain()
    {
        var table = new DesktopPeerTable();
        table.Advance();
        var peer = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 1, 1_000, table.Wave));
        table.Advance();
        Assert.True(table.DropStale());
        Assert.Empty(table.Snapshot());
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", peer, 2, 2_000, table.Wave));
        Assert.False(table.DropStale());
        Assert.Single(table.Snapshot());
    }

    [Fact]
    public void RefreshDropsAComputerMissingFromTheNetwork()
    {
        var table = new DesktopPeerTable();
        var mac = new DesktopPeer { Id = Guid.NewGuid(), Name = "Mac", Host = "10.0.0.8", Port = 5000 };
        var other = new DesktopPeer { Id = Guid.NewGuid(), Name = "Other", Host = "10.0.0.9", Port = 5000 };
        table.Upsert("Mac._nexusrd._udp.local", mac, 1, 1_000);
        table.Upsert("Other._nexusrd._udp.local", other, 1, 1_000);

        Assert.True(table.Retain(new[] { "Other._nexusrd._udp.local" }, 2_000));
        Assert.Equal("Other", Assert.Single(table.Snapshot()).Name);
        Assert.True(table.WasRemoved("Mac._nexusrd._udp.local"));
        Assert.False(table.Upsert("Mac._nexusrd._udp.local", mac, 1_500, 2_100));

        table.Allow("Mac._nexusrd._udp.local");
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", mac, 3_000, 3_000));
        Assert.Equal(2, table.Snapshot().Length);

        table.Advance();
        Assert.True(table.Upsert("Mac._nexusrd._udp.local", mac, 3_500, 3_500, table.Wave));
        Assert.True(table.Dismiss(4_000));
        Assert.Equal("Mac", Assert.Single(table.Snapshot()).Name);
        Assert.False(table.Upsert("Other._nexusrd._udp.local", other, 3_500, 4_100));
        table.Allow("Other._nexusrd._udp.local");
        Assert.True(table.Upsert("Other._nexusrd._udp.local", other, 5_000, 5_000));
        Assert.Equal(2, table.Snapshot().Length);
    }
}
