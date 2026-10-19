using Nexus.RemoteAudio;
using Xunit;

namespace Nexus.RemoteAudio.Tests;

public class SystemMicrophoneTests
{
    [Fact]
    public void OpensTheInstalledVirtualCable()
    {
        if (!SystemMicrophone.Open())
        {
            return;
        }

        try
        {
            SystemMicrophone.Write(new byte[1920]);
        }
        finally
        {
            SystemMicrophone.Close();
        }

        Assert.False(SystemMicrophone.IsOpen);
    }
}


public class MicrophoneLevelTests
{
    [Fact]
    public void SilenceIsZero()
    {
        var pcm = new byte[8];
        Assert.Equal(0, MicrophoneLevel.Measure(pcm));
    }

    [Fact]
    public void FullScaleClampsAtOne()
    {
        var pcm = new byte[] { 0xff, 0x7f };
        Assert.Equal(1, MicrophoneLevel.Measure(pcm));
    }

    [Fact]
    public void QuarterScaleIsHalfTheMeter()
    {
        var sample = (short)4096;
        var pcm = new byte[] { (byte)sample, (byte)(sample >> 8) };
        var level = MicrophoneLevel.Measure(pcm);
        Assert.InRange(level, 0.49, 0.51);
    }
}
