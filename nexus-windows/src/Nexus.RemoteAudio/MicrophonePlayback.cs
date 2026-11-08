using System.Runtime.InteropServices;
using Windows.Media;
using Windows.Media.Audio;
using Windows.Media.MediaProperties;
using Windows.Media.Render;
using WinRT;

namespace Nexus.RemoteAudio;

public sealed class MicrophonePlayback : IDisposable
{
    const int MaxSamples = 48000 / 2;
    readonly object gate = new();
    readonly short[] pending = new short[MaxSamples];
    int pendingCount;
    AudioGraph? graph;
    AudioFrameInputNode? input;
    int startTicket;
    bool disposed;

    public double Level { get; private set; }
    public string SystemInput => SystemMicrophone.CaptureName;
    public event Action<double>? LevelChanged;

    public void Push(byte[] pcm)
    {
        var level = MicrophoneLevel.Measure(pcm);
        var count = pcm.Length / 2;
        if (count == 0)
        {
            return;
        }

        lock (gate)
        {
            if (count >= MaxSamples)
            {
                var start = (count - MaxSamples) * 2;
                pendingCount = 0;
                for (var index = 0; index < MaxSamples; index++)
                {
                    pending[pendingCount++] = (short)(pcm[start + index * 2] | (pcm[start + index * 2 + 1] << 8));
                }
            }
            else
            {
                var overflow = pendingCount + count - MaxSamples;
                if (overflow > 0)
                {
                    Array.Copy(pending, overflow, pending, 0, pendingCount - overflow);
                    pendingCount -= overflow;
                }

                for (var index = 0; index < count; index++)
                {
                    pending[pendingCount++] = (short)(pcm[index * 2] | (pcm[index * 2 + 1] << 8));
                }
            }
        }

        Level = level;
        SystemMicrophone.Write(pcm);
        LevelChanged?.Invoke(level);
    }

    public async Task StartAsync()
    {
        if (disposed || graph is not null)
        {
            return;
        }

        if (SystemMicrophone.Open())
        {
            return;
        }

        var ticket = Interlocked.Increment(ref startTicket);
        // AudioGraph mixes 32-bit float only: the graph keeps the speakers' format and the input node takes float.
        var settings = new AudioGraphSettings(AudioRenderCategory.Media);
        var encoding = AudioEncodingProperties.CreatePcm(48000, 1, 32);
        encoding.Subtype = MediaEncodingSubtypes.Float;
        var created = await AudioGraph.CreateAsync(settings);
        if (ticket != Volatile.Read(ref startTicket) || disposed || created.Status != AudioGraphCreationStatus.Success || created.Graph is null)
        {
            created.Graph?.Dispose();
            return;
        }

        var output = await created.Graph.CreateDeviceOutputNodeAsync();
        if (ticket != Volatile.Read(ref startTicket) || disposed || output.Status != AudioDeviceNodeCreationStatus.Success || output.DeviceOutputNode is null)
        {
            created.Graph.Dispose();
            return;
        }

        graph = created.Graph;
        input = graph.CreateFrameInputNode(encoding);
        input.AddOutgoingConnection(output.DeviceOutputNode);
        input.QuantumStarted += OnQuantum;
        graph.Start();
    }

    public void Reset()
    {
        lock (gate)
        {
            pendingCount = 0;
        }

        Level = 0;
        Interlocked.Increment(ref startTicket);
        SystemMicrophone.Close();
        LevelChanged?.Invoke(0);
        input = null;
        if (graph is not null)
        {
            graph.Stop();
            graph.Dispose();
            graph = null;
        }
    }

    public void Dispose()
    {
        disposed = true;
        Reset();
    }

    void OnQuantum(AudioFrameInputNode sender, FrameInputNodeQuantumStartedEventArgs args)
    {
        var samples = (int)args.RequiredSamples;
        if (samples <= 0)
        {
            return;
        }

        using var frame = new AudioFrame((uint)samples * 4);
        using (var buffer = frame.LockBuffer(AudioBufferAccessMode.Write))
        using (var reference = buffer.CreateReference())
        {
            // A plain cast to a [ComImport] interface throws on .NET with C#/WinRT; As<T>() works.
            var access = reference.As<IMemoryBufferByteAccess>();
            access.GetBuffer(out var data, out _);
            lock (gate)
            {
                var take = Math.Min(samples, pendingCount);
                for (var index = 0; index < take; index++)
                {
                    var sample = pending[index] / 32768f;
                    Marshal.WriteInt32(data, index * 4, BitConverter.SingleToInt32Bits(sample));
                }

                if (take < pendingCount)
                {
                    Array.Copy(pending, take, pending, 0, pendingCount - take);
                }

                pendingCount -= take;
                for (var index = take; index < samples; index++)
                {
                    Marshal.WriteInt32(data, index * 4, 0);
                }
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
