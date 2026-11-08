using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.MediaStreaming;

/// Captures what this PC plays and hands it on as 48 kHz stereo Int16 PCM. On Windows 11 (build 20348
/// and later) it is the process loopback without Nexus's own sounds; on older Windows the whole mix of the
/// default speakers. Windows asks for no permission.
public sealed class SystemSoundCapture : IDisposable
{
    public const uint SampleRate = 48_000;
    public const ushort Channels = 2;
    const int BlockAlign = 4;
    const uint Loopback = 0x0002_0000;
    const uint AutoConvert = 0x8000_0000;
    const uint DefaultQuality = 0x0800_0000;
    const uint Silent = 0x2;
    static readonly Guid AudioClientId = new("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2");
    static readonly Guid CaptureClientId = new("C8ADBD64-E71E-48a0-A4DE-185C395CD317");
    static readonly Guid EnumeratorClass = new("BCDE0395-E52F-467C-8E3D-C4579291692E");

    Thread? thread;
    volatile bool running;

    /// Called on the capture thread with the timestamp in microseconds and the PCM bytes.
    public Action<ulong, byte[], int>? OnSamples { get; set; }
    /// Called when capture stops by itself, with the reason.
    public Action<string>? OnStop { get; set; }
    /// Whether the capture leaves Nexus's own sounds out.
    public bool ExcludesNexus { get; private set; }

    public Task StartAsync()
    {
        if (running)
        {
            return Task.CompletedTask;
        }

        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        running = true;
        thread = new Thread(() => Run(started)) { IsBackground = true, Name = "Nexus sound capture", Priority = ThreadPriority.AboveNormal };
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
            client = ProcessLoopback(out var excludes) ?? EndpointLoopback();
            if (client is null)
            {
                throw new InvalidOperationException("Windows did not start sound capture.");
            }

            ExcludesNexus = excludes;
            var id = CaptureClientId;
            Check(client.GetService(ref id, out var service));
            capture = (IAudioCaptureClient)service;
            Check(client.Start());
            started.TrySetResult();
            var buffer = new byte[48_000 * BlockAlign];
            while (running)
            {
                Thread.Sleep(10);
                while (running && capture.GetNextPacketSize(out var packet) >= 0 && packet > 0)
                {
                    if (capture.GetBuffer(out var data, out var frames, out var flags, out _, out var qpc) < 0)
                    {
                        break;
                    }

                    var bytes = (int)Math.Min(frames * BlockAlign, (uint)buffer.Length);
                    if ((flags & Silent) != 0 || data == IntPtr.Zero)
                    {
                        Array.Clear(buffer, 0, bytes);
                    }
                    else
                    {
                        Marshal.Copy(data, buffer, 0, bytes);
                    }

                    capture.ReleaseBuffer(frames);
                    if (bytes > 0)
                    {
                        var block = new byte[bytes];
                        Buffer.BlockCopy(buffer, 0, block, 0, bytes);
                        OnSamples?.Invoke(qpc / 10, block, bytes);
                    }
                }
            }

            client.Stop();
        }
        catch (Exception exception)
        {
            if (!started.TrySetException(exception) && running)
            {
                OnStop?.Invoke("Windows stopped the sound capture.");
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

    static WaveFormat Format() => new()
    {
        Tag = 1,
        Channels = Channels,
        SamplesPerSecond = SampleRate,
        AvgBytesPerSecond = SampleRate * BlockAlign,
        BlockAlign = BlockAlign,
        BitsPerSample = 16,
    };

    /// Everything on the default speakers except this process and its children.
    static IAudioClient? ProcessLoopback(out bool excludes)
    {
        excludes = false;
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 20348))
        {
            return null;
        }

        var parameters = Marshal.AllocHGlobal(12);
        var variant = Marshal.AllocHGlobal(24);
        try
        {
            Marshal.WriteInt32(parameters, 0, 1); // AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK
            Marshal.WriteInt32(parameters, 4, Environment.ProcessId);
            Marshal.WriteInt32(parameters, 8, 1); // PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE
            for (var offset = 0; offset < 24; offset += 4)
            {
                Marshal.WriteInt32(variant, offset, 0);
            }

            Marshal.WriteInt16(variant, 0, 65); // VT_BLOB
            Marshal.WriteInt32(variant, 8, 12);
            Marshal.WriteIntPtr(variant, 16, parameters);
            var handler = new Activation();
            ActivateAudioInterfaceAsync("VAD\\Process_Loopback", AudioClientId, variant, handler, out _);
            if (!handler.Done.Wait(TimeSpan.FromSeconds(5)) || handler.Client is not IAudioClient client)
            {
                return null;
            }

            var format = Format();
            if (client.Initialize(0, Loopback | AutoConvert | DefaultQuality, 2_000_000, 0, ref format, IntPtr.Zero) < 0)
            {
                Marshal.ReleaseComObject(client);
                return null;
            }

            excludes = true;
            return client;
        }
        catch (Exception)
        {
            return null;
        }
        finally
        {
            Marshal.FreeHGlobal(variant);
            Marshal.FreeHGlobal(parameters);
        }
    }

    /// The whole mix of the default speakers, converted to 48 kHz stereo by Windows.
    static IAudioClient? EndpointLoopback()
    {
        var type = Type.GetTypeFromCLSID(EnumeratorClass);
        if (type is null || Activator.CreateInstance(type) is not IMMDeviceEnumerator enumerator)
        {
            return null;
        }

        try
        {
            if (enumerator.GetDefaultAudioEndpoint(0, 1, out var device) < 0 || device is null)
            {
                return null;
            }

            var id = AudioClientId;
            if (device.Activate(ref id, 23, IntPtr.Zero, out var instance) < 0 || instance is not IAudioClient client)
            {
                return null;
            }

            var format = Format();
            if (client.Initialize(0, Loopback | AutoConvert | DefaultQuality, 2_000_000, 0, ref format, IntPtr.Zero) < 0)
            {
                Marshal.ReleaseComObject(client);
                return null;
            }

            return client;
        }
        finally
        {
            Marshal.ReleaseComObject(enumerator);
        }
    }

    static void Check(int result)
    {
        if (result < 0)
        {
            Marshal.ThrowExceptionForHR(result);
        }
    }

    /// COM calls this back on its own thread, so it is public and agile, as Windows asks.
    [ComVisible(true)]
    public sealed class Activation : IActivateAudioInterfaceCompletionHandler, IAgileObject
    {
        internal ManualResetEventSlim Done { get; } = new();
        internal object? Client { get; private set; }

        public void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation)
        {
            try
            {
                operation.GetActivateResult(out var result, out var client);
                Client = result >= 0 ? client : null;
            }
            catch (Exception)
            {
                Client = null;
            }
            finally
            {
                Done.Set();
            }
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

    [DllImport("Mmdevapi.dll", ExactSpelling = true, PreserveSig = false)]
    static extern void ActivateAudioInterfaceAsync(
        [MarshalAs(UnmanagedType.LPWStr)] string path,
        [MarshalAs(UnmanagedType.LPStruct)] Guid iid,
        IntPtr parameters,
        IActivateAudioInterfaceCompletionHandler handler,
        out IActivateAudioInterfaceAsyncOperation operation);

    [ComImport]
    [Guid("41D949AB-9862-444A-80F6-C261334DA5EB")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IActivateAudioInterfaceCompletionHandler
    {
        void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation);
    }

    [ComImport]
    [Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IActivateAudioInterfaceAsyncOperation
    {
        void GetActivateResult(out int result, [MarshalAs(UnmanagedType.IUnknown)] out object client);
    }

    [ComImport]
    [Guid("94ea2b94-e9cc-49e0-c0ff-ee64ca8f5b90")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IAgileObject
    {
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
}
