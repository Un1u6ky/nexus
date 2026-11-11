using System.Runtime.InteropServices;
using Nexus.RemoteDesktop;

namespace Nexus.RemoteCamera;

public sealed class CameraSurface : IDisposable
{
    static readonly Guid H264 = new("34363248-0000-0010-8000-00AA00389B71");
    static readonly Guid LowLatency = new("9c27891a-ed7a-40e1-88e8-b22727a024ee");

    readonly object inbox = new();
    readonly object decode = new();
    readonly object frameLock = new();
    // The present thread draws with the swap chain and the video processor.
    // Reset and dispose run on other threads, so they release those only while holding this lock.
    readonly object surface = new();
    readonly Queue<PendingFrame> queue = new();
    readonly Queue<(IntPtr Texture, double Due)> pictures = new();
    readonly FramePacer pacer = new();
    readonly AutoResetEvent ready = new(false);
    readonly AutoResetEvent presentReady = new(false);
    readonly AutoResetEvent shareReady = new(false);
    readonly Thread worker;
    readonly Thread presenter;
    readonly Thread sharer;
    int running = 1;
    int viewWidth;
    int viewHeight;
    uint previousPriority;
    bool timerRaised;
    bool priorityRaised;
    IntPtr swapChain;
    Action<IntPtr>? attach;
    Action<Action>? post;

    IntPtr device;
    IntPtr context;
    IntPtr decoder;
    IntPtr manager;
    IntPtr videoDevice;
    IntPtr videoContext;
    IntPtr processorEnum;
    IntPtr processor;
    IntPtr colorTarget;
    IntPtr pictureStaging;

    // Nexus Camera. The decode thread only queues a GPU copy into a free staging slot; the share thread maps it once
    // the GPU is done and hands the bytes to NexusCamera.dll. Decoding never waits on that readback any more.
    // The share thread holds shareLock while it reads a slot; reset and dispose take it before releasing the slots.
    readonly object shareLock = new();
    readonly ShareRing ring = new();
    readonly IntPtr[] shareSlots = new IntPtr[ShareRing.Slots];
    readonly int[] slotWidth = new int[ShareRing.Slots];
    readonly int[] slotHeight = new int[ShareRing.Slots];

    // A landscape picture is scaled into the portrait camera frame by the video processor, not per pixel on the CPU.
    IntPtr fitTarget;
    IntPtr fitEnum;
    IntPtr fitProcessor;
    int fitInWidth;
    int fitInHeight;
    int fitOutWidth;
    int fitOutHeight;
    bool fitBroken;

    // The preview keeps its own copy of each decoded picture. The decoder reuses its output textures as soon as their
    // sample is released, so a texture taken from the sample could be overwritten while it still waits to be shown.
    readonly Stack<IntPtr> spareFrames = new();
    uint previewBind = 0x28;
    readonly object virtualCamera = new();
    bool virtualCameraOpen;
    byte[]? picture;
    bool asyncDecoder;
    bool decoderStarted;
    bool prepared;
    bool lengthMode;
    int pictureWidth;
    int pictureHeight;
    int chainWidth = 1280;
    int chainHeight = 720;
    int processorInWidth;
    int processorInHeight;
    int processorOutWidth;
    int processorOutHeight;
    long mediaTime;
    uint managerToken;

    public byte[]? Picture => picture;
    public int PictureWidth => pictureWidth;
    public int PictureHeight => pictureHeight;

    public CameraSurface()
    {
        var process = GetCurrentProcess();
        previousPriority = GetPriorityClass(process);
        priorityRaised = previousPriority != 0 && SetPriorityClass(process, 0x80);
        timerRaised = timeBeginPeriod(1) == 0;
        worker = new Thread(Pump) { IsBackground = true, Name = "Nexus camera" };
        presenter = new Thread(PresentLoop) { IsBackground = true, Name = "Nexus camera present" };
        sharer = new Thread(ShareLoop) { IsBackground = true, Name = "Nexus camera share" };
        worker.Start();
        presenter.Start();
        sharer.Start();
        ThreadPool.QueueUserWorkItem(_ => OpenVirtualCamera());
    }

    int preview;

    /// Off by default. Without the preview nothing is drawn here; the picture still goes to Nexus Camera.
    public void SetPreview(bool on)
    {
        Volatile.Write(ref preview, on ? 1 : 0);
        if (!on)
        {
            ReleasePictures();
        }

        presentReady.Set();
    }

    public void SetView(int width, int height)
    {
        if (width < 16 || height < 16 || (viewWidth == width && viewHeight == height))
        {
            return;
        }

        viewWidth = width;
        viewHeight = height;
        presentReady.Set();
    }

    public void Bind(Action<IntPtr> attachChain, Action<Action> postToUi)
    {
        lock (decode)
        {
            attach = attachChain;
            post = postToUi;
            if (swapChain != IntPtr.Zero)
            {
                var chain = swapChain;
                post(() => attach(chain));
            }
        }
    }

    public void Submit(byte[] annexB, bool keyframe, int width, int height, ulong timestampUs)
    {
        if (annexB.Length < 4 || Volatile.Read(ref running) == 0)
        {
            return;
        }

        BoostPlayback();
        lock (inbox)
        {
            queue.Enqueue(new PendingFrame(annexB, keyframe, width, height, timestampUs));
        }

        ready.Set();
    }

    public void Ensure()
    {
        if (device != IntPtr.Zero)
        {
            return;
        }

        try
        {
            Mf.Startup();
            device = Mf.CreatePlaybackDevice();
            context = Com.ImmediateContext(device);
            Com.Protect(device);
            videoDevice = Com.Query(device, Mf.VideoDevice);
            videoContext = Com.Query(context, Mf.VideoContext);
            decoder = OpenH264();
            if (decoder == IntPtr.Zero)
            {
                return;
            }

            var attributes = Com.Attributes(decoder);
            asyncDecoder = attributes != IntPtr.Zero && Com.GetUint32(attributes, Mf.Async) == 1;
            if (asyncDecoder && attributes != IntPtr.Zero)
            {
                Com.SetUint32(attributes, Mf.AsyncUnlock, 1);
            }

            if (attributes != IntPtr.Zero)
            {
                Com.SetUint32(attributes, LowLatency, 1);
            }

            if (attributes != IntPtr.Zero)
            {
                Com.SetUint32(attributes, Mf.BindFlags, 0x208);
                Com.Release(attributes);
            }

            manager = Mf.CreateDeviceManager(device, out managerToken);
            Com.SetManager(decoder, manager);
        }
        catch (DesktopException)
        {
            ReleaseDecoder();
        }
    }

    bool Show(PendingFrame frame)
    {
        var annexB = frame.Bytes;
        var keyframe = frame.Keyframe;
        var width = frame.Width;
        var height = frame.Height;
        Ensure();
        picture = null;
        if (decoder == IntPtr.Zero || annexB.Length < 4)
        {
            return false;
        }

        var units = AnnexB.Units(annexB);
        if (units.Count == 0)
        {
            return false;
        }

        var sets = units.Where(unit =>
        {
            var kind = AnnexB.Kind(unit);
            return kind == 7 || kind == 8;
        }).ToArray();
        if (sets.Length > 0)
        {
            keyframe = true;
        }

        if (width <= 0 || height <= 0)
        {
            var sps = sets.FirstOrDefault(unit => AnnexB.Kind(unit) == 7);
            if (sps is not null && TrySpsSize(sps, out var parsedWidth, out var parsedHeight))
            {
                width = parsedWidth;
                height = parsedHeight;
            }
        }

        if (keyframe && sets.Length > 0 && !prepared)
        {
            if (width <= 0 || height <= 0)
            {
                return false;
            }

            lengthMode = !Prepare(width, height, sets, annex: true) && Prepare(width, height, sets, annex: false);
            if (!prepared)
            {
                return false;
            }
        }
        else if (!prepared)
        {
            return false;
        }

        var slices = units.Where(unit =>
        {
            var kind = AnnexB.Kind(unit);
            return kind != 6 && kind != 7 && kind != 8 && kind != 9;
        }).ToArray();
        var bitstream = lengthMode ? LengthPrefixed(sets, slices) : annexB;
        if (bitstream.Length == 0)
        {
            return false;
        }

        var buffer = Mf.CreateMemory(bitstream);
        var sample = Mf.CreateSample(buffer);
        Com.Release(buffer);
        try
        {
            const long duration = 166_667;
            // The capture time from the phone rides through the decoder, so each picture can be shown on its own beat.
            Com.SetSampleTime(sample, frame.TimestampUs > 0 ? (long)frame.TimestampUs * 10 : mediaTime);
            Com.SetSampleDuration(sample, duration);
            mediaTime += duration;
            if (keyframe)
            {
                Com.SetUint32(sample, Mf.CleanPoint, 1);
            }

            if (asyncDecoder)
            {
                // The decoder asks for input and offers output on its own schedule. Every request is counted,
                // so a picture it offers while this waits for an input request is still collected.
                if (!WaitInput(width, height))
                {
                    return false;
                }

                if (Com.ProcessInput(decoder, sample) < 0)
                {
                    // A count left over from before a flush. The decoder sends a fresh request when it is ready.
                    needInput = 0;
                    return false;
                }

                needInput--;
            }
            else
            {
                var hr = Com.ProcessInput(decoder, sample);
                if (hr == NotAccepting)
                {
                    TakeOutputs(width, height);
                    hr = Com.ProcessInput(decoder, sample);
                }

                if (hr < 0)
                {
                    return false;
                }
            }
        }
        finally
        {
            Com.Release(sample);
        }

        if (asyncDecoder)
        {
            CountEvents(OutputWaitMilliseconds, stopOnOutput: true);
        }

        return TakeOutputs(width, height) > 0;
    }

    const int NotAccepting = unchecked((int)0xC00D36B5);
    const int OutputWaitMilliseconds = 20;
    int needInput;
    int haveOutput;

    bool WaitInput(int width, int height)
    {
        var until = Environment.TickCount64 + 250;
        while (true)
        {
            CountEvents(0, stopOnOutput: false);
            if (haveOutput > 0)
            {
                TakeOutputs(width, height);
            }

            if (needInput > 0)
            {
                return true;
            }

            if (Environment.TickCount64 >= until || Volatile.Read(ref running) == 0)
            {
                return false;
            }

            Thread.Sleep(1);
        }
    }

    void CountEvents(int waitMilliseconds, bool stopOnOutput)
    {
        var events = Com.Query(decoder, Mf.EventGenerator);
        if (events == IntPtr.Zero)
        {
            return;
        }

        try
        {
            var until = Environment.TickCount64 + waitMilliseconds;
            while (true)
            {
                var mediaEvent = Com.GetEvent(events);
                if (mediaEvent == IntPtr.Zero)
                {
                    if ((stopOnOutput && haveOutput > 0) || Environment.TickCount64 >= until)
                    {
                        return;
                    }

                    Thread.Sleep(1);
                    continue;
                }

                try
                {
                    var type = Com.EventType(mediaEvent);
                    if (type == 601)
                    {
                        needInput++;
                    }
                    else if (type == 602)
                    {
                        haveOutput++;
                    }
                }
                finally
                {
                    Com.Release(mediaEvent);
                }
            }
        }
        finally
        {
            Com.Release(events);
        }
    }

    int TakeOutputs(int width, int height)
    {
        var taken = 0;
        while (!asyncDecoder || haveOutput > 0)
        {
            if (asyncDecoder)
            {
                haveOutput--;
            }

            var output = Com.ProcessDecoderOutput(decoder);
            if (output == IntPtr.Zero)
            {
                break;
            }

            try
            {
                if (Deliver(output, width, height))
                {
                    taken++;
                }
            }
            finally
            {
                Com.Release(output);
            }
        }

        return taken;
    }

    bool Deliver(IntPtr output, int width, int height)
    {
        var texture = TextureOf(output, out var slice);
        if (texture == IntPtr.Zero)
        {
            return ReadMemory(output, width, height);
        }


        // Apps that use Nexus Camera get each picture as soon as it is decoded, without the preview's pacing delay.
        QueueVirtual(texture, slice);

        if (Volatile.Read(ref preview) == 0)
        {
            Com.Release(ref texture);
            if (width > 0 && height > 0)
            {
                pictureWidth = width;
                pictureHeight = height;
            }

            return true;
        }

        var shown = CopyForPreview(texture, slice);
        Com.Release(ref texture);
        if (shown == IntPtr.Zero)
        {
            return false;
        }

        var captured = Com.GetSampleTime(output);
        var now = NowMs();
        lock (frameLock)
        {
            pictures.Enqueue((shown, captured > 0 ? pacer.Due(now, captured / 10_000.0) : now));
            while (pictures.Count > MaxQueuedPictures)
            {
                ReturnSpareLocked(pictures.Dequeue().Texture);
            }
        }

        if (width > 0 && height > 0)
        {
            pictureWidth = width;
            pictureHeight = height;
        }

        presentReady.Set();
        return true;
    }

    public void Reset()
    {
        lock (inbox)
        {
            queue.Clear();
        }

        lock (decode)
        {
            ResetDecoder();
        }
    }

    public void Dispose()
    {
        Volatile.Write(ref running, 0);
        ready.Set();
        presentReady.Set();
        shareReady.Set();
        worker.Join(TimeSpan.FromSeconds(1));
        presenter.Join(TimeSpan.FromSeconds(1));
        sharer.Join(TimeSpan.FromSeconds(1));
        lock (decode)
        {
            ReleaseAll();
        }

        if (timerRaised)
        {
            timeEndPeriod(1);
            timerRaised = false;
        }

        if (priorityRaised)
        {
            SetPriorityClass(GetCurrentProcess(), previousPriority == 0 ? 0x20 : previousPriority);
            priorityRaised = false;
        }

        CloseVirtualCamera();
    }

    void Pump()
    {
        BoostPlayback();
        while (Volatile.Read(ref running) != 0)
        {
            PendingFrame? frame = null;
            lock (inbox)
            {
                if (queue.Count > 0)
                {
                    frame = queue.Dequeue();
                }
            }

            if (frame is null)
            {
                ready.WaitOne(30);
                continue;
            }

            lock (decode)
            {
                if (Volatile.Read(ref running) == 0)
                {
                    return;
                }

                Show(frame);
            }
        }
    }

    void PresentLoop()
    {
        BoostPlayback();
        var current = IntPtr.Zero;
        try
        {
            while (Volatile.Read(ref running) != 0)
            {
                if (Volatile.Read(ref preview) == 0)
                {
                    if (current != IntPtr.Zero)
                    {
                        Com.Release(ref current);
                    }

                    presentReady.WaitOne(100);
                    continue;
                }

                var waiting = false;
                lock (frameLock)
                {
                    waiting = pictures.Count == 0 && current == IntPtr.Zero;
                }

                if (waiting)
                {
                    presentReady.WaitOne(30);
                    continue;
                }

                // Each picture waits for its own time from the pacer. Without one, the last picture is shown again
                // so a resized window still gets drawn.
                double wait;
                lock (frameLock)
                {
                    wait = pictures.Count > 0 ? pictures.Peek().Due - NowMs() : 16;
                }

                if (wait > 0.5)
                {
                    presentReady.WaitOne(TimeSpan.FromMilliseconds(Math.Min(wait, 16)));
                    if (Volatile.Read(ref running) == 0)
                    {
                        return;
                    }

                    lock (frameLock)
                    {
                        if (pictures.Count > 0 && pictures.Peek().Due - NowMs() > 0.5)
                        {
                            continue;
                        }
                    }
                }

                lock (frameLock)
                {
                    if (pictures.Count > 0)
                    {
                        var next = pictures.Dequeue().Texture;
                        if (current != IntPtr.Zero)
                        {
                            ReturnSpareLocked(current);
                        }

                        current = next;
                    }
                }

                if (current == IntPtr.Zero)
                {
                    continue;
                }

                bool presented;
                lock (surface)
                {
                    presented = PresentTexture(current);
                }

                if (!presented)
                {
                    presentReady.WaitOne(15);
                }
            }
        }
        finally
        {
            if (current != IntPtr.Zero)
            {
                Marshal.Release(current);
            }
        }
    }

    [ThreadStatic] static bool playbackBoosted;

    static void BoostPlayback()
    {
        if (playbackBoosted)
        {
            return;
        }

        playbackBoosted = true;
        AvSetMmThreadCharacteristics("Playback", out _);
        SetThreadPriority(GetCurrentThread(), 2);
    }

    void ResetDecoder()
    {
        needInput = 0;
        haveOutput = 0;
        prepared = false;
        lengthMode = false;
        decoderStarted = false;
        mediaTime = 0;
        pictureWidth = 0;
        pictureHeight = 0;
        picture = null;
        ReleasePictures();
        lock (surface)
        {
            Com.Release(ref colorTarget);
            Com.Release(ref pictureStaging);
        }

        ReleaseShare();
        if (decoder != IntPtr.Zero)
        {
            Com.Message(decoder, 0, IntPtr.Zero);
        }
    }

    void ReleaseAll()
    {
        lock (surface)
        {
            ReleaseEverything();
        }
    }

    void ReleaseEverything()
    {
        if (decoder != IntPtr.Zero)
        {
            Com.Message(decoder, 0x10000002, IntPtr.Zero);
            Com.Message(decoder, 0, IntPtr.Zero);
            Com.Message(decoder, 0x10000001, IntPtr.Zero);
            Com.Message(decoder, 0x10000004, IntPtr.Zero);
        }

        ReleasePictures();
        Com.Release(ref colorTarget);
        Com.Release(ref pictureStaging);
        ReleaseShare();
        ReleaseProcessor();
        ReleaseDecoder();
        if (context != IntPtr.Zero)
        {
            Com.Flush(context);
        }

        Com.Release(ref videoContext);
        Com.Release(ref videoDevice);
        Com.Release(ref context);
        Com.Release(ref swapChain);
        Com.Release(ref device);
    }

    static IntPtr OpenH264()
    {
        var hardware = Mf.ActivateFirst(Mf.DecoderCategory, H264, Mf.Nv12) ?? Mf.ActivateFirst(Mf.DecoderCategory, H264, Guid.Empty);
        if (hardware is IntPtr ready && ready != IntPtr.Zero)
        {
            return ready;
        }

        return Mf.ActivateFirst(Mf.DecoderCategory, H264, Mf.Nv12, 0x3F) ?? IntPtr.Zero;
    }

    bool Prepare(int width, int height, byte[][] sets, bool annex)
    {
        if (width <= 0 || height <= 0 || prepared)
        {
            return prepared;
        }

        var input = Mf.VideoType(H264, width, height, 0);
        var header = annex ? AnnexHeader(sets) : AvcHeader(sets);
        if (header.Length > 0)
        {
            Com.SetBlob(input, Mf.SequenceHeader, header);
        }

        var output = Mf.VideoType(Mf.Nv12, width, height, 0);
        try
        {
            var inputHr = Com.SetType(decoder, 15, input);
            var outputHr = Com.SetType(decoder, 16, output);
            if (inputHr < 0 || outputHr < 0)
            {
                Com.SetType(decoder, 15, IntPtr.Zero);
                Com.SetType(decoder, 16, IntPtr.Zero);
                return false;
            }

            if (!decoderStarted)
            {
                Com.Message(decoder, 0x10000000, IntPtr.Zero);
                Com.Message(decoder, 0x10000003, IntPtr.Zero);
                decoderStarted = true;
            }

            prepared = true;
            pictureWidth = width;
            pictureHeight = height;
            return true;
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
        }
    }

    void ReleasePictures()
    {
        lock (frameLock)
        {
            while (pictures.Count > 0)
            {
                var frame = pictures.Dequeue().Texture;
                Com.Release(ref frame);
            }

            while (spareFrames.Count > 0)
            {
                var spare = spareFrames.Pop();
                Com.Release(ref spare);
            }

            pacer.Reset();
        }
    }

    bool PresentTexture(IntPtr shown)
    {
        if (!Com.TextureSize(shown, out var width, out var height, out var format) || format != 103)
        {
            return false;
        }

        if (!SameDevice(shown))
        {
            return false;
        }

        var pictureW = pictureWidth > 0 && pictureWidth <= width ? pictureWidth : width;
        var pictureH = pictureHeight > 0 && pictureHeight <= height ? pictureHeight : height;
        var targetW = viewWidth > 0 ? viewWidth : pictureW;
        var targetH = viewHeight > 0 ? viewHeight : pictureH;
        EnsureChain(targetW, targetH);
        if (swapChain == IntPtr.Zero)
        {
            return false;
        }

        if (chainWidth != targetW || chainHeight != targetH)
        {
            ReleaseProcessor();
            Com.Resize(swapChain, (uint)targetW, (uint)targetH);
            chainWidth = targetW;
            chainHeight = targetH;
        }

        EnsureProcessor(width, height, targetW, targetH);
        var target = Com.BackBuffer(swapChain);
        if (processor == IntPtr.Zero || target == IntPtr.Zero)
        {
            Com.Release(target);
            return false;
        }

        var input = IntPtr.Zero;
        var output = IntPtr.Zero;
        try
        {
            input = Com.CreateInputView(videoDevice, shown, processorEnum);
            output = Com.CreateOutputView(videoDevice, target, processorEnum);
            if (input == IntPtr.Zero || output == IntPtr.Zero)
            {
                return false;
            }

            var source = new DesktopCapture.Rect { Right = pictureW, Bottom = pictureH };
            var destination = Fit(pictureW, pictureH, targetW, targetH);
            Com.SetRect(videoContext, 30, processor, 0, 1, source);
            Com.SetRect(videoContext, 31, processor, 0, 1, destination);
            Com.Blt(videoContext, processor, output, input);
            Com.Flush(context);
            // Without sync the compositor kept only the newest picture at each pass. Two to six frames a second
            // never reached the screen and their neighbours stayed twice as long, so 30 fps looked jerky.
            Com.PresentOnRefresh(swapChain);
            pictureWidth = pictureW;
            pictureHeight = pictureH;
            return true;
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
            Com.Release(target);
        }
    }

    void OpenVirtualCamera()
    {
        lock (virtualCamera)
        {
            if (Volatile.Read(ref running) == 0 || virtualCameraOpen)
            {
                return;
            }

            try
            {
                NexusCamera.Open();
                virtualCameraOpen = true;
            }
            catch (Exception)
            {
            }
        }
    }

    void CloseVirtualCamera()
    {
        lock (virtualCamera)
        {
            if (!virtualCameraOpen)
            {
                return;
            }

            virtualCameraOpen = false;
            try
            {
                NexusCamera.Close();
            }
            catch (Exception)
            {
            }
        }
    }

    /// Decode thread. Queues a GPU copy of the picture into a free staging slot and wakes the share thread.
    /// Nothing here waits for the GPU, so the next picture is decoded right away.
    void QueueVirtual(IntPtr texture, uint slice)
    {
        if (!virtualCameraOpen || !Com.TextureSize(texture, out var width, out var height, out var format) || format != 103)
        {
            return;
        }

        var pictureW = (pictureWidth > 0 && pictureWidth <= width ? pictureWidth : width) & ~1;
        var pictureH = (pictureHeight > 0 && pictureHeight <= height ? pictureHeight : height) & ~1;
        if (pictureW < 2 || pictureH < 2)
        {
            return;
        }

        // The camera frame follows the phone: upright for an upright picture, on its side for one on its side.
        var (frameW, frameH) = CameraFit.Frame(pictureW, pictureH);
        var exact = pictureW == frameW && pictureH == frameH;
        var fitted = !exact && !fitBroken ? FitForCamera(texture, slice, width, height, pictureW, pictureH) : IntPtr.Zero;
        var slotW = exact || fitted != IntPtr.Zero ? frameW : pictureW;
        var slotH = exact || fitted != IntPtr.Zero ? frameH : pictureH;
        var slot = ring.Free();
        if (slot < 0)
        {
            return;
        }

        if (shareSlots[slot] == IntPtr.Zero || slotWidth[slot] != slotW || slotHeight[slot] != slotH)
        {
            Com.Release(ref shareSlots[slot]);
            shareSlots[slot] = Com.CreateStagingTexture(device, slotW, slotH, 103);
            slotWidth[slot] = slotW;
            slotHeight[slot] = slotH;
        }

        var staging = shareSlots[slot];
        if (staging == IntPtr.Zero)
        {
            return;
        }

        if (fitted != IntPtr.Zero)
        {
            Com.CopyResource(context, staging, fitted);
        }
        else
        {
            Com.CopyBox(context, staging, texture, slice, pictureW, pictureH);
        }

        Com.Flush(context);
        ring.Publish(slot);
        shareReady.Set();
    }

    /// Scales a picture that is not exactly 1080×1920 or 1920×1080 into the camera frame of its shape on the GPU, with black bars.
    /// Returns the fitted NV12 texture, or zero when this GPU cannot, and then NexusCamera.dll letterboxes on the CPU.
    IntPtr FitForCamera(IntPtr texture, uint slice, int width, int height, int pictureW, int pictureH)
    {
        var input = IntPtr.Zero;
        var output = IntPtr.Zero;
        try
        {
            var (frameW, frameH) = CameraFit.Frame(pictureW, pictureH);
            if (fitTarget != IntPtr.Zero && (fitOutWidth != frameW || fitOutHeight != frameH))
            {
                // The phone was turned: the frame changes shape, and the processor with it.
                ReleaseFit(keepTarget: false);
            }

            if (fitTarget == IntPtr.Zero)
            {
                fitOutWidth = frameW;
                fitOutHeight = frameH;
                fitTarget = Com.CreateColorTexture(device, frameW, frameH, 103, 0x20);
                if (fitTarget == IntPtr.Zero)
                {
                    fitBroken = true;
                    return IntPtr.Zero;
                }
            }

            if (fitProcessor == IntPtr.Zero || fitInWidth != width || fitInHeight != height)
            {
                ReleaseFit(keepTarget: true);
                var desc = new ContentDesc
                {
                    InputFpsNum = 60,
                    InputFpsDen = 1,
                    InputWidth = (uint)width,
                    InputHeight = (uint)height,
                    OutputFpsNum = 60,
                    OutputFpsDen = 1,
                    OutputWidth = (uint)frameW,
                    OutputHeight = (uint)frameH,
                };
                var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<ContentDesc>());
                Marshal.StructureToPtr(desc, pointer, false);
                try
                {
                    fitEnum = Com.CreateEnumerator(videoDevice, pointer);
                    fitProcessor = Com.CreateProcessor(videoDevice, fitEnum);
                }
                finally
                {
                    Marshal.FreeHGlobal(pointer);
                }

                Com.SetOutputBlack(videoContext, fitProcessor);
                fitInWidth = width;
                fitInHeight = height;
            }

            input = Com.CreateInputView(videoDevice, texture, fitEnum, slice);
            output = Com.CreateOutputView(videoDevice, fitTarget, fitEnum);
            var (left, top, right, bottom) = CameraFit.Into(pictureW, pictureH);
            Com.SetRect(videoContext, 30, fitProcessor, 0, 1, new DesktopCapture.Rect { Right = pictureW, Bottom = pictureH });
            Com.SetRect(videoContext, 31, fitProcessor, 0, 1, new DesktopCapture.Rect { Left = left, Top = top, Right = right, Bottom = bottom });
            Com.Blt(videoContext, fitProcessor, output, input);
            return fitTarget;
        }
        catch (DesktopException)
        {
            fitBroken = true;
            ReleaseFit(keepTarget: false);
            return IntPtr.Zero;
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
        }
    }

    void ReleaseFit(bool keepTarget)
    {
        Com.Release(ref fitProcessor);
        Com.Release(ref fitEnum);
        fitInWidth = 0;
        fitInHeight = 0;
        if (!keepTarget)
        {
            Com.Release(ref fitTarget);
        }
    }

    /// Share thread. Maps the newest filled slot once the GPU copy has finished and hands it to Nexus Camera.
    void ShareLoop()
    {
        BoostPlayback();
        while (Volatile.Read(ref running) != 0)
        {
            shareReady.WaitOne(100);
            while (Volatile.Read(ref running) != 0)
            {
                var slot = ring.Take();
                if (slot < 0)
                {
                    break;
                }

                try
                {
                    lock (shareLock)
                    {
                        ReadSlot(slot);
                    }
                }
                finally
                {
                    ring.Done();
                }
            }
        }
    }

    void ReadSlot(int slot)
    {
        var staging = shareSlots[slot];
        var width = slotWidth[slot];
        var height = slotHeight[slot];
        if (staging == IntPtr.Zero || context == IntPtr.Zero)
        {
            return;
        }

        // Map without waiting, so the device lock is free for decoding and the preview while the copy finishes.
        var until = NowMs() + 100;
        IntPtr data;
        int rowPitch;
        while (!Com.TryMapRead(context, staging, out data, out rowPitch, out var stillDrawing))
        {
            if (!stillDrawing || NowMs() > until || Volatile.Read(ref running) == 0)
            {
                return;
            }

            Thread.Sleep(1);
        }

        try
        {
            NexusCamera.Frame(data, rowPitch, width, height);
        }
        finally
        {
            Com.Unmap(context, staging);
        }
    }

    void ReleaseShare()
    {
        lock (shareLock)
        {
            for (var slot = 0; slot < ShareRing.Slots; slot++)
            {
                Com.Release(ref shareSlots[slot]);
                slotWidth[slot] = 0;
                slotHeight[slot] = 0;
            }

            ring.Clear();
        }

        ReleaseFit(keepTarget: false);
        fitBroken = false;
    }

    /// Copies a decoded picture into a texture the preview owns, so the decoder can reuse its own at once.
    IntPtr CopyForPreview(IntPtr texture, uint slice)
    {
        if (!Com.TextureSize(texture, out var width, out var height, out var format) || format != 103)
        {
            return IntPtr.Zero;
        }

        var copy = IntPtr.Zero;
        lock (frameLock)
        {
            while (spareFrames.Count > 0 && copy == IntPtr.Zero)
            {
                var spare = spareFrames.Pop();
                if (Com.TextureSize(spare, out var spareW, out var spareH, out _) && spareW == width && spareH == height)
                {
                    copy = spare;
                }
                else
                {
                    Com.Release(ref spare);
                }
            }
        }

        if (copy == IntPtr.Zero)
        {
            copy = Com.CreateColorTexture(device, width, height, 103, previewBind);
            if (copy == IntPtr.Zero && previewBind != 0x8)
            {
                previewBind = 0x8;
                copy = Com.CreateColorTexture(device, width, height, 103, previewBind);
            }

            if (copy == IntPtr.Zero)
            {
                return IntPtr.Zero;
            }
        }

        Com.CopyBox(context, copy, texture, slice, width, height);
        Com.Flush(context);
        return copy;
    }

    /// Caller holds frameLock. Keeps a few textures for the next pictures and releases the rest.
    void ReturnSpareLocked(IntPtr texture)
    {
        if (texture == IntPtr.Zero)
        {
            return;
        }

        if (spareFrames.Count < MaxQueuedPictures + 2)
        {
            spareFrames.Push(texture);
            return;
        }

        Com.Release(ref texture);
    }

    void EnsureChain(int width, int height)
    {
        if (swapChain != IntPtr.Zero || attach is null || device == IntPtr.Zero || width <= 0 || height <= 0)
        {
            return;
        }

        IntPtr factory;
        try
        {
            factory = Mf.OpenFactory();
        }
        catch (DesktopException)
        {
            return;
        }

        try
        {
            swapChain = Com.CreateCompositionSwapChain(factory, device, (uint)width, (uint)height);
        }
        finally
        {
            Com.Release(factory);
        }

        if (swapChain == IntPtr.Zero)
        {
            return;
        }

        chainWidth = width;
        chainHeight = height;
        var chain = swapChain;
        var set = attach;
        post?.Invoke(() => set(chain));
    }

    static DesktopCapture.Rect Fit(int pictureW, int pictureH, int viewW, int viewH)
    {
        if (pictureW <= 0 || pictureH <= 0 || viewW <= 0 || viewH <= 0)
        {
            return new DesktopCapture.Rect { Right = viewW, Bottom = viewH };
        }

        var frameAspect = pictureW / (double)pictureH;
        var viewAspect = viewW / (double)viewH;
        var destW = frameAspect > viewAspect ? viewW : (int)Math.Round(viewH * frameAspect);
        var destH = frameAspect > viewAspect ? (int)Math.Round(viewW / frameAspect) : viewH;
        var left = Math.Max(0, (viewW - destW) / 2);
        var top = Math.Max(0, (viewH - destH) / 2);
        return new DesktopCapture.Rect { Left = left, Top = top, Right = left + destW, Bottom = top + destH };
    }

    // A burst after a stall is shown in order; beyond this many waiting pictures the oldest are skipped.
    const int MaxQueuedPictures = 8;

    static double NowMs() => System.Diagnostics.Stopwatch.GetTimestamp() * 1000.0 / System.Diagnostics.Stopwatch.Frequency;

    sealed record PendingFrame(byte[] Bytes, bool Keyframe, int Width, int Height, ulong TimestampUs);

    bool ReadMemory(IntPtr sample, int width, int height)
    {
        var buffer = Com.Contiguous(sample);
        if (buffer == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            if (!Com.Lock(buffer, out var data, out var length) || data == IntPtr.Zero)
            {
                return false;
            }

            try
            {
                if (width <= 0 || height <= 0)
                {
                    width = pictureWidth;
                    height = pictureHeight;
                }

                var stride = width;
                var needed = stride * height * 3 / 2;
                if (width <= 0 || height <= 0 || length < needed)
                {
                    return false;
                }

                var nv12 = new byte[length];
                Marshal.Copy(data, nv12, 0, (int)Math.Min(length, int.MaxValue));
                picture = Nv12ToBgra(nv12, width, height, stride);
                pictureWidth = width;
                pictureHeight = height;
                return true;
            }
            finally
            {
                Com.Unlock(buffer);
            }
        }
        finally
        {
            Com.Release(buffer);
        }
    }

    bool SameDevice(IntPtr texture)
    {
        var textureDevice = Com.ChildDevice(texture);
        if (textureDevice == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            if (textureDevice == device)
            {
                return true;
            }

            if (manager != IntPtr.Zero)
            {
                Com.ResetDevice(manager, device, managerToken);
            }

            return false;
        }
        finally
        {
            Com.Release(textureDevice);
        }
    }

    void EnsureProcessor(int inWidth, int inHeight, int outWidth, int outHeight)
    {
        if (processor != IntPtr.Zero && processorEnum != IntPtr.Zero && processorInWidth == inWidth && processorInHeight == inHeight && processorOutWidth == outWidth && processorOutHeight == outHeight)
        {
            return;
        }

        ReleaseProcessor();
        var desc = new ContentDesc
        {
            InputFpsNum = 60,
            InputFpsDen = 1,
            InputWidth = (uint)inWidth,
            InputHeight = (uint)inHeight,
            OutputFpsNum = 60,
            OutputFpsDen = 1,
            OutputWidth = (uint)outWidth,
            OutputHeight = (uint)outHeight,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<ContentDesc>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            processorEnum = Com.CreateEnumerator(videoDevice, pointer);
            processor = Com.CreateProcessor(videoDevice, processorEnum);
            processorInWidth = inWidth;
            processorInHeight = inHeight;
            processorOutWidth = outWidth;
            processorOutHeight = outHeight;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    /// The decoded picture's texture and its slice. The hardware decoder writes every picture into one texture array,
    /// so slice 0 is just whichever picture last landed there: copying it showed old and repeated pictures.
    static IntPtr TextureOf(IntPtr sample, out uint slice)
    {
        slice = 0;
        var buffer = Com.Contiguous(sample);
        try
        {
            var dxgi = Com.Query(buffer, Mf.DxgiBuffer);
            if (dxgi == IntPtr.Zero)
            {
                return IntPtr.Zero;
            }

            try
            {
                slice = Com.SubresourceIndex(dxgi);
                return Com.GetResource(dxgi, Mf.Texture2D);
            }
            finally
            {
                Com.Release(dxgi);
            }
        }
        finally
        {
            Com.Release(buffer);
        }
    }

    void ReleaseProcessor()
    {
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        processorInWidth = 0;
        processorInHeight = 0;
        processorOutWidth = 0;
        processorOutHeight = 0;
    }

    void ReleaseDecoder()
    {
        needInput = 0;
        haveOutput = 0;
        Com.Release(ref decoder);
        Com.Release(ref manager);
    }

    static byte[] AnnexHeader(byte[][] sets)
    {
        var header = new List<byte>();
        foreach (var set in sets)
        {
            header.AddRange(new byte[] { 0, 0, 0, 1 });
            header.AddRange(set);
        }

        return header.ToArray();
    }

    static byte[] AvcHeader(byte[][] sets)
    {
        var sps = sets.FirstOrDefault(unit => AnnexB.Kind(unit) == 7);
        var pps = sets.FirstOrDefault(unit => AnnexB.Kind(unit) == 8);
        if (sps is null || pps is null || sps.Length < 4)
        {
            return Array.Empty<byte>();
        }

        var header = new byte[11 + sps.Length + pps.Length];
        header[0] = 1;
        header[1] = sps[1];
        header[2] = sps[2];
        header[3] = sps[3];
        header[4] = 0xff;
        header[5] = 0xe1;
        header[6] = (byte)(sps.Length >> 8);
        header[7] = (byte)sps.Length;
        sps.CopyTo(header.AsSpan(8));
        var ppsAt = 8 + sps.Length;
        header[ppsAt] = 1;
        header[ppsAt + 1] = (byte)(pps.Length >> 8);
        header[ppsAt + 2] = (byte)pps.Length;
        pps.CopyTo(header.AsSpan(ppsAt + 3));
        return header;
    }

    static byte[] LengthPrefixed(byte[][] sets, byte[][] slices)
    {
        var all = sets.Concat(slices).Where(unit => unit.Length > 0).ToArray();
        var size = all.Sum(unit => 4 + unit.Length);
        var output = new byte[size];
        var offset = 0;
        foreach (var unit in all)
        {
            output[offset] = (byte)(unit.Length >> 24);
            output[offset + 1] = (byte)(unit.Length >> 16);
            output[offset + 2] = (byte)(unit.Length >> 8);
            output[offset + 3] = (byte)unit.Length;
            offset += 4;
            unit.CopyTo(output.AsSpan(offset));
            offset += unit.Length;
        }

        return output;
    }

    static byte[] Nv12ToBgra(byte[] nv12, int width, int height, int stride)
    {
        var bgra = new byte[width * height * 4];
        var uv = stride * height;
        for (var y = 0; y < height; y++)
        {
            var yRow = y * stride;
            var uvRow = uv + (y / 2) * stride;
            var outRow = y * width * 4;
            for (var x = 0; x < width; x++)
            {
                var luma = nv12[yRow + x];
                var uvIndex = uvRow + (x & ~1);
                var u = nv12[uvIndex] - 128;
                var v = nv12[uvIndex + 1] - 128;
                var c = luma - 16;
                var r = (298 * c + 409 * v + 128) >> 8;
                var g = (298 * c - 100 * u - 208 * v + 128) >> 8;
                var b = (298 * c + 516 * u + 128) >> 8;
                var pixel = outRow + x * 4;
                bgra[pixel] = (byte)Math.Clamp(b, 0, 255);
                bgra[pixel + 1] = (byte)Math.Clamp(g, 0, 255);
                bgra[pixel + 2] = (byte)Math.Clamp(r, 0, 255);
                bgra[pixel + 3] = 255;
            }
        }

        return bgra;
    }

    static bool TrySpsSize(byte[] sps, out int width, out int height)
    {
        width = 0;
        height = 0;
        try
        {
            var rbsp = new List<byte>(sps.Length);
            for (var index = 1; index < sps.Length; index++)
            {
                if (index + 2 < sps.Length && sps[index] == 0 && sps[index + 1] == 0 && sps[index + 2] == 3)
                {
                    rbsp.Add(0);
                    rbsp.Add(0);
                    index += 2;
                    continue;
                }

                rbsp.Add(sps[index]);
            }

            var bits = new BitReader(rbsp.ToArray());
            var profile = bits.U(8);
            bits.U(8);
            bits.U(8);
            bits.Ue();
            if (profile is 100 or 110 or 122 or 244 or 44 or 83 or 86 or 118 or 128 or 138 or 139 or 134 or 135)
            {
                var chroma = bits.Ue();
                if (chroma == 3)
                {
                    bits.U(1);
                }

                bits.Ue();
                bits.Ue();
                bits.U(1);
                if (bits.U(1) == 1)
                {
                    return false;
                }
            }

            bits.Ue();
            var order = bits.Ue();
            if (order == 0)
            {
                bits.Ue();
            }
            else if (order == 1)
            {
                bits.U(1);
                bits.Se();
                bits.Se();
                var cycles = (int)bits.Ue();
                for (var index = 0; index < cycles; index++)
                {
                    bits.Se();
                }
            }

            bits.Ue();
            bits.U(1);
            var mbWidth = (int)bits.Ue() + 1;
            var mbHeight = (int)bits.Ue() + 1;
            var frameOnly = bits.U(1) == 1;
            if (!frameOnly)
            {
                bits.U(1);
            }

            bits.U(1);
            var crop = bits.U(1) == 1;
            var cropX = 0;
            var cropY = 0;
            if (crop)
            {
                var left = (int)bits.Ue();
                var right = (int)bits.Ue();
                var top = (int)bits.Ue();
                var bottom = (int)bits.Ue();
                cropX = (left + right) * 2;
                cropY = (top + bottom) * 2;
            }

            width = mbWidth * 16 - cropX;
            height = mbHeight * 16 * (frameOnly ? 1 : 2) - cropY;
            return width > 0 && height > 0;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ContentDesc
    {
        public uint InputFrameFormat;
        public uint InputFpsNum;
        public uint InputFpsDen;
        public uint InputWidth;
        public uint InputHeight;
        public uint OutputFpsNum;
        public uint OutputFpsDen;
        public uint OutputWidth;
        public uint OutputHeight;
        public uint Usage;
    }

    [DllImport("winmm")]
    static extern uint timeBeginPeriod(uint period);

    [DllImport("winmm")]
    static extern uint timeEndPeriod(uint period);

    [DllImport("kernel32")]
    static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32")]
    static extern IntPtr GetCurrentThread();

    [DllImport("kernel32")]
    static extern uint GetPriorityClass(IntPtr process);

    [DllImport("kernel32")]
    static extern bool SetPriorityClass(IntPtr process, uint priorityClass);

    [DllImport("kernel32")]
    static extern bool SetThreadPriority(IntPtr thread, int priority);

    [DllImport("avrt.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr AvSetMmThreadCharacteristics(string taskName, out uint taskIndex);

    sealed class BitReader
    {
        readonly byte[] bytes;
        int bit;

        public BitReader(byte[] bytes) => this.bytes = bytes;

        public uint U(int count)
        {
            uint value = 0;
            for (var index = 0; index < count; index++)
            {
                var position = bit++;
                var byteIndex = position >> 3;
                if (byteIndex >= bytes.Length)
                {
                    throw new InvalidOperationException();
                }

                var shift = 7 - (position & 7);
                value = (value << 1) | (uint)((bytes[byteIndex] >> shift) & 1);
            }

            return value;
        }

        public uint Ue()
        {
            var zeros = 0;
            while (U(1) == 0)
            {
                zeros++;
                if (zeros > 31)
                {
                    throw new InvalidOperationException();
                }
            }

            return zeros == 0 ? 0 : ((1u << zeros) - 1) + U(zeros);
        }

        public int Se()
        {
            var code = Ue();
            var magnitude = (int)((code + 1) >> 1);
            return (code & 1) == 0 ? -magnitude : magnitude;
        }
    }
}
