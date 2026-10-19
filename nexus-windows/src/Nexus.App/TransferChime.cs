using System.Runtime.InteropServices;

namespace Nexus.App;

static class TransferChime
{
    const int Memory = 0x0004;
    const int NoDefault = 0x0002;
    static readonly Queue<byte[]> waiting = new();
    static int busy;
    static readonly Dictionary<int, long> last = new();
    static byte[]? held;

    public static void Sending() => Play(0);
    public static void Sent() => Play(1);
    public static void Receiving() => Play(2);
    public static void Received() => Play(3);

    static void Play(int cue)
    {
        var now = Environment.TickCount64;
        if (last.TryGetValue(cue, out var previous) && now - previous < 350)
        {
            return;
        }

        last[cue] = now;
        var wav = Wav(cue);
        lock (waiting)
        {
            waiting.Enqueue(wav);
            if (busy == 1)
            {
                return;
            }

            busy = 1;
        }

        Task.Run(Drain);
    }

    static void Drain()
    {
        while (true)
        {
            byte[]? next;
            lock (waiting)
            {
                if (!waiting.TryDequeue(out next))
                {
                    busy = 0;
                    return;
                }
            }

            if (next is null)
            {
                continue;
            }

            held = next;
            PlaySound(held, IntPtr.Zero, Memory | NoDefault);
        }
    }

    [DllImport("winmm.dll", ExactSpelling = true)]
    static extern bool PlaySound(byte[] sound, IntPtr module, int flags);

    static byte[] Wav(int cue)
    {
        const int rate = 48_000;
        var samples = Tones(cue, rate);
        var data = new byte[44 + samples.Length * 2];
        Write(data, 0, "RIFF"u8);
        Write(data, 4, 36 + samples.Length * 2);
        Write(data, 8, "WAVE"u8);
        Write(data, 12, "fmt "u8);
        Write(data, 16, 16);
        Write(data, 20, (short)1);
        Write(data, 22, (short)1);
        Write(data, 24, rate);
        Write(data, 28, rate * 2);
        Write(data, 32, (short)2);
        Write(data, 34, (short)16);
        Write(data, 36, "data"u8);
        Write(data, 40, samples.Length * 2);
        for (var i = 0; i < samples.Length; i++)
        {
            var clamped = Math.Clamp(samples[i], -1f, 1f);
            Write(data, 44 + i * 2, (short)(clamped * 32_000));
        }

        return data;
    }

    static float[] Tones(int cue, int rate)
    {
        double hz;
        int taps;
        switch (cue)
        {
            case 1:
                hz = 659;
                taps = 2;
                break;
            case 2:
                hz = 392;
                taps = 1;
                break;
            case 3:
                hz = 330;
                taps = 2;
                break;
            default:
                hz = 523;
                taps = 1;
                break;
        }

        var gap = 0.15;
        var count = (int)((0.24 + gap * Math.Max(taps - 1, 0)) * rate);
        var samples = new float[count];
        var length = (int)(0.24 * rate);
        for (var tap = 0; tap < taps; tap++)
        {
            var begin = (int)(tap * gap * rate);
            var level = tap == 0 ? 0.92f : 0.62f;
            for (var index = 0; index < length; index++)
            {
                var time = index / (double)rate;
                var body = Math.Exp(-time * 16);
                var click = Math.Exp(-time * 46);
                var sample = Math.Sin(2 * Math.PI * hz * time) * body + Math.Sin(2 * Math.PI * hz * 2.5 * time) * click * 0.28;
                var slot = begin + index;
                if (slot < samples.Length)
                {
                    samples[slot] += (float)sample * level;
                }
            }
        }

        return samples;
    }

    static void Write(byte[] data, int offset, ReadOnlySpan<byte> text)
    {
        text.CopyTo(data.AsSpan(offset));
    }

    static void Write(byte[] data, int offset, int value)
    {
        BitConverter.TryWriteBytes(data.AsSpan(offset), value);
    }

    static void Write(byte[] data, int offset, short value)
    {
        BitConverter.TryWriteBytes(data.AsSpan(offset), value);
    }
}
