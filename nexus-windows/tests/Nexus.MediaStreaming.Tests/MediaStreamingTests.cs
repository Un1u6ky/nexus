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

    [Fact]
    public void MuteSwitchWorksOnARunningStream()
    {
        Assert.Equal(StreamMute.Step.Mute, StreamMute.Next(playing: true, enabled: true, remembered: null));
        Assert.Equal(StreamMute.Step.None, StreamMute.Next(playing: true, enabled: true, remembered: false));
        Assert.Equal(StreamMute.Step.Restore, StreamMute.Next(playing: true, enabled: false, remembered: false));
        Assert.Equal(StreamMute.Step.Restore, StreamMute.Next(playing: false, enabled: true, remembered: true));
        Assert.Equal(StreamMute.Step.None, StreamMute.Next(playing: false, enabled: true, remembered: null));
    }

    static float[] Tone(int frames, int channels = 2)
    {
        var data = new float[frames * channels];
        Array.Fill(data, 0.5f);
        return data;
    }

    [Fact]
    public void SoundWaitsForAReserveAndStartsWithoutAClick()
    {
        var buffer = new PhoneSoundBuffer(48_000, 2);
        var output = new float[480 * 2];
        buffer.Push(Tone(4_800));
        buffer.Read(output);
        Assert.All(output, value => Assert.Equal(0f, value));
        buffer.Push(Tone(9_600));
        buffer.Read(output);
        Assert.True(buffer.Playing);
        Assert.Equal(0f, output[0]);
        Assert.InRange(output[^1], 0.49f, 0.51f);
    }

    [Fact]
    public void SoundThatRunsDryFadesOutAndTheReserveGrows()
    {
        var buffer = new PhoneSoundBuffer(48_000, 2);
        var output = new float[480 * 2];
        buffer.Push(Tone(9_600));
        for (var index = 0; index < 19; index++)
        {
            buffer.Read(output);
        }

        Assert.True(buffer.Playing);
        buffer.Read(output);
        buffer.Read(output);
        Assert.False(buffer.Playing);
        Assert.Equal(1, buffer.Gaps);
        Assert.Equal(0f, output[^1]);
        var before = buffer.Reserve;
        buffer.Push(Tone(48_000));
        buffer.Read(output);
        Assert.True(buffer.Playing);
        Assert.True(buffer.Reserve > before, "the sound came back at once, so the gap was the network");
    }

    [Fact]
    public void BurstsLikeAnIphoneBroadcastPlayWithoutGapsOnceTheReserveSettles()
    {
        var buffer = new PhoneSoundBuffer(44_100, 2);
        var output = new float[441 * 2];
        // 0.35 s of sound arrives at once every 0.35 s, the way a screen broadcast hands it over.
        for (var second = 0; second < 30; second++)
        {
            if (second == 10)
            {
                Assert.True(buffer.Gaps <= 4, "the reserve grows within the first bursts");
            }

            var gaps = buffer.Gaps;
            for (var tick = 0; tick < 100; tick++)
            {
                if ((second * 100 + tick) % 35 == 0)
                {
                    buffer.Push(Tone(15_435));
                }

                buffer.Read(output);
            }

            if (second >= 10)
            {
                Assert.Equal(gaps, buffer.Gaps);
            }
        }
    }

    [Fact]
    public void AFasterPhoneClockIsFollowedWithoutDroppingSound()
    {
        var buffer = new PhoneSoundBuffer(48_000, 2);
        var output = new float[480 * 2];
        buffer.Push(Tone(9_600));
        for (var tick = 0; tick < 60_00; tick++)
        {
            // The phone sends 0.5 % more than this PC plays.
            buffer.Push(Tone(tick % 2 == 0 ? 482 : 483));
            buffer.Read(output);
        }

        Assert.Equal(0, buffer.Gaps);
        Assert.InRange(buffer.Queued, 0.05, 0.6);
    }

    [Fact]
    public void AStallThatDeliversOldSoundAtOnceKeepsOnlyTheNewest()
    {
        var buffer = new PhoneSoundBuffer(48_000, 2);
        buffer.Push(Tone(48_000 * 3));
        Assert.InRange(buffer.Queued, PhoneSoundBuffer.StartReserve - 0.01, PhoneSoundBuffer.StartReserve + 0.01);
    }
}
