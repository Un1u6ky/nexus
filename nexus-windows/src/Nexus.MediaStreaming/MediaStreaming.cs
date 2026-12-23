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

/// Plays the sound a phone sends, through this PC's current speakers. `PhoneSoundBuffer` keeps a reserve
/// that follows how evenly the phone sends, so the sound neither clicks nor falls behind.
public sealed class PhoneSoundPlayer : IDisposable
{
    readonly object gate = new();
    PhoneSoundBuffer? buffer;
    float[] scratch = Array.Empty<float>();
    float[] incoming = Array.Empty<float>();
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

        lock (gate)
        {
            buffer = new PhoneSoundBuffer((int)sampleRate, channels);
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
        var count = pcm.Length / 2;
        if (count == 0)
        {
            return;
        }

        lock (gate)
        {
            if (buffer is null)
            {
                return;
            }

            if (incoming.Length < count)
            {
                incoming = new float[count];
            }

            for (var index = 0; index < count; index++)
            {
                incoming[index] = (short)(pcm[index * 2] | (pcm[index * 2 + 1] << 8)) / 32768f;
            }

            buffer.Push(incoming.AsSpan(0, count));
        }
    }

    public void Stop()
    {
        Interlocked.Increment(ref ticket);
        lock (gate)
        {
            buffer = null;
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

        var count = samples * channels;
        var bytes = count * 4;
        using var frame = new AudioFrame((uint)bytes);
        using (var locked = frame.LockBuffer(AudioBufferAccessMode.Write))
        using (var reference = locked.CreateReference())
        {
            // A plain cast to a [ComImport] interface throws on .NET with C#/WinRT, and AudioGraph swallows the
            // exception, so the speakers got silence. As<T>() asks the object for the interface.
            reference.As<IMemoryBufferByteAccess>().GetBuffer(out var data, out _);
            lock (gate)
            {
                if (scratch.Length < count)
                {
                    scratch = new float[count];
                }

                var span = scratch.AsSpan(0, count);
                if (buffer is null)
                {
                    span.Clear();
                }
                else
                {
                    buffer.Read(span);
                }

                Marshal.Copy(scratch, 0, data, count);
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

/// When to mute this PC and when to bring its mute state back, around the stream that plays its sound on a phone.
public static class StreamMute
{
    public enum Step
    {
        None,
        Mute,
        Restore,
    }

    /// `remembered` is the mute state saved when Nexus muted the PC, null when Nexus has not muted it.
    public static Step Next(bool playing, bool enabled, bool? remembered)
    {
        if (playing && enabled && remembered is null)
        {
            return Step.Mute;
        }

        return remembered is not null && !(playing && enabled) ? Step.Restore : Step.None;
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
    bool webMute;
    /// True once the capture runs, so the switch can mute and unmute a stream that already plays.
    bool capturing;
    bool starting;
    readonly object webGate = new();
    Action<ulong, byte[], int>? webSend;
    Action<string>? webFailed;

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

        capture.OnSamples = (time, data, length) =>
        {
            if (Playing is not null)
            {
                SendSamples?.Invoke(time, data, length);
            }
            Action<ulong, byte[], int>? web;
            lock (webGate)
            {
                web = webSend;
            }
            web?.Invoke(time, data, length);
        };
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

            ApplyMute();
            Changed?.Invoke();
        }
    }

    /// Mutes this PC while its sound plays on the phone or a browser listening to it, and brings the earlier
    /// state back when the switch goes off or the stream ends. The switch works on a running stream.
    void ApplyMute()
    {
        bool listening;
        bool browserMute;
        lock (webGate)
        {
            listening = webSend is not null;
            browserMute = webMute;
        }
        var wantsMute = (Playing is not null && muteHere) || (listening && browserMute);
        switch (StreamMute.Next(capturing && wantsMute, true, wasMuted))
        {
            case StreamMute.Step.Mute:
                wasMuted = SystemVolume.Muted;
                SystemVolume.SetMuted(true);
                break;
            case StreamMute.Step.Restore:
                SystemVolume.SetMuted(wasMuted == true);
                wasMuted = null;
                break;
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
        if (capturing)
        {
            ApplyMute();
            Changed?.Invoke();
            return;
        }
        await StartCaptureAsync();
    }

    /// Adds a browser as a listener to this PC's sound capture, sharing it with a phone stream when one runs.
    public void StartWebSound(Action<ulong, byte[], int> send, Action<string> failed)
    {
        lock (webGate)
        {
            webSend = send;
            webFailed = failed;
            webMute = false;
        }
        if (capturing || starting)
        {
            ApplyMute();
            return;
        }
        _ = StartCaptureAsync();
    }

    /// Mutes this PC while a browser listens to its sound, when the browser's switch is on.
    public void SetWebMute(bool on)
    {
        lock (webGate)
        {
            webMute = on;
        }
        ApplyMute();
    }

    /// Removes the browser listener; the capture stays for a phone and stops otherwise.
    public void StopWebSound()
    {
        lock (webGate)
        {
            webSend = null;
            webFailed = null;
            webMute = false;
        }
        if (Playing is null)
        {
            starting = false;
            if (capturing || capture.ExcludesNexus || capture.OnSamples is not null)
            {
                capture.Stop();
            }
            capturing = false;
        }
        ApplyMute();
        if (Playing is null)
        {
            Changed?.Invoke();
        }
    }

    async Task StartCaptureAsync()
    {
        if (capturing || starting)
        {
            return;
        }
        starting = true;
        try
        {
            await capture.StartAsync();
            capturing = true;
            Status = capture.ExcludesNexus ? null : "This Windows sends all of its sound, Nexus's own sounds too.";
            ApplyMute();
        }
        catch (Exception)
        {
            starting = false;
            capturing = false;
            if (Playing is not null)
            {
                Close?.Invoke();
                Playing = null;
                Status = "Windows did not start sound capture.";
                ApplyMute();
            }
            Action<string>? failed;
            lock (webGate)
            {
                failed = webFailed;
                webSend = null;
                webFailed = null;
                webMute = false;
            }
            ApplyMute();
            failed?.Invoke("Windows did not start sound capture.");
        }
        finally
        {
            starting = false;
        }
        Changed?.Invoke();
    }

    public void Stop()
    {
        Close?.Invoke();
        var hadPhone = Playing is not null;
        Playing = null;
        Status = null;
        bool webActive;
        lock (webGate)
        {
            webActive = webSend is not null;
        }
        if (!webActive)
        {
            capture.Stop();
            capturing = false;
            starting = false;
        }
        if (hadPhone)
        {
            ApplyMute();
        }
        Changed?.Invoke();
    }

    /// The capture ended unexpectedly, here or on the phone, or failed.
    public void Ended(string? reason)
    {
        capture.Stop();
        capturing = false;
        starting = false;
        if (Playing is not null)
        {
            Playing = null;
            ApplyMute();
            if (reason is not null && reason != "stop")
            {
                Status = reason;
            }
        }
        Action<string>? failed;
        lock (webGate)
        {
            failed = webFailed;
            webSend = null;
            webFailed = null;
            webMute = false;
        }
        ApplyMute();
        failed?.Invoke(reason ?? "stop");
        Changed?.Invoke();
    }

    /// A phone started sending its sound to this PC.
    public async void PhoneOpened(uint sampleRate, uint channels, string from)
    {
        if (Playing is not null)
        {
            capture.Stop();
            Ended("The other device started sending its own sound.");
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
