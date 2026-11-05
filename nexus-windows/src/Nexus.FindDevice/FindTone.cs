using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage.Streams;

namespace Nexus.FindDevice;

/// <summary>The same 20 second burst the Mac and iPhone play. It stops when Nexus exits.</summary>
public static class FindTone
{
    static MediaPlayer? player;

    /// True while the burst plays on this PC.
    public static bool Playing => player is not null;

    /// Raised when the burst starts or stops, also when it ends by itself. It can come on any thread.
    public static event Action? Changed;

    public static void Play()
    {
        Stop();
        var wav = Wave();
        var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(wav);
            writer.StoreAsync().AsTask().GetAwaiter().GetResult();
        }

        stream.Seek(0);
        var next = new MediaPlayer { AutoPlay = false };
        next.Source = MediaSource.CreateFromStream(stream, "audio/wav");
        next.MediaEnded += (source, _) =>
        {
            if (ReferenceEquals(player, source))
            {
                Stop();
            }
        };
        next.Play();
        player = next;
        Changed?.Invoke();
    }

    public static void Stop()
    {
        if (player is null)
        {
            return;
        }

        var stopping = player;
        player = null;
        stopping.Pause();
        stopping.Source = null;
        stopping.Dispose();
        Changed?.Invoke();
    }

    internal static short[] Pcm()
    {
        const int rate = 48_000;
        const int seconds = 20;
        var pcm = new short[rate * seconds];
        for (var index = 0; index < pcm.Length; index++)
        {
            var time = index / (double)rate;
            var cycle = time % 0.6;
            float sample = 0;
            if (cycle < 0.22)
            {
                var low = Math.Sin(2 * Math.PI * 880 * time);
                var high = Math.Sin(2 * Math.PI * 3520 * time);
                sample = (float)(low * 0.62 + high * 0.33);
            }

            pcm[index] = (short)Math.Clamp((int)(sample * short.MaxValue), short.MinValue, short.MaxValue);
        }

        return pcm;
    }

    internal static byte[] Wave()
    {
        var pcm = Pcm();
        var wav = new byte[44 + pcm.Length * 2];
        WriteHeader(wav, pcm.Length);
        for (var index = 0; index < pcm.Length; index++)
        {
            var value = pcm[index];
            wav[44 + index * 2] = (byte)value;
            wav[45 + index * 2] = (byte)(value >> 8);
        }

        return wav;
    }

    static void WriteHeader(byte[] wav, int frames)
    {
        var data = frames * 2;
        wav[0] = (byte)'R';
        wav[1] = (byte)'I';
        wav[2] = (byte)'F';
        wav[3] = (byte)'F';
        Write32(wav, 4, 36 + data);
        wav[8] = (byte)'W';
        wav[9] = (byte)'A';
        wav[10] = (byte)'V';
        wav[11] = (byte)'E';
        wav[12] = (byte)'f';
        wav[13] = (byte)'m';
        wav[14] = (byte)'t';
        wav[15] = (byte)' ';
        Write32(wav, 16, 16);
        wav[20] = 1;
        wav[22] = 1;
        Write32(wav, 24, 48_000);
        Write32(wav, 28, 48_000 * 2);
        wav[32] = 2;
        wav[34] = 16;
        wav[36] = (byte)'d';
        wav[37] = (byte)'a';
        wav[38] = (byte)'t';
        wav[39] = (byte)'a';
        Write32(wav, 40, data);
    }

    static void Write32(byte[] wav, int offset, int value)
    {
        wav[offset] = (byte)value;
        wav[offset + 1] = (byte)(value >> 8);
        wav[offset + 2] = (byte)(value >> 16);
        wav[offset + 3] = (byte)(value >> 24);
    }
}
