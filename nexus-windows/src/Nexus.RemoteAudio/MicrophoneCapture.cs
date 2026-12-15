using System.Runtime.InteropServices;

namespace Nexus.RemoteAudio;

/// Captures this PC's default microphone as 48 kHz mono Int16 PCM in about 20 ms blocks, for a trusted
/// computer that asked for it. Windows converts the device format when it can; otherwise the capture hands
/// over the device's own format and this class mixes it down and resamples it to 48 kHz here.
public sealed class MicrophoneCapture : IDisposable
{
    public const uint SampleRate = 48_000;
    const uint AutoConvert = 0x8000_0000;
    const uint DefaultQuality = 0x0800_0000;
    const uint Silent = 0x2;
    static readonly Guid AudioClientId = new("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2");
    static readonly Guid CaptureClientId = new("C8ADBD64-E71E-48a0-A4DE-185C395CD317");
    static readonly Guid EnumeratorClass = new("BCDE0395-E52F-467C-8E3D-C4579291692E");

    Thread? thread;
    volatile bool running;

    /// Called on the capture thread with the timestamp in microseconds and one 20 ms PCM block.
    public Action<ulong, byte[], int>? OnSamples { get; set; }
    /// Called when capture stops by itself, with the reason.
    public Action<string>? OnStop { get; set; }

    public Task StartAsync()
    {
        if (running)
        {
            return Task.CompletedTask;
        }

        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        running = true;
        thread = new Thread(() => Run(started)) { IsBackground = true, Name = "Nexus microphone capture", Priority = ThreadPriority.AboveNormal };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
        return started.Task;
    }

    public void Stop()
    {
        running = false;
        thread = null;
    }

    public void Dispose() => Stop();

    void Run(TaskCompletionSource started)
    {
        IAudioClient? client = null;
        IAudioCaptureClient? capture = null;
        try
        {
            var opened = OpenDevice(out client);
            if (client is null || opened is null)
            {
                throw new InvalidOperationException("Windows did not start the microphone.");
            }

            var format = opened.Value;
            var id = CaptureClientId;
            Check(client.GetService(ref id, out var service));
            capture = (IAudioCaptureClient)service;
            Check(client.Start());
            started.TrySetResult();

            var blockAlign = Math.Max(1, (int)format.BlockAlign);
            var raw = new byte[48_000 * blockAlign];
            var pending = new List<byte>(960 * 2 * 2);
            ulong firstStamp = 0;
            var haveStamp = false;
            ulong stamp = 0;
            while (running)
            {
                Thread.Sleep(10);
                while (running && capture.GetNextPacketSize(out var packet) >= 0 && packet > 0)
                {
                    if (capture.GetBuffer(out var data, out var frames, out var flags, out _, out var qpc) < 0)
                    {
                        break;
                    }

                    var count = (int)Math.Min((long)frames * blockAlign, raw.Length);
                    if ((flags & Silent) != 0 || data == IntPtr.Zero)
                    {
                        Array.Clear(raw, 0, count);
                    }
                    else
                    {
                        Marshal.Copy(data, raw, 0, count);
                    }

                    capture.ReleaseBuffer(frames);
                    if (count == 0)
                    {
                        continue;
                    }

                    if (!haveStamp)
                    {
                        firstStamp = qpc / 10;
                        stamp = 0;
                        haveStamp = true;
                    }
                    else
                    {
                        stamp = qpc / 10 >= firstStamp ? qpc / 10 - firstStamp : 0;
                    }

                    var mono = ToMono48k(raw.AsSpan(0, count), format);
                    pending.AddRange(mono);
                    while (pending.Count >= 960 * 2)
                    {
                        var block = pending.GetRange(0, 960 * 2).ToArray();
                        pending.RemoveRange(0, 960 * 2);
                        OnSamples?.Invoke(stamp, block, block.Length);
                    }
                }
            }

            client.Stop();
        }
        catch (Exception)
        {
            if (!started.TrySetException(new InvalidOperationException("Windows did not start the microphone.")) && running)
            {
                OnStop?.Invoke("Windows stopped the microphone.");
            }
        }
        finally
        {
            running = false;
            if (capture is not null)
            {
                Marshal.ReleaseComObject(capture);
            }

            if (client is not null)
            {
                Marshal.ReleaseComObject(client);
            }
        }
    }

    /// The default capture endpoint (communications first), opened at 48 kHz mono by conversion when
    /// Windows allows it, else at the device mix format this class converts itself.
    static WaveFormat? OpenDevice(out IAudioClient? client)
    {
        client = null;
        var type = Type.GetTypeFromCLSID(EnumeratorClass);
        if (type is null || Activator.CreateInstance(type) is not IMMDeviceEnumerator enumerator)
        {
            return null;
        }

        try
        {
            IMMDevice? device = null;
            foreach (var role in new[] { 2, 0 })
            {
                if (enumerator.GetDefaultAudioEndpoint(1, role, out device) >= 0 && device is not null)
                {
                    break;
                }
            }

            if (device is null)
            {
                return null;
            }

            try
            {
                var id = AudioClientId;
                if (device.Activate(ref id, 23, IntPtr.Zero, out var instance) < 0 || instance is not IAudioClient audio)
                {
                    return null;
                }

                var wanted = RequestedFormat();
                if (audio.Initialize(0, AutoConvert | DefaultQuality, 2_000_000, 0, ref wanted, IntPtr.Zero) >= 0)
                {
                    client = audio;
                    return wanted;
                }

                if (audio.GetMixFormat(out var mix) < 0 || mix == IntPtr.Zero)
                {
                    Marshal.ReleaseComObject(audio);
                    return null;
                }

                try
                {
                    var mixFormat = Marshal.PtrToStructure<WaveFormat>(mix);
                    if (audio.Initialize(0, AutoConvert | DefaultQuality, 2_000_000, 0, ref mixFormat, IntPtr.Zero) < 0)
                    {
                        Marshal.ReleaseComObject(audio);
                        return null;
                    }

                    client = audio;
                    return mixFormat;
                }
                finally
                {
                    Marshal.FreeCoTaskMem(mix);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(device);
            }
        }
        finally
        {
            Marshal.ReleaseComObject(enumerator);
        }
    }

    static WaveFormat RequestedFormat() => new()
    {
        Tag = 1,
        Channels = 1,
        SamplesPerSecond = SampleRate,
        AvgBytesPerSecond = SampleRate * 2,
        BlockAlign = 2,
        BitsPerSample = 16,
    };

    /// One packet in the device format to 48 kHz mono Int16. Channels are averaged; the rate is moved
    /// by linear interpolation, which is enough for a voice microphone feed.
    static byte[] ToMono48k(ReadOnlySpan<byte> raw, WaveFormat format)
    {
        var channels = Math.Max(1, (int)format.Channels);
        var bits = (int)format.BitsPerSample;
        var bytesPerSample = Math.Max(1, bits / 8);
        var frames = raw.Length / Math.Max(1, (int)format.BlockAlign);
        if (frames == 0)
        {
            return Array.Empty<byte>();
        }

        var mono = new float[frames];
        for (var frame = 0; frame < frames; frame++)
        {
            float sum = 0;
            for (var channel = 0; channel < channels; channel++)
            {
                var at = (frame * channels + channel) * bytesPerSample;
                if (at + bytesPerSample > raw.Length)
                {
                    break;
                }

                sum += bits switch
                {
                    32 => BitConverter.ToSingle(raw.Slice(at, 4)) ,
                    16 => (short)(raw[at] | (raw[at + 1] << 8)) / 32768f,
                    8 => (raw[at] - 128) / 128f,
                    _ => 0f,
                };
            }

            mono[frame] = sum / channels;
        }

        if (format.SamplesPerSecond == SampleRate)
        {
            var output = new byte[frames * 2];
            for (var frame = 0; frame < frames; frame++)
            {
                var sample = (short)Math.Round(Math.Clamp(mono[frame], -1f, 1f) * 32767);
                output[frame * 2] = (byte)(sample & 0xFF);
                output[frame * 2 + 1] = (byte)((sample >> 8) & 0xFF);
            }

            return output;
        }

        if (format.SamplesPerSecond == 0)
        {
            return Array.Empty<byte>();
        }

        var outFrames = (int)Math.Max(1, (long)frames * SampleRate / format.SamplesPerSecond);
        var resampled = new byte[outFrames * 2];
        for (var frame = 0; frame < outFrames; frame++)
        {
            var at = (double)frame * format.SamplesPerSecond / SampleRate;
            var low = Math.Min((int)at, frames - 1);
            var high = Math.Min(low + 1, frames - 1);
            var value = mono[low] + (mono[high] - mono[low]) * (float)(at - low);
            var sample = (short)Math.Round(Math.Clamp(value, -1f, 1f) * 32767);
            resampled[frame * 2] = (byte)(sample & 0xFF);
            resampled[frame * 2 + 1] = (byte)((sample >> 8) & 0xFF);
        }

        return resampled;
    }

    static void Check(int result)
    {
        if (result < 0)
        {
            Marshal.ThrowExceptionForHR(result);
        }
    }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    struct WaveFormat
    {
        public ushort Tag;
        public ushort Channels;
        public uint SamplesPerSecond;
        public uint AvgBytesPerSecond;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort Extra;
    }

    [ComImport]
    [Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, uint flags, long bufferDuration, long periodicity, ref WaveFormat format, IntPtr session);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint frames);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
        [PreserveSig] int GetMixFormat(out IntPtr format);
        [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr handle);
        [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport]
    [Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong qpcPosition);
        [PreserveSig] int ReleaseBuffer(uint frames);
        [PreserveSig] int GetNextPacketSize(out uint frames);
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }

    [ComImport]
    [Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
    }
}
