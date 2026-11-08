using Nexus.MediaStreaming;
using Xunit;

namespace Nexus.MediaStreaming.Tests;

public class MediaStreamingTests
{
    [Fact]
    public void SamplesAreClippedAndScaled()
    {
        Assert.Equal(32767, PcmPack.Int16(2f));
        Assert.Equal(-32767, PcmPack.Int16(-2f));
        Assert.Equal(0, PcmPack.Int16(0f));
    }

    [Fact]
    public void ChannelsAreInterleavedLittleEndian()
    {
        var data = PcmPack.Interleave(new[] { new[] { 1f, 0f }, new[] { -1f, 0f } });
        Assert.Equal(8, data.Length);
        Assert.Equal(32767, (short)(data[0] | (data[1] << 8)));
        Assert.Equal(-32767, (short)(data[2] | (data[3] << 8)));
    }

    [Fact]
    public void PlanesComeBack()
    {
        var planes = PcmPack.Planes(PcmPack.Interleave(new[] { new[] { 0.5f }, new[] { -0.5f } }), 2);
        Assert.Equal(2, planes.Length);
        Assert.InRange(planes[0][0], 0.49f, 0.51f);
        Assert.InRange(planes[1][0], -0.51f, -0.49f);
    }

    [Fact]
    public void PhoneSoundBecomesFloatForAudioGraph()
    {
        var data = PcmPack.Float32(PcmPack.Interleave(new[] { new[] { 0.5f }, new[] { -1f } }));
        Assert.Equal(8, data.Length);
        Assert.InRange(BitConverter.ToSingle(data, 0), 0.49f, 0.51f);
        Assert.InRange(BitConverter.ToSingle(data, 4), -1.01f, -0.99f);
    }

    [Fact]
    public void StreamIsFortyEightKilohertzStereo()
    {
        Assert.Equal(48_000u, SystemSoundCapture.SampleRate);
        Assert.Equal((ushort)2, SystemSoundCapture.Channels);
    }
}
