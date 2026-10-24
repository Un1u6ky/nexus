using Nexus.FindDevice;
using Xunit;

namespace Nexus.FindDevice.Tests;

public class FindDeviceTests
{
    [Fact]
    public void TheFindSoundLastsTwentySecondsWithSilentGaps()
    {
        var samples = FindTone.Pcm();
        Assert.Equal(48_000 * 20, samples.Length);
        Assert.NotEqual(0, samples[48_000 / 100]);
        Assert.InRange(samples[48_000 / 100], short.MinValue, short.MaxValue);
        Assert.Equal(0, samples[48_000 * 4 / 10]);

        var wav = FindTone.Wave();
        Assert.Equal(44 + samples.Length * 2, wav.Length);
        Assert.Equal((byte)'R', wav[0]);
        Assert.Equal((byte)'I', wav[1]);
        Assert.Equal((byte)'F', wav[2]);
        Assert.Equal((byte)'F', wav[3]);
        Assert.Equal((byte)'W', wav[8]);
        Assert.Equal((byte)'A', wav[9]);
        Assert.Equal((byte)'V', wav[10]);
        Assert.Equal((byte)'E', wav[11]);
    }
}
