using System.Runtime.InteropServices;
using Nexus.RemoteDesktop;

namespace Nexus.RemoteCamera;

/// Encodes NV12 pictures from a relayed screen as H.264 Annex B for Nexus Web, as LocalCameraCapture does
/// for a phone's camera. The transform is the Windows H.264 encoder; frames go into a small queue and the
/// newest frame is dropped when the encoder falls behind, forcing the next one to be a keyframe.
public sealed class Nv12H264Encoder : IDisposable
{
    const int NeedInputEvent = 601;
    const int HaveOutputEvent = 602;
    static readonly Guid H264 = new("34363248-0000-0010-8000-00AA00389B71");

    readonly object gate = new();
    readonly Queue<(byte[] Nv12, ulong TimestampUs)> pending = new();
    readonly int width;
    readonly int height;
    readonly int fps;
    readonly Action<byte[], bool, ulong> onEncoded;
    readonly Action<string> onFailed;
    readonly object eventGate = new();
    readonly Queue<IntPtr> encoderEvents = new();
    readonly ManualResetEventSlim eventDone = new();
    Thread? thread;
    volatile bool running;
    bool failed;
    bool eventPending;
    bool eventFailed;
    bool forceKeyframe = true;
    IntPtr encoder;
    IntPtr eventSource;
    IntPtr callbackObject;
    IntPtr callbackVtable;
    int callbackRefs = 1;
    CallbackQueryFn? callbackQi;
    CallbackAddFn? callbackAdd;
    CallbackAddFn? callbackRelease;
    CallbackParamsFn? callbackParams;
    CallbackInvokeFn? callbackInvoke;
    byte[]? parameterSets;

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackQueryFn(IntPtr self, ref Guid iid, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate uint CallbackAddFn(IntPtr self);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackParamsFn(IntPtr self, IntPtr flags, IntPtr queue);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackInvokeFn(IntPtr self, IntPtr result);

    public Nv12H264Encoder(int width, int height, int fps, Action<byte[], bool, ulong> onEncoded, Action<string> onFailed)
    {
        this.width = Math.Max(2, width & ~1);
        this.height = Math.Max(2, height & ~1);
        this.fps = Math.Max(1, fps);
        this.onEncoded = onEncoded;
        this.onFailed = onFailed;
    }

    public void Start()
    {
        if (running)
        {
            return;
        }

        running = true;
        thread = new Thread(EncoderMain) { IsBackground = true, Name = "Nexus web screen encoder" };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
    }

    public void RequestKeyframe()
    {
        lock (gate)
        {
            forceKeyframe = true;
        }
    }

    public void Enqueue(byte[] nv12, ulong timestampUs)
    {
        lock (gate)
        {
            while (pending.Count >= 4)
            {
                pending.Dequeue();
                forceKeyframe = true;
            }

            pending.Enqueue((nv12, timestampUs));
        }
    }

    public void Dispose()
    {
        running = false;
        var current = thread;
        thread = null;
        current?.Join(1500);
        lock (eventGate)
        {
            callbackObject = IntPtr.Zero;
        }
    }

    void Fail(string reason)
    {
        lock (gate)
        {
            if (failed)
            {
                return;
            }

            failed = true;
        }

        running = false;
        try
        {
            onFailed(reason);
        }
        catch (Exception)
        {
        }
    }

    bool TryTake(out byte[] nv12, out ulong timestampUs, out bool force)
    {
        lock (gate)
        {
            if (pending.Count == 0)
            {
                nv12 = Array.Empty<byte>();
                timestampUs = 0;
                force = false;
                return false;
            }

            (nv12, timestampUs) = pending.Dequeue();
            force = forceKeyframe;
            forceKeyframe = false;
            return true;
        }
    }

    void EncoderMain()
    {
        try
        {
            Mf.JoinApartment();
            Mf.Startup();
            if (!OpenEncoder())
            {
                if (running)
                {
                    Fail("Windows did not start the screen encoder.");
                }

                return;
            }

            var needInput = true;
            while (running)
            {
                if (needInput && TryTake(out var nv12, out var timestampUs, out var force))
                {
                    if (!Feed(nv12, timestampUs, force, out needInput))
                    {
                        break;
                    }

                    continue;
                }

                if (!WaitEvent(out var type))
                {
                    continue;
                }

                if (type == NeedInputEvent)
                {
                    needInput = true;
                }
                else if (type == HaveOutputEvent)
                {
                    DrainOutput();
                }
            }
        }
        catch (Exception)
        {
            if (running)
            {
                Fail("Windows did not start the screen encoder.");
            }
        }
        finally
        {
            ReleaseEncoder();
        }
    }

    bool OpenEncoder()
    {
        encoder = Mf.ActivateFirst(Mf.EncoderCategory, Mf.Nv12, H264) ?? IntPtr.Zero;
        if (encoder == IntPtr.Zero)
        {
            return false;
        }

        var attributes = Com.Attributes(encoder);
        if (attributes != IntPtr.Zero)
        {
            Com.SetUint32(attributes, Mf.AsyncUnlock, 1);
            Com.SetUint32(attributes, Mf.LowLatency, 1);
            Com.Release(attributes);
        }

        Com.SetCodec(encoder, Mf.LowLatency, 11, -1);
        Com.SetCodec(encoder, Mf.BFrames, 19, 0);
        Com.ConfigureEncoder(encoder, fps);
        Com.SetCodec(encoder, Mf.Gop, 19, fps * 2);
        var output = Mf.VideoType(H264, width, height, 8_000_000, fps);
        Com.SetUint32(output, Mf.KeyframeSpacing, (uint)(fps * 2));
        var input = Mf.VideoType(Mf.Nv12, width, height, 0, fps);
        try
        {
            if (output == IntPtr.Zero || input == IntPtr.Zero
                || Com.SetType(encoder, 16, output) < 0 || Com.SetType(encoder, 15, input) < 0)
            {
                return false;
            }
        }
        finally
        {
            Com.Release(output);
            Com.Release(input);
        }

        Com.ConfigureEncoder(encoder, fps);
        Com.SetCodec(encoder, Mf.Gop, 19, fps * 2);
        Com.SetCodec(encoder, Mf.LowLatency, 11, -1);
        Com.SetCodec(encoder, Mf.BFrames, 19, 0);
        Com.Message(encoder, 0x10000000, IntPtr.Zero);
        Com.Message(encoder, 0x10000003, IntPtr.Zero);
        return true;
    }

    bool Feed(byte[] nv12, ulong timestampUs, bool force, out bool needInput)
    {
        needInput = true;
        var buffer = Mf.CreateMemory(nv12);
        var sample = Mf.CreateSample(buffer);
        Com.Release(buffer);
        try
        {
            Com.SetSampleTime(sample, (long)(timestampUs * 10));
            Com.SetSampleDuration(sample, 10_000_000L / Math.Max(1, fps));
            if (force)
            {
                Com.SetUint32(sample, Mf.CleanPoint, 1);
                Com.ForceKey(encoder);
            }

            if (Com.ProcessInput(encoder, sample) < 0)
            {
                lock (gate)
                {
                    var held = new Queue<(byte[], ulong)>();
                    held.Enqueue((nv12, timestampUs));
                    while (pending.Count > 0)
                    {
                        held.Enqueue(pending.Dequeue());
                    }

                    while (held.Count > 0)
                    {
                        pending.Enqueue(held.Dequeue());
                    }

                    if (force)
                    {
                        forceKeyframe = true;
                    }
                }

                needInput = false;
            }

            return true;
        }
        finally
        {
            Com.Release(sample);
        }
    }

    void DrainOutput()
    {
        while (running)
        {
            var sample = Com.ProcessDecoderOutput(encoder);
            if (sample == IntPtr.Zero)
            {
                return;
            }

            try
            {
                var bytes = SampleRaw(sample);
                var time = Com.GetSampleTime(sample);
                if (bytes is { Length: >= 5 })
                {
                    var annex = ToAnnexB(bytes, out var keyframe);
                    if (annex is { Length: >= 5 })
                    {
                        onEncoded(WithSets(annex, keyframe), keyframe, time >= 0 ? (ulong)time / 10 : 0);
                    }
                }
            }
            catch (Exception)
            {
            }
            finally
            {
                Com.Release(sample);
            }
        }
    }

    static byte[]? SampleRaw(IntPtr sample)
    {
        var buffer = Com.Contiguous(sample);
        if (buffer == IntPtr.Zero || !Com.Lock(buffer, out var pointer, out var length) || length == 0)
        {
            Com.Release(buffer);
            return null;
        }

        try
        {
            var bytes = new byte[length];
            Marshal.Copy(pointer, bytes, 0, bytes.Length);
            return bytes;
        }
        finally
        {
            Com.Unlock(buffer);
            Com.Release(buffer);
        }
    }

    static byte[]? ToAnnexB(byte[] payload, out bool keyframe)
    {
        keyframe = false;
        if (payload.Length < 4)
        {
            return null;
        }

        if (payload[0] == 0 && payload[1] == 0 && (payload[2] == 1 || (payload[2] == 0 && payload[3] == 1)))
        {
            keyframe = AnnexB.Units(payload).Any(unit => AnnexB.Kind(unit) == 5);
            return payload;
        }

        var output = new List<byte>(payload.Length + 16);
        var offset = 0;
        while (offset + 4 <= payload.Length)
        {
            var length = (payload[offset] << 24) | (payload[offset + 1] << 16) | (payload[offset + 2] << 8) | payload[offset + 3];
            offset += 4;
            if (length <= 0 || offset + length > payload.Length)
            {
                return null;
            }

            if ((payload[offset] & 0x1F) == 5)
            {
                keyframe = true;
            }

            output.AddRange(new byte[] { 0, 0, 0, 1 });
            output.AddRange(payload.AsSpan(offset, length).ToArray());
            offset += length;
        }

        return output.Count >= 5 ? output.ToArray() : null;
    }

    byte[] WithSets(byte[] annex, bool keyframe)
    {
        var sets = new List<byte[]>();
        foreach (var unit in AnnexB.Units(annex))
        {
            var kind = AnnexB.Kind(unit);
            if (kind == 7 || kind == 8)
            {
                sets.Add(unit);
            }
        }

        if (sets.Count > 0)
        {
            var joined = new List<byte>();
            foreach (var unit in sets)
            {
                joined.AddRange(new byte[] { 0, 0, 0, 1 });
                joined.AddRange(unit);
            }

            parameterSets = joined.ToArray();
            return annex;
        }

        if (!keyframe || parameterSets is not { Length: > 0 })
        {
            return annex;
        }

        return parameterSets.Concat(annex).ToArray();
    }

    bool WaitEvent(out uint type)
    {
        type = 0;
        if (!NextEvent(out var mediaEvent))
        {
            eventDone.Wait(30);
            return NextEvent(out mediaEvent) && TakeType(mediaEvent, out type);
        }

        return TakeType(mediaEvent, out type);
    }

    bool TakeType(IntPtr mediaEvent, out uint type)
    {
        type = Com.EventType(mediaEvent);
        Com.Release(mediaEvent);
        return type is NeedInputEvent or HaveOutputEvent or 0;
    }

    bool NextEvent(out IntPtr mediaEvent)
    {
        lock (eventGate)
        {
            if (encoderEvents.Count > 0)
            {
                mediaEvent = encoderEvents.Dequeue();
                if (encoderEvents.Count == 0)
                {
                    eventDone.Reset();
                }

                return true;
            }

            if (eventFailed && !eventPending)
            {
                eventFailed = false;
                eventDone.Reset();
                mediaEvent = IntPtr.Zero;
                return false;
            }
        }

        StartEncoderWait();
        mediaEvent = IntPtr.Zero;
        return false;
    }

    void StartEncoderWait()
    {
        EnsureEncoderCallback();
        IntPtr events;
        lock (eventGate)
        {
            if (eventPending || encoder == IntPtr.Zero || encoderEvents.Count > 0)
            {
                return;
            }

            events = Com.Query(encoder, Mf.EventGenerator);
            if (events == IntPtr.Zero)
            {
                eventFailed = true;
                eventDone.Set();
                return;
            }

            eventSource = events;
            eventPending = true;
            eventFailed = false;
            eventDone.Reset();
        }

        if (Com.BeginGetEvent(events, callbackObject) >= 0)
        {
            return;
        }

        lock (eventGate)
        {
            if (eventSource == events)
            {
                Com.Release(eventSource);
                eventSource = IntPtr.Zero;
                eventPending = false;
                eventFailed = true;
                eventDone.Set();
            }
        }
    }

    void EnsureEncoderCallback()
    {
        if (callbackObject != IntPtr.Zero)
        {
            return;
        }

        callbackQi ??= CallbackQuery;
        callbackAdd ??= CallbackAdd;
        callbackRelease ??= CallbackRelease;
        callbackParams ??= CallbackParams;
        callbackInvoke ??= CallbackInvoke;
        callbackVtable = Marshal.AllocHGlobal(IntPtr.Size * 5);
        Marshal.WriteIntPtr(callbackVtable, IntPtr.Size * 0, Marshal.GetFunctionPointerForDelegate(callbackQi));
        Marshal.WriteIntPtr(callbackVtable, IntPtr.Size * 1, Marshal.GetFunctionPointerForDelegate(callbackAdd));
        Marshal.WriteIntPtr(callbackVtable, IntPtr.Size * 2, Marshal.GetFunctionPointerForDelegate(callbackRelease));
        Marshal.WriteIntPtr(callbackVtable, IntPtr.Size * 3, Marshal.GetFunctionPointerForDelegate(callbackParams));
        Marshal.WriteIntPtr(callbackVtable, IntPtr.Size * 4, Marshal.GetFunctionPointerForDelegate(callbackInvoke));
        callbackObject = Marshal.AllocHGlobal(IntPtr.Size);
        Marshal.WriteIntPtr(callbackObject, callbackVtable);
    }

    int CallbackQuery(IntPtr self, ref Guid iid, out IntPtr result)
    {
        if (iid == Mf.Unknown || iid == Mf.AsyncCallback)
        {
            CallbackAdd(self);
            result = self;
            return 0;
        }

        result = IntPtr.Zero;
        return unchecked((int)0x80004002);
    }

    uint CallbackAdd(IntPtr self) => (uint)Interlocked.Increment(ref callbackRefs);

    uint CallbackRelease(IntPtr self) => (uint)Interlocked.Decrement(ref callbackRefs);

    int CallbackParams(IntPtr self, IntPtr flags, IntPtr queue) => unchecked((int)0x80004001);

    int CallbackInvoke(IntPtr self, IntPtr result)
    {
        IntPtr source;
        lock (eventGate)
        {
            source = eventSource;
            eventSource = IntPtr.Zero;
        }

        var found = IntPtr.Zero;
        var hr = source == IntPtr.Zero ? -1 : Com.EndGetEvent(source, result, out found);
        if (source != IntPtr.Zero)
        {
            Com.Release(source);
        }

        lock (eventGate)
        {
            if (hr < 0 || found == IntPtr.Zero)
            {
                eventFailed = true;
            }
            else
            {
                encoderEvents.Enqueue(found);
                eventFailed = false;
            }

            eventPending = false;
            eventDone.Set();
        }

        return 0;
    }

    void ReleaseEncoder()
    {
        lock (eventGate)
        {
            while (encoderEvents.Count > 0)
            {
                Com.Release(encoderEvents.Dequeue());
            }

            if (eventSource != IntPtr.Zero)
            {
                Com.Release(eventSource);
                eventSource = IntPtr.Zero;
            }

            eventFailed = false;
            eventPending = false;
            eventDone.Reset();
        }

        if (encoder != IntPtr.Zero)
        {
            Com.Message(encoder, 0x10000002, IntPtr.Zero);
            Com.Message(encoder, 0, IntPtr.Zero);
            Com.Message(encoder, 0x10000001, IntPtr.Zero);
            Com.Message(encoder, 0x10000004, IntPtr.Zero);
            Com.Release(encoder);
            encoder = IntPtr.Zero;
        }
    }
}
