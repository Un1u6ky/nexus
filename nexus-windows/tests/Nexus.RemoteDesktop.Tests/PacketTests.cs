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
}
