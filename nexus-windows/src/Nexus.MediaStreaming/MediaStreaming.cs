using System.Runtime.InteropServices;
using Nexus.DeviceControl;
using Windows.Media;
using Windows.Media.Audio;
using Windows.Media.MediaProperties;
using Windows.Media.Render;
using WinRT;

namespace Nexus.MediaStreaming;

/// Turns float samples into the Int16 interleaved PCM the stream carries, and back.
public static class PcmPack
{
    public static short Int16(float value) => (short)Math.Round(Math.Clamp(value, -1f, 1f) * 32767);

    /// Interleaves planar channels: L R L R …, little-endian.
    public static byte[] Interleave(IReadOnlyList<float[]> channels)
    {
        if (channels.Count == 0 || channels[0].Length == 0)
        {
            return Array.Empty<byte>();
        }

        var frames = channels[0].Length;
        var data = new byte[frames * channels.Count * 2];
        for (var frame = 0; frame < frames; frame++)
        {
            for (var index = 0; index < channels.Count; index++)
            {
                var sample = frame < channels[index].Length ? Int16(channels[index][frame]) : (short)0;
                var at = (frame * channels.Count + index) * 2;
                data[at] = (byte)(sample & 0xFF);
                data[at + 1] = (byte)((sample >> 8) & 0xFF);
            }
        }

        return data;
    }

    /// Int16 little-endian interleaved PCM into float planes.
    public static float[][] Planes(byte[] data, int channels)
    {
        if (channels <= 0)
        {
            return Array.Empty<float[]>();
        }

        var frames = data.Length / 2 / channels;
        var planes = Enumerable.Range(0, channels).Select(_ => new float[frames]).ToArray();
        for (var frame = 0; frame < frames; frame++)
        {
            for (var channel = 0; channel < channels; channel++)
            {
                var at = (frame * channels + channel) * 2;
                planes[channel][frame] = (short)(data[at] | (data[at + 1] << 8)) / 32768f;
            }
        }

        return planes;
    }

    /// Int16 little-endian PCM into 32-bit float little-endian PCM, the only sample format AudioGraph takes.
    public static byte[] Float32(byte[] data)
    {
        var count = data.Length / 2;
        var output = new byte[count * 4];
        for (var index = 0; index < count; index++)
        {
            var value = (short)(data[index * 2] | (data[index * 2 + 1] << 8)) / 32768f;
            BitConverter.TryWriteBytes(output.AsSpan(index * 4, 4), value);
        }

        return output;
    }
}

/// Plays the sound a phone sends, through this PC's current speakers. Sound waits a moment before it starts,
/// and older sound is dropped once too much piles up, so it stays close to the phone.
public sealed class PhoneSoundPlayer : IDisposable
{
    public static readonly TimeSpan StartAfter = TimeSpan.FromMilliseconds(120);
    public static readonly TimeSpan DropAbove = TimeSpan.FromMilliseconds(450);
    readonly object gate = new();
    readonly Queue<byte[]> queue = new();
    byte[]? current;
    int currentOffset;
    int queuedBytes;
    bool started;
    int bytesPerSecond;
    int channels;
    AudioGraph? graph;
    AudioFrameInputNode? input;
    int ticket;

    public async Task<bool> OpenAsync(uint sampleRate, uint channelCount)
    {
        Stop();
        var mine = Interlocked.Increment(ref ticket);
        channels = (int)Math.Clamp(channelCount, 1, 2);
        // AudioGraph mixes 32-bit float only: a graph or an input node asked for 16-bit PCM does not start.
        // The graph keeps the speakers' own format, and the input node resamples the phone's rate to it.
        bytesPerSecond = (int)sampleRate * channels * 4;
        var encoding = AudioEncodingProperties.CreatePcm(sampleRate, (uint)channels, 32);
        encoding.Subtype = MediaEncodingSubtypes.Float;
        var settings = new AudioGraphSettings(AudioRenderCategory.Media);
        var created = await AudioGraph.CreateAsync(settings);
        if (mine != Volatile.Read(ref ticket) || created.Status != AudioGraphCreationStatus.Success || created.Graph is null)
        {
            created.Graph?.Dispose();
            return false;
        }

        var output = await created.Graph.CreateDeviceOutputNodeAsync();
        if (mine != Volatile.Read(ref ticket) || output.Status != AudioDeviceNodeCreationStatus.Success || output.DeviceOutputNode is null)
        {
            created.Graph.Dispose();
            return false;
        }

        graph = created.Graph;
        input = graph.CreateFrameInputNode(encoding);
        input.AddOutgoingConnection(output.DeviceOutputNode);
        input.QuantumStarted += OnQuantum;
        graph.Start();
        return true;
    }

    public void Push(byte[] pcm)
    {
        if (pcm.Length == 0 || bytesPerSecond == 0)
        {
            return;
        }

        pcm = PcmPack.Float32(pcm);
        lock (gate)
        {
            if (queuedBytes > bytesPerSecond * DropAbove.TotalSeconds)
            {
                queue.Clear();
                current = null;
                queuedBytes = 0;
                started = false;
            }

            queue.Enqueue(pcm);
            queuedBytes += pcm.Length;
            if (!started && queuedBytes >= bytesPerSecond * StartAfter.TotalSeconds)
            {
                started = true;
            }
        }
    }

    public void Stop()
    {
        Interlocked.Increment(ref ticket);
        lock (gate)
        {
            queue.Clear();
            current = null;
            queuedBytes = 0;
            started = false;
        }

        input = null;
        if (graph is not null)
        {
            graph.Stop();
            graph.Dispose();
            graph = null;
        }
    }

    public void Dispose() => Stop();

    void OnQuantum(AudioFrameInputNode sender, FrameInputNodeQuantumStartedEventArgs args)
    {
        var samples = (int)args.RequiredSamples;
        if (samples <= 0)
        {
            return;
        }

        var bytes = samples * channels * 4;
        using var frame = new AudioFrame((uint)bytes);
        using (var buffer = frame.LockBuffer(AudioBufferAccessMode.Write))
        using (var reference = buffer.CreateReference())
        {
            // A plain cast to a [ComImport] interface throws on .NET with C#/WinRT, and AudioGraph swallows the
            // exception, so the speakers got silence. As<T>() asks the object for the interface.
            reference.As<IMemoryBufferByteAccess>().GetBuffer(out var data, out _);
            var written = 0;
            lock (gate)
            {
                while (started && written < bytes)
                {
                    if (current is null || currentOffset >= current.Length)
                    {
                        if (!queue.TryDequeue(out current))
                        {
                            started = false;
                            break;
                        }

                        currentOffset = 0;
                    }

                    var take = Math.Min(bytes - written, current.Length - currentOffset);
                    Marshal.Copy(current, currentOffset, data + written, take);
                    currentOffset += take;
                    written += take;
                    queuedBytes -= take;
                }
            }

            for (var index = written; index < bytes; index++)
            {
                Marshal.WriteByte(data, index, 0);
            }
        }

        sender.AddFrame(frame);
    }

    [ComImport]
    [Guid("5B0D3235-4DBA-4D44-865E-8F1D0E4FD04D")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMemoryBufferByteAccess
    {
        void GetBuffer(out IntPtr buffer, out uint capacity);
    }
}

/// The Sound on phone page: this PC's sound on a phone, and a phone's sound on this PC. One stream at a time.
public sealed class MediaStreamingModel : IDisposable
{
    readonly SystemSoundCapture capture = new();
    readonly PhoneSoundPlayer phoneSound = new();
    readonly string settingsFile;
    bool? wasMuted;
    bool muteHere;

    public MediaStreamingModel(string? dataDirectory = null)
    {
        settingsFile = Path.Combine(dataDirectory ?? Path.GetTempPath(), "sound-on-phone.txt");
        try
        {
            muteHere = File.Exists(settingsFile) && File.ReadAllText(settingsFile).Trim() == "mute";
        }
        catch (Exception)
        {
        }

        capture.OnSamples = (time, data, length) => SendSamples?.Invoke(time, data, length);
        capture.OnStop = reason => Post(() => Ended(reason));
    }

    public Guid? Phone { get; set; }
    /// The phone this PC's sound plays on now.
    public Guid? Playing { get; private set; }
    public string? Status { get; private set; }
    /// The phone whose sound plays on this PC now, by name.
    public string? Hearing { get; private set; }
    public string? HearingStatus { get; private set; }
    public event Action? Changed;

    /// Opens the stream to a phone and gives back whether it started.
    public Func<Guid, bool>? Open { get; set; }
    public Action<ulong, byte[], int>? SendSamples { get; set; }
    public Action? Close { get; set; }
    /// Runs an action on the page's thread. The app fills it in.
    public Action<Action> Post { get; set; } = action => action();

    public bool MuteHere
    {
        get => muteHere;
        set
        {
            muteHere = value;
            try
            {
                File.WriteAllText(settingsFile, value ? "mute" : "play");
            }
            catch (Exception)
            {
            }

            Changed?.Invoke();
        }
    }

    public async void Start(Guid phone)
    {
        if (Playing is not null || Open?.Invoke(phone) != true)
        {
            return;
        }

        if (Hearing is not null)
        {
            phoneSound.Stop();
            Hearing = null;
        }

        Playing = phone;
        Status = "Starting…";
        Changed?.Invoke();
        try
        {
            await capture.StartAsync();
            Status = capture.ExcludesNexus ? null : "This Windows sends all of its sound, Nexus's own sounds too.";
            if (MuteHere)
            {
                wasMuted = SystemVolume.Muted;
                SystemVolume.SetMuted(true);
            }
        }
        catch (Exception)
        {
            Close?.Invoke();
            Ended("Windows did not start sound capture.");
        }

        Changed?.Invoke();
    }

    public void Stop()
    {
        capture.Stop();
        Close?.Invoke();
        Ended(null);
    }

    /// The stream ended, here or on the phone.
    public void Ended(string? reason)
    {
        if (Playing is null)
        {
            return;
        }

        capture.Stop();
        Playing = null;
        if (wasMuted is bool muted)
        {
            SystemVolume.SetMuted(muted);
            wasMuted = null;
        }

        if (reason is not null && reason != "stop")
        {
            Status = reason;
        }

        Changed?.Invoke();
    }

    /// A phone started sending its sound to this PC.
    public async void PhoneOpened(uint sampleRate, uint channels, string from)
    {
        if (Playing is not null)
        {
            capture.Stop();
            Ended("The phone started sending its own sound.");
        }

        Hearing = from;
        HearingStatus = null;
        Changed?.Invoke();
        if (!await phoneSound.OpenAsync(sampleRate, channels))
        {
            Hearing = null;
            HearingStatus = "Windows did not start the sound.";
            Changed?.Invoke();
        }
    }

    public void PhoneSamples(byte[] data) => phoneSound.Push(data);

    public void PhoneStopped(string? reason)
    {
        phoneSound.Stop();
        Hearing = null;
        if (!string.IsNullOrEmpty(reason) && reason != "stop")
        {
            HearingStatus = reason;
        }

        Changed?.Invoke();
    }

    /// Ends the phone's sound from this side. The broadcast on the phone stops with it.
    public void StopHearing()
    {
        Close?.Invoke();
        PhoneStopped(null);
    }

    public void Dispose()
    {
        capture.Dispose();
        phoneSound.Dispose();
        if (wasMuted is bool muted)
        {
            SystemVolume.SetMuted(muted);
        }
    }
}
