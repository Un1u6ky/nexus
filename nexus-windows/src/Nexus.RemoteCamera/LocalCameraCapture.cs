using System.Runtime.InteropServices;
using Nexus.RemoteDesktop;

namespace Nexus.RemoteCamera;

/// Captures this PC's camera and encodes it as H.264 Annex B for a trusted computer that asked for it,
/// at the size the asker allowed. The next frame after a drop or a viewer's keyframe request is forced
/// to be a keyframe, with its parameter sets, as the phones do.
public sealed class LocalCameraCapture : IDisposable
{
    static readonly Guid H264 = new("34363248-0000-0010-8000-00AA00389B71");
    // MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE and its video-capture value, MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME (mfidl.h).
    static readonly Guid SourceTypeKey = new("c60ac5fe-252a-478f-a0ef-bc8fa5f7cad3");
    static readonly Guid SourceTypeVidcap = new("8ac3587a-4ae7-42d8-99e0-0a6013eef90f");
    static readonly Guid FriendlyNameKey = new("60d0e559-52f8-4fa2-bbce-acdb34a8ec01");
    static readonly Guid MediaSourceId = new("279a808d-aec7-40c8-9c6b-a6b492c78a66");
    static readonly Guid AdvancedVideoProcessing = new("0f81da2c-b537-4672-a8b2-a681b17307a3");
    const int FirstVideoStream = -4; // MF_SOURCE_READER_FIRST_VIDEO_STREAM
    const uint ReaderErrorOrEndOfStream = 0x03;
    const int NeedInputEvent = 601;
    const int HaveOutputEvent = 602;

    readonly object gate = new();
    readonly Queue<(byte[] Nv12, ulong TimestampUs)> pending = new();
    Thread? captureThread;
    Thread? encoderThread;
    volatile bool running;
    bool failed;
    bool forceKeyframe = true;
    int width;
    int height;
    int fps;

    /// The encoded size, once the encoder is configured. Raised on the encoder thread.
    public Action<int, int, int>? OnReady { get; set; }
    /// One encoded access unit: Annex B bytes, whether it is a keyframe, and its timestamp.
    public Action<byte[], bool, ulong>? OnEncoded { get; set; }
    /// Why the capture did not start. Raised once.
    public Action<string>? OnFailed { get; set; }

    public void Start(int maxWidth, int maxHeight, int maxFps)
    {
        Stop();
        lock (gate)
        {
            pending.Clear();
            failed = false;
            forceKeyframe = true;
            width = 0;
            height = 0;
            fps = 0;
        }

        running = true;
        encoderThread = new Thread(EncoderMain) { IsBackground = true, Name = "Nexus camera encoder", Priority = ThreadPriority.AboveNormal };
        encoderThread.SetApartmentState(ApartmentState.MTA);
        encoderThread.Start((maxWidth, maxHeight, maxFps));
        captureThread = new Thread(CaptureMain) { IsBackground = true, Name = "Nexus camera capture", Priority = ThreadPriority.AboveNormal };
        captureThread.SetApartmentState(ApartmentState.MTA);
        captureThread.Start((maxWidth, maxHeight, maxFps));
    }

    public void RequestKeyframe()
    {
        lock (gate)
        {
            forceKeyframe = true;
        }
    }

    public void Stop()
    {
        running = false;
        var capture = captureThread;
        var encoder = encoderThread;
        captureThread = null;
        encoderThread = null;
        capture?.Join(1500);
        encoder?.Join(1500);
    }

    public void Dispose() => Stop();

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
        OnFailed?.Invoke(reason);
    }

    void Enqueue(byte[] nv12, ulong timestampUs)
    {
        lock (gate)
        {
            // A frame the encoder has no room for is gone, and the frames after it refer back to it.
            while (pending.Count >= 4)
            {
                pending.Dequeue();
                forceKeyframe = true;
            }

            pending.Enqueue((nv12, timestampUs));
        }
    }

    bool TryTake(out byte[] nv12, out ulong timestampUs, out bool force)
    {
        lock (gate)
        {
            if (pending.Count == 0)
            {
                nv12 = [];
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

    // Capture

    void CaptureMain(object? state)
    {
        var (maxW, maxH, maxFps) = ((int, int, int))state!;
        var reader = IntPtr.Zero;
        var source = IntPtr.Zero;
        try
        {
            Mf.JoinApartment();
            Mf.Startup();
            if (!OpenCamera(maxW, maxH, maxFps, out source, out reader, out var actualW, out var actualH, out var actualFps))
            {
                Fail("Windows did not start the camera.");
                return;
            }

            lock (gate)
            {
                width = actualW;
                height = actualH;
                fps = actualFps;
            }

            var first = -1L;
            while (running)
            {
                var hr = SourceReadSample(reader, FirstVideoStream, out var flags, out var timestamp, out var sample);
                if (hr < 0 || (flags & ReaderErrorOrEndOfStream) != 0)
                {
                    Com.Release(sample);
                    if (running)
                    {
                        Fail("Windows did not start the camera.");
                    }

                    break;
                }

                if (sample == IntPtr.Zero)
                {
                    continue;
                }

                try
                {
                    if (first < 0)
                    {
                        first = timestamp;
                    }

                    var frame = SampleBytes(sample, actualW, actualH);
                    if (frame is not null)
                    {
                        Enqueue(frame, (ulong)Math.Max(0, timestamp - first) / 10);
                    }
                }
                finally
                {
                    Com.Release(sample);
                }
            }
        }
        catch (Exception)
        {
            if (running)
            {
                Fail("Windows did not start the camera.");
            }
        }
        finally
        {
            Com.Release(reader);
            Com.Release(source);
        }
    }

    static bool OpenCamera(int maxW, int maxH, int maxFps, out IntPtr source, out IntPtr reader, out int actualW, out int actualH, out int actualFps)
    {
        source = IntPtr.Zero;
        reader = IntPtr.Zero;
        actualW = 0;
        actualH = 0;
        actualFps = 30;
        var attributes = IntPtr.Zero;
        if (MFCreateAttributes(out attributes, 1) < 0 || attributes == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            Com.SetGuid(attributes, SourceTypeKey, SourceTypeVidcap);
            if (MFEnumDeviceSources(attributes, out var devices, out var count) < 0 || count == 0)
            {
                if (devices != IntPtr.Zero)
                {
                    Marshal.FreeCoTaskMem(devices);
                }

                return false;
            }

            try
            {
                for (var index = 0; index < count; index++)
                {
                    var activate = Marshal.ReadIntPtr(devices, index * IntPtr.Size);
                    // This PC's own virtual camera shows the phone picture back; never send it as ours.
                    if (FriendlyName(activate).Contains("Nexus Camera", StringComparison.OrdinalIgnoreCase))
                    {
                        continue;
                    }

                    var sourceId = MediaSourceId;
                    if (Fn<ActivateFn>(activate, 33)(activate, ref sourceId, out var mediaSource) < 0 || mediaSource == IntPtr.Zero)
                    {
                        continue;
                    }

                    if (TryReader(mediaSource, maxW, maxH, maxFps, out reader, out actualW, out actualH, out actualFps))
                    {
                        source = mediaSource;
                        return true;
                    }

                    Com.Release(mediaSource);
                }

                return false;
            }
            finally
            {
                for (var index = 0; index < count; index++)
                {
                    Com.Release(Marshal.ReadIntPtr(devices, index * IntPtr.Size));
                }

                Marshal.FreeCoTaskMem(devices);
            }
        }
        finally
        {
            Com.Release(attributes);
        }
    }

    static bool TryReader(IntPtr mediaSource, int maxW, int maxH, int maxFps, out IntPtr reader, out int actualW, out int actualH, out int actualFps)
    {
        reader = IntPtr.Zero;
        actualW = 0;
        actualH = 0;
        actualFps = 30;
        if (MFCreateAttributes(out var attributes, 1) < 0 || attributes == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            Com.SetUint32(attributes, AdvancedVideoProcessing, 1);
            if (MFCreateSourceReaderFromMediaSource(mediaSource, attributes, out reader) < 0 || reader == IntPtr.Zero)
            {
                return false;
            }
        }
        finally
        {
            Com.Release(attributes);
        }

        var preferences = new[]
        {
            (Math.Min(1920, Math.Max(2, maxW)), Math.Min(1080, Math.Max(2, maxH)), Math.Clamp(maxFps, 1, 60)),
            (Math.Min(1280, Math.Max(2, maxW)), Math.Min(720, Math.Max(2, maxH)), Math.Clamp(Math.Min(maxFps, 30), 1, 30)),
            (Math.Min(640, Math.Max(2, maxW)), Math.Min(480, Math.Max(2, maxH)), Math.Clamp(maxFps, 1, 30)),
        };
        foreach (var (wantW, wantH, wantFps) in preferences)
        {
            var type = Mf.VideoType(Mf.Nv12, wantW, wantH, 0, wantFps);
            var hr = type == IntPtr.Zero ? -1 : SourceSetCurrentMediaType(reader, FirstVideoStream, type);
            Com.Release(type);
            if (hr < 0)
            {
                continue;
            }

            if (SourceGetCurrentMediaType(reader, FirstVideoStream, out var current) >= 0 && current != IntPtr.Zero)
            {
                var size = GetUint64(current, Mf.FrameSize);
                actualW = (int)(size >> 32);
                actualH = (int)(size & 0xFFFFFFFF);
                var rate = GetUint64(current, Mf.FrameRate);
                var numerator = (int)(rate >> 32);
                var denominator = (int)(rate & 0xFFFFFFFF);
                actualFps = denominator > 0 && numerator > 0 ? Math.Max(1, numerator / denominator) : wantFps;
                Com.Release(current);
                if (actualW > 0 && actualH > 0)
                {
                    return true;
                }
            }
        }

        // A camera's unconverted native type may be compressed or use a different pixel format.
        Com.Release(reader);
        reader = IntPtr.Zero;
        return false;
    }

    static string FriendlyName(IntPtr activate)
    {
        try
        {
            var key = FriendlyNameKey;
            if (Fn<GetAllocatedStringFn>(activate, 13)(activate, ref key, out var text, out _) < 0 || text == IntPtr.Zero)
            {
                return "";
            }

            try
            {
                var name = Marshal.PtrToStringUni(text) ?? "";
                return name.Length <= 200 ? name : "";
            }
            finally
            {
                Marshal.FreeCoTaskMem(text);
            }
        }
        catch (Exception)
        {
            return "";
        }
    }

    static byte[]? SampleBytes(IntPtr sample, int width, int height)
    {
        var buffer = Com.Contiguous(sample);
        if (buffer == IntPtr.Zero || !Com.Lock(buffer, out var pointer, out var length) || length == 0)
        {
            Com.Release(buffer);
            return null;
        }

        try
        {
            var packed = (long)width * height * 3 / 2;
            if (length == packed)
            {
                var bytes = new byte[length];
                Marshal.Copy(pointer, bytes, 0, bytes.Length);
                return bytes;
            }

            // Rows may carry padding: the whole buffer is stride rows of luma plus half rows of chroma.
            var stride = (int)(length / Math.Max(1, height * 3 / 2));
            if (stride < width || height % 2 != 0)
            {
                return null;
            }

            var output = new byte[packed];
            var source = pointer;
            var dest = 0;
            for (var row = 0; row < height; row++)
            {
                Marshal.Copy(source, output, dest, width);
                source += stride;
                dest += width;
            }

            for (var row = 0; row < height / 2; row++)
            {
                Marshal.Copy(source, output, dest, width);
                source += stride;
                dest += width;
            }

            return output;
        }
        finally
        {
            Com.Unlock(buffer);
            Com.Release(buffer);
        }
    }

    // Encoder

    IntPtr encoder;
    IntPtr eventSource;
    readonly Queue<IntPtr> encoderEvents = new();
    readonly object eventGate = new();
    readonly ManualResetEventSlim eventDone = new();
    bool eventPending;
    bool eventFailed;
    IntPtr callbackObject;
    IntPtr callbackVtable;
    int callbackRefs = 1;
    CallbackQueryFn callbackQi = null!;
    CallbackAddFn callbackAdd = null!;
    CallbackAddFn callbackRelease = null!;
    CallbackParamsFn callbackParams = null!;
    CallbackInvokeFn callbackInvoke = null!;

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackQueryFn(IntPtr self, ref Guid iid, out IntPtr result);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate uint CallbackAddFn(IntPtr self);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackParamsFn(IntPtr self, IntPtr flags, IntPtr queue);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int CallbackInvokeFn(IntPtr self, IntPtr result);
    byte[]? parameterSets;

    void EncoderMain(object? state)
    {
        var wanted = ((int, int, int))state!;
        try
        {
            Mf.JoinApartment();
            Mf.Startup();
            var deadline = DateTimeOffset.UtcNow.AddSeconds(10);
            int w = 0, h = 0, encFps = 30;
            while (running && (w == 0 || h == 0) && DateTimeOffset.UtcNow < deadline)
            {
                lock (gate)
                {
                    (w, h, encFps) = (width, height, fps);
                }

                if (w == 0)
                {
                    Thread.Sleep(20);
                }
            }

            if (w == 0 || h == 0 || !OpenEncoder(w, h, encFps))
            {
                if (running)
                {
                    Fail("Windows did not start the camera.");
                }

                return;
            }

            OnReady?.Invoke(w, h, encFps);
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
                Fail("Windows did not start the camera.");
            }
        }
        finally
        {
            ReleaseEncoder();
        }
    }

    bool OpenEncoder(int w, int h, int fps)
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
        Com.SetCodec(encoder, Mf.Gop, 19, Math.Max(1, fps) * 10);
        var output = Mf.VideoType(H264, w, h, 8_000_000, fps);
        Com.SetUint32(output, Mf.KeyframeSpacing, (uint)(Math.Max(1, fps) * 10));
        var input = Mf.VideoType(Mf.Nv12, w, h, 0, fps);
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
        Com.SetCodec(encoder, Mf.Gop, 19, Math.Max(1, fps) * 10);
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
            Com.SetSampleDuration(sample, 10_000_000L / Math.Max(1, FpsNow()));
            if (force)
            {
                Com.SetUint32(sample, Mf.CleanPoint, 1);
                Com.ForceKey(encoder);
            }

            var hr = Com.ProcessInput(encoder, sample);
            if (hr < 0)
            {
                // The transform is not accepting yet: put the frame back at the head and wait for its event.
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
                return true;
            }

            return true;
        }
        finally
        {
            Com.Release(sample);
        }
    }

    int FpsNow()
    {
        lock (gate)
        {
            return fps;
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
                        OnEncoded?.Invoke(WithSets(annex, keyframe), keyframe, time >= 0 ? (ulong)time / 10 : 0);
                    }
                }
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

    /// MF's H.264 encoder already writes Annex B start codes; a length-prefixed unit is rebuilt the same way.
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

    /// Parameter sets ride on the first keyframe; a later keyframe without them gets the remembered ones,
    /// so a viewer that dropped stale video can decode from the keyframe it asked for.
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

        callbackQi = CallbackQuery;
        callbackAdd = CallbackAdd;
        callbackRelease = CallbackRelease;
        callbackParams = CallbackParams;
        callbackInvoke = CallbackInvoke;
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

    // IMFSourceReader and IMFActivate, by vtable slot, as the rest of the Windows tree drives COM.

    static T Fn<T>(IntPtr com, int slot) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(com), slot * IntPtr.Size));

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ActivateFn(IntPtr self, ref Guid iid, out IntPtr instance);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetAllocatedStringFn(IntPtr self, ref Guid key, out IntPtr value, out uint length);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int SetCurrentMediaTypeFn(IntPtr self, int streamIndex, IntPtr reserved, IntPtr mediaType);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetCurrentMediaTypeFn(IntPtr self, int streamIndex, out IntPtr mediaType);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ReadSampleFn(IntPtr self, int streamIndex, int flags, out int actualStreamIndex, out uint streamFlags, out long timestamp, out IntPtr sample);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetUint64Fn(IntPtr self, ref Guid key, out ulong value);

    static int SourceSetCurrentMediaType(IntPtr reader, int streamIndex, IntPtr type) =>
        Fn<SetCurrentMediaTypeFn>(reader, 7)(reader, streamIndex, IntPtr.Zero, type);

    static int SourceGetCurrentMediaType(IntPtr reader, int streamIndex, out IntPtr type) =>
        Fn<GetCurrentMediaTypeFn>(reader, 6)(reader, streamIndex, out type);

    static int SourceReadSample(IntPtr reader, int streamIndex, out uint streamFlags, out long timestamp, out IntPtr sample) =>
        Fn<ReadSampleFn>(reader, 9)(reader, streamIndex, 0, out _, out streamFlags, out timestamp, out sample);

    static ulong GetUint64(IntPtr attributes, Guid key) =>
        Fn<GetUint64Fn>(attributes, 8)(attributes, ref key, out var value) < 0 ? 0 : value;

    [DllImport("mfplat.dll", PreserveSig = true)]
    static extern int MFCreateAttributes(out IntPtr attributes, uint capacity);

    [DllImport("mf.dll", PreserveSig = true)]
    static extern int MFEnumDeviceSources(IntPtr attributes, out IntPtr devices, out uint count);

    [DllImport("mfreadwrite.dll", PreserveSig = true)]
    static extern int MFCreateSourceReaderFromMediaSource(IntPtr source, IntPtr attributes, out IntPtr reader);
}
