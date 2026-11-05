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

        var packets = DesktopPacket.ProtectedVideoPackets(7, 8, 80, 64, 64, true, bulky);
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

    [Fact]
    public void TwoMissingPiecesAreRestoredFromBothSparePackets()
    {
        var bulky = new byte[DesktopPacket.ShardSize * 3 + 10];
        for (var index = 0; index < bulky.Length; index++)
        {
            bulky[index] = (byte)(index * 17);
        }

        var packets = DesktopPacket.ProtectedVideoPackets(7, 8, 80, 64, 64, true, bulky);
        var assembler = new FrameAssembler();
        AssembledFrame? restored = null;
        var dropped = 0;
        foreach (var packet in packets)
        {
            if (packet.Kind == DesktopPacketKind.Video && dropped < 2)
            {
                dropped++;
                continue;
            }

            restored = assembler.Ingest(packet) ?? restored;
        }

        Assert.Equal(2, dropped);
        Assert.Equal(bulky, restored?.Payload);
    }

    [Fact]
    public void OneMissingPieceIsRestoredWhenTheFirstSpareIsLost()
    {
        var bulky = new byte[DesktopPacket.ShardSize * 2 + 40];
        for (var index = 0; index < bulky.Length; index++)
        {
            bulky[index] = (byte)(index * 17);
        }

        var packets = DesktopPacket.ProtectedVideoPackets(7, 8, 80, 64, 64, true, bulky);
        var assembler = new FrameAssembler();
        AssembledFrame? restored = null;
        var droppedVideo = false;
        var droppedParity = false;
        foreach (var packet in packets)
        {
            if (packet.Kind == DesktopPacketKind.Video && !droppedVideo)
            {
                droppedVideo = true;
                continue;
            }

            if (packet.Kind == DesktopPacketKind.Parity && !droppedParity)
            {
                droppedParity = true;
                continue;
            }

            restored = assembler.Ingest(packet) ?? restored;
        }

        Assert.Equal(bulky, restored?.Payload);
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

    [Fact]
    public void AFrameStaysInsideTheTailscalePath()
    {
        Assert.Equal(1200, DesktopPacket.MaxDatagram);
        var bulky = new byte[DesktopPacket.ShardSize * 2 + 40];
        var packets = DesktopPacket.ProtectedVideoPackets(1, 9, 1, 16, 16, true, bulky);
        Assert.NotEmpty(packets);
        Assert.All(packets, packet => Assert.True(packet.Encode().Length + DesktopPacket.SealOverhead <= DesktopPacket.MaxDatagram));
        var assembler = new FrameAssembler();
        AssembledFrame? frame = null;
        foreach (var packet in packets)
        {
            frame = assembler.Ingest(packet) ?? frame;
        }

        Assert.Equal(bulky, frame?.Payload);
    }

    [Fact]
    public void ALaterKeyframeDropsFramesThatCameBeforeIt()
    {
        var ready = new List<AssembledFrame>
        {
            Picture(1, keyframe: false),
            Picture(2, keyframe: true),
            Picture(3, keyframe: false),
        };
        DesktopViewer.DropSupersededFrames(ready);
        Assert.Equal(new uint[] { 2, 3 }, ready.Select(frame => frame.Id));
    }

    [Fact]
    public void DeltaFramesStayUntilAKeyframeArrives()
    {
        var ready = new List<AssembledFrame> { Picture(1, keyframe: false), Picture(2, keyframe: false) };
        DesktopViewer.DropSupersededFrames(ready);
        Assert.Equal(2, ready.Count);
    }

    [Fact]
    public void AStillPictureDropsTheVideoBeforeIt()
    {
        var ready = new List<AssembledFrame>
        {
            Picture(1, keyframe: false),
            Picture(2, keyframe: false, picture: true),
        };
        DesktopViewer.DropSupersededFrames(ready);
        Assert.Equal(2u, Assert.Single(ready).Id);
    }

    static AssembledFrame Picture(uint id, bool keyframe, bool picture = false) => new()
    {
        Id = id,
        IsKeyframe = keyframe,
        IsPicture = picture,
        Width = 8,
        Height = 8,
        Timestamp = id,
        Payload = new byte[] { 1 },
    };

    [Fact]
    public void SixtyFramesInOneSecondAreSixtyFps()
    {
        var meter = new FrameRateMeter();
        Assert.Null(meter.Advance(0));
        for (var step = 1; step < 59; step++)
        {
            Assert.Null(meter.Advance(0));
        }

        Assert.Equal(60, meter.Advance(1000));
        Assert.Null(meter.Advance(1500));
        Assert.Equal(2, meter.Advance(2000));
    }

    [Fact]
    public void TheSessionAddressOpensTheDesktop()
    {
        Assert.Equal("100.64.1.8", DesktopTarget.Choose("100.64.1.8", "", true, true));
        Assert.Equal("192.168.1.10", DesktopTarget.Choose("192.168.1.10,100.64.1.8", "100.64.9.9", true, true));
        Assert.Equal("192.168.1.20", DesktopTarget.Choose("", "192.168.1.20", true, true));
        Assert.Null(DesktopTarget.Choose("100.64.1.8", "192.168.1.20", false, true));
        Assert.Null(DesktopTarget.Choose("100.64.1.8", "", true, false));
        Assert.Equal(47623, DesktopTarget.Port);
    }

    [Fact]
    public void AComputerAppearsOnlyWhileItShares()
    {
        var paired = new DesktopComputer { Id = Guid.NewGuid(), Name = "Office", Host = "192.168.1.10", Online = true };
        Assert.Empty(DesktopTarget.Visible(Array.Empty<DesktopPeer>(), new[] { paired }));

        var discovered = new DesktopPeer { Id = paired.Id, Name = "mdns", Host = "100.64.1.8", Port = 47623 };
        var listed = DesktopTarget.Visible(new[] { discovered }, new[] { paired });
        var shown = Assert.Single(listed);
        Assert.Equal("Office", shown.Name);
        Assert.Equal("192.168.1.10", shown.Host);

        var phone = new DesktopComputer { Id = Guid.NewGuid(), Name = "Phone", Host = "192.168.1.11", Online = true, Phone = true };
        var phonePeer = new DesktopPeer { Id = phone.Id, Name = "Phone", Host = "192.168.1.11", Port = 47623 };
        Assert.Empty(DesktopTarget.Visible(new[] { phonePeer }, new[] { phone }));

        var stranger = new DesktopPeer { Id = Guid.NewGuid(), Name = "Stranger", Host = "192.168.1.40", Port = 47623 };
        Assert.Empty(DesktopTarget.Visible(new[] { stranger }, new[] { paired }));
    }

    [Fact]
    public void ALargeFrameLeavesInBatches()
    {
        var pacer = new PacketPacer(1_000_000_000);
        var now = 1_000L;
        for (var index = 0; index < PacketPacer.BatchPackets; index++)
        {
            Assert.Equal(0, pacer.Next(now));
        }

        var wait = pacer.Next(now);
        Assert.Equal(pacer.BatchTicks, wait);
        now += wait;
        for (var index = 1; index < PacketPacer.BatchPackets; index++)
        {
            Assert.Equal(0, pacer.Next(now));
        }

        Assert.Equal(pacer.BatchTicks, pacer.Next(now));
        Assert.Equal(0, pacer.Next(now + 10 * pacer.BatchTicks));
    }

    [Fact]
    public void TheChosenMonitorIsTheOneThatIsShared()
    {
        var main = new DesktopDisplay(0, 0, 1920, 1080, true, "Display 1 · main");
        var side = new DesktopDisplay(1920, 0, 2560, 1440, false, "Display 2");
        DesktopDisplay[] displays = [main, side];
        Assert.Equal(side, DesktopDisplay.Choose(displays, 1));
        Assert.Equal(main, DesktopDisplay.Choose(displays, 9));
        Assert.Equal(main, DesktopDisplay.Choose(displays, -1));
    }

    [Fact]
    public void ResolutionFollowsTheSelectedScreen()
    {
        var fullHD = DesktopResolution.Choices(1920, 1080);
        Assert.Equal(new DesktopResolution(1280, 720, "720p · 1280×720"), fullHD[0]);
        Assert.Equal(1920, fullHD[^1].Width);
        Assert.Equal(1080, fullHD[^1].Height);
        Assert.DoesNotContain(fullHD, size => size.Width == 2560);

        var quadHD = DesktopResolution.Choices(2560, 1440);
        Assert.Equal(2560, quadHD[^1].Width);
        Assert.Equal(1440, quadHD[^1].Height);
        Assert.Contains(quadHD, size => size.Width == 1920 && size.Height == 1080);
        Assert.DoesNotContain(quadHD, size => size.Width == 3840);

        var wide = DesktopResolution.Choices(1920, 1200);
        Assert.Contains(wide, size => size.Width == 1280 && size.Height == 800);
        Assert.Equal(1200, wide[^1].Height);
        Assert.DoesNotContain(wide, size => size.Height == 1080);

        var retina = DesktopResolution.Choices(3024, 1964);
        Assert.Contains(retina, size => size.Width == 1280 && size.Height == 800);
        Assert.Contains(retina, size => size.Width == 1920 && size.Height == 1200);
        Assert.Contains(retina, size => size.Width == 2560 && size.Height == 1600);
        Assert.Equal(3024, retina[^1].Width);
        Assert.Equal(1964, retina[^1].Height);
        Assert.DoesNotContain(retina, size => size.Height == 1080 || size.Height == 1246);

        var fourK = DesktopResolution.Choices(3840, 2160);
        Assert.Contains(fourK, size => size.Width == 3840 && size.Height == 2160);
        Assert.Equal(720, fourK[0].Height);
        Assert.Single(DesktopResolution.Choices(800, 600));
        Assert.Equal(720, DesktopResolution.Choose(fullHD, 1280, 720).Height);
        Assert.Equal(1920, DesktopResolution.Choose(fullHD, 2560, 1440).Width);
    }
}
