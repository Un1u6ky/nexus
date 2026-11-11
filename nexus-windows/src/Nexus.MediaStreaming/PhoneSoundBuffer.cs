namespace Nexus.MediaStreaming;

/// Holds the sound a phone sends until the speakers ask for it, as interleaved float frames.
///
/// A phone does not send evenly: an iPhone's screen broadcast hands its sound over in bursts, and the phone's
/// clock is not this PC's clock. So the buffer waits for a reserve before it plays, grows the reserve when the
/// sound ran dry and came straight back, and shrinks it again by what stayed unused. When the reserve
/// drifts away from its target, the sound plays up to 2 % faster or slower instead of being cut. Where it does
/// run dry, the end fades out and the next start fades in, so there is no click.
public sealed class PhoneSoundBuffer
{
    public const double StartReserve = 0.2;
    public const double SmallestReserve = 0.12;
    public const double LargestReserve = 0.8;
    /// More than the reserve plus this much is old sound: it is dropped down to the reserve.
    public const double DropAbove = 1.0;
    const double Fade = 0.005;
    const double Faster = 1.02;
    const double Slower = 0.985;

    readonly int channels;
    readonly int rate;
    readonly float[] ring;
    readonly int capacity;
    int head;
    int count;
    double phase;
    double speed = 1;
    bool playing;
    int fadeIn;
    long clock;
    long dryAt = long.MinValue;
    long calm;
    /// The least sound that waited since the reserve was last looked at.
    int low = int.MaxValue;
    /// The reserve is back at its target: the speed returns to 1 on the next whole frame.
    bool settle;

    public PhoneSoundBuffer(int sampleRate, int channelCount)
    {
        rate = Math.Max(1, sampleRate);
        channels = Math.Max(1, channelCount);
        capacity = rate * 4;
        ring = new float[capacity * channels];
        Reserve = StartReserve;
    }

    /// The reserve the buffer keeps now, in seconds.
    public double Reserve { get; private set; }
    /// The sound waiting to be played, in seconds.
    public double Queued => (double)count / rate;
    /// How many times the sound ran dry.
    public int Gaps { get; private set; }
    public bool Playing => playing;

    int FadeFrames => Math.Max(1, (int)(rate * Fade));

    /// Adds interleaved float frames from the phone.
    public void Push(ReadOnlySpan<float> samples)
    {
        var frames = samples.Length / channels;
        if (frames > capacity)
        {
            samples = samples[((frames - capacity) * channels)..];
            frames = capacity;
        }

        if (count + frames > capacity)
        {
            Skip(count + frames - capacity);
            fadeIn = FadeFrames;
        }

        var at = (head + count) % capacity;
        var first = Math.Min(frames, capacity - at);
        samples[..(first * channels)].CopyTo(ring.AsSpan(at * channels));
        samples[(first * channels)..(frames * channels)].CopyTo(ring);
        count += frames;

        // The phone stalled and then sent everything at once: the oldest sound goes, the newest plays.
        if (count > (Reserve + DropAbove) * rate)
        {
            Skip(count - (int)(Reserve * rate));
            fadeIn = FadeFrames;
        }
    }

    /// Fills `output` with interleaved float frames for the speakers. Silence where there is no sound.
    public void Read(Span<float> output)
    {
        var frames = output.Length / channels;
        var written = 0;
        if (!playing)
        {
            if (count < Reserve * rate)
            {
                output.Clear();
                clock += frames;
                return;
            }

            // The sound ran dry and came back within a second: that was the network, not a pause in the
            // music, so the reserve was too small.
            if (dryAt != long.MinValue && clock - dryAt < rate)
            {
                Reserve = Math.Min(LargestReserve, Reserve * 1.5);
            }

            playing = true;
            fadeIn = FadeFrames;
            phase = 0;
            speed = 1;
            calm = 0;
            low = int.MaxValue;
        }

        Steer();
        // Frames the ring must still hold after this call for the last one to be interpolated.
        var needed = (int)Math.Ceiling(frames * speed + phase) + 1;
        var drying = count < needed;
        var playable = drying ? Math.Max(0, (int)((count - 1 - phase) / speed)) : frames;
        var fadeOutFrom = drying ? Math.Max(0, playable - FadeFrames) : int.MaxValue;
        for (; written < playable; written++)
        {
            var gain = 1f;
            if (fadeIn > 0)
            {
                gain = 1f - (float)fadeIn / FadeFrames;
                fadeIn--;
            }

            if (written >= fadeOutFrom)
            {
                gain *= (float)(playable - written) / (playable - fadeOutFrom + 1);
            }

            var a = head * channels;
            var b = (head + 1) % capacity * channels;
            var mix = (float)phase;
            for (var channel = 0; channel < channels; channel++)
            {
                var value = mix == 0 ? ring[a + channel] : ring[a + channel] + (ring[b + channel] - ring[a + channel]) * mix;
                output[written * channels + channel] = value * gain;
            }

            phase += speed;
            while (phase >= 1)
            {
                phase -= 1;
                head = (head + 1) % capacity;
                count--;
                if (speed != 1 && settle && phase < 0.03)
                {
                    // Back at the reserve: return to plain copying on a whole frame.
                    speed = 1;
                    phase = 0;
                    settle = false;
                }
            }
        }

        if (drying)
        {
            output[(written * channels)..].Clear();
            Skip(count);
            playing = false;
            phase = 0;
            Gaps++;
            dryAt = clock + written;
        }
        else
        {
            calm += frames;
            low = Math.Min(low, count);
            if (calm > rate * 20L)
            {
                // Twenty seconds without a gap. What was never used of the reserve in that time is not
                // needed: half of it goes, so the sound stays close to the phone. A phone that sends in
                // bursts uses its whole reserve and keeps it.
                var spare = (double)low / rate;
                if (spare > 0.06)
                {
                    Reserve = Math.Max(SmallestReserve, Reserve - spare / 2);
                }

                calm = 0;
                low = int.MaxValue;
            }
        }

        clock += frames;
    }

    /// Plays a little faster while too much waits and a little slower while too little does.
    void Steer()
    {
        var target = Reserve * rate;
        if (speed == 1)
        {
            if (count > target * 1.6)
            {
                speed = Faster;
                settle = false;
            }
            else if (count < target * 0.5)
            {
                speed = Slower;
                settle = false;
            }
        }
        else if ((speed > 1 && count <= target * 1.1) || (speed < 1 && count >= target * 0.9))
        {
            settle = true;
        }
    }

    void Skip(int frames)
    {
        frames = Math.Clamp(frames, 0, count);
        head = (head + frames) % capacity;
        count -= frames;
        phase = 0;
    }

    public void Clear()
    {
        head = 0;
        count = 0;
        phase = 0;
        speed = 1;
        settle = false;
        playing = false;
        fadeIn = 0;
        dryAt = long.MinValue;
        calm = 0;
        low = int.MaxValue;
        Reserve = StartReserve;
    }
}
