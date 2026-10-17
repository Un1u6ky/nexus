namespace Nexus.RemoteAudio;

public static class MicrophoneLevel
{
    public static double Measure(ReadOnlySpan<byte> pcm)
    {
        var count = pcm.Length / 2;
        if (count == 0)
        {
            return 0;
        }

        double sum = 0;
        for (var index = 0; index < count; index++)
        {
            var sample = (short)(pcm[index * 2] | (pcm[index * 2 + 1] << 8));
            var unit = sample / 32768.0;
            sum += unit * unit;
        }

        return Math.Min(1, Math.Sqrt(sum / count) * 4);
    }
}
