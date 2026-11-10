using System.Buffers.Binary;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class EncodedFrame
{
    public required byte[] Payload { get; init; }
    public required bool Keyframe { get; init; }
    public required bool Picture { get; init; }
    public required ushort Width { get; init; }
    public required ushort Height { get; init; }
}

public sealed class DesktopCapture : IDisposable
{
    readonly object gate = new();
    readonly object draw = new();
    readonly AutoResetEvent encodeReady = new(false);
    readonly DesktopCursor cursor = new();
    readonly DesktopWgc composed = new();
    bool composedFresh;
    IntPtr device;
    IntPtr context;
    IntPtr duplication;
    IntPtr output1;
    IntPtr nv12;
    IntPtr nv12Spare;
    IntPtr nv12Third;
    IntPtr shown;
    IntPtr held;
    IntPtr queuedHeld;
    int encoderDepth;
    int published;
    int taken;
    bool newer;
    long urgentUntil;
    IntPtr videoDevice;
    IntPtr videoContext;
    IntPtr processor;
    IntPtr processorEnum;
    IntPtr encoder;
    IntPtr manager;
    int processorInWidth;
    int processorInHeight;
    bool running = true;
    bool forceKeyframe = true;
    long keyframeAskedAt;
    long lastViewerKeyframe;
    bool haveFrame;
    bool asyncEncoder;
    bool encoderStarted;
    bool pendingInput;
    bool pendingOutput;
    readonly ManualResetEventSlim eventDone = new(false);
    readonly AutoResetEvent feedReady = new(false);
    readonly object eventGate = new();
    Com.CallbackQi? callbackQi;
    Com.CallbackCount? callbackAdd;
    Com.CallbackCount? callbackRelease;
    Com.CallbackParams? callbackParams;
    Com.CallbackInvoke? callbackInvoke;
    IntPtr callbackObject;
    IntPtr callbackVtable;
    IntPtr eventSource;
    readonly Queue<IntPtr> encoderEvents = new();
    int callbackRefs = 1;
    bool eventPending;
    bool eventFailed;
    int encodeMisses;
    long nextEncoderRetry;
    bool rateChanged;
    int framesPerSecond = 60;
    int refreshHz;
    int traceAcquired;
    int traceStored;
    int traceSkipped;
    int traceEncoded;
    int traceFail;
    long traceEncodeMs;
    long traceEncodeMax;
    long traceWindowStart;
    int tracePointer;
    int traceTimeout;
    long traceTimeoutMs;
    long traceAcquireMs;
    int traceStoreFail;
    int traceNoBuffer;
    long traceBlitMs;
    long traceBlitMax;
    int traceBlitCount;
    long traceQueueMs;
    long traceQueueMax;
    int traceQueueCount;
    long traceFlushMs;
    long traceFlushMax;
    int traceFlushCount;
    long traceWaitInMs;
    long traceWaitInMax;
    int traceWaitInCount;
    long traceWaitOutMs;
    long traceWaitOutMax;
    int traceWaitOutCount;
    long traceOutMs;
    long traceOutMax;
    int traceOutCount;
    long traceSendMs;
    long traceSendMax;
    int traceSendCount;
    int traceSendPackets;
    long traceSendBytes;
    uint traceFormat;
    int traceSkipNewer;
    int traceSkipDue;
    int traceSkipQueue;
    long traceHoldMs;
    long traceHoldMax;
    int traceHoldCount;
    long traceReadMs;
    long traceReadMax;
    int traceReadCount;
    long traceAccSum;
    int traceAccCount;
    int traceAccMax;
    long tracePrepMs;
    long tracePrepMax;
    int tracePrepCount;
    long traceInputMs;
    long traceInputMax;
    int traceInputCount;
    long traceLockMs;
    long traceLockMax;
    int traceLockCount;
    long traceBlockMs;
    long traceBlockMax;
    int traceBlockCount;
    int traceWakeFeed;
    long traceGapMs;
    long traceGapMax;
    int traceGapCount;
    long traceGrabMs;
    long traceGrabMax;
    int traceGrabCount;
    long traceCurMs;
    long traceCurMax;
    int traceCurCount;
    int traceUrgent;
    int traceFeedTry;
    int traceFeedOk;
    int traceFeedFail;
    int traceNeed601;
    int traceHave602;
    int traceSubmitted;
    int traceInputFail;
    int traceLastHr;
    int traceDepth2;
    int traceRejectSame;
    int traceRejectDepth;
    int traceMoves;
    long traceNewerMs;
    long traceNewerMax;
    int traceNewerCount;
    long newerTicks;
    string? pendingTrace;
    string? pendingTrace2;
    long lastPublishTicks;
    long lastFlushMs;
    bool timerRaised;
    byte[]? parameterSets;
    long lastTicks;
    long mediaTime;
    public int Width { get; }
    public int Height { get; }
    public DesktopRect Monitor { get; }

    public DesktopCapture(int framesPerSecond = 60, DesktopDisplay? display = null, int outputWidth = 0, int outputHeight = 0)
    {
        this.framesPerSecond = framesPerSecond >= 120 ? 120 : 60;
        Mf.Startup();
        Rect monitor;
        if (display is { Width: > 0, Height: > 0 } chosen)
        {
            monitor = new Rect { Left = chosen.X, Top = chosen.Y, Right = chosen.X + chosen.Width, Bottom = chosen.Y + chosen.Height };
        }
        else if (!TryPrimary(out monitor))
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        Monitor = new DesktopRect(monitor.Left, monitor.Top, monitor.Right - monitor.Left, monitor.Bottom - monitor.Top);
        if (outputWidth >= 2 && outputHeight >= 2)
        {
            Width = Math.Max(2, outputWidth & ~1);
            Height = Math.Max(2, outputHeight & ~1);
        }
        else
        {
            (Width, Height) = Scale((int)Monitor.Width, (int)Monitor.Height);
        }
        device = CreateDevice(monitor);
        context = Com.ImmediateContext(device);
        Com.Protect(device);
        duplication = Duplicate(monitor);
        refreshHz = DisplayHz();
        composed.TryStart(device, MonitorHandle(monitor), this.framesPerSecond);
        OpenEncoder();
        NvBoost.Release();
        // Default timer ticks are 15.6 ms, so an 8 ms frame at 120 cannot be scheduled.
        timerRaised = TimeBeginPeriod(1) == 0;
    }

    public void RequestKeyframe()
    {
        lock (gate)
        {
            forceKeyframe = true;
        }
    }

    public bool RequestKeyframeFromViewer()
    {
        lock (gate)
        {
            var now = Environment.TickCount64;
            if (now - lastViewerKeyframe < 1000)
            {
                return false;
            }

            lastViewerKeyframe = now;
            forceKeyframe = true;
            return true;
        }
    }

    public void SetFrameRate(int rate)
    {
        var next = rate >= 120 ? 120 : 60;
        lock (gate)
        {
            if (framesPerSecond == next)
            {
                return;
            }

            framesPerSecond = next;
            rateChanged = true;
        }

        composed.SetInterval(next);
    }

    public EncodedFrame? Grab(bool sending)
    {
        if (composed.Active)
        {
            cursor.Poll((int)Monitor.X, (int)Monitor.Y, Math.Max(1, (int)Monitor.Width), Math.Max(1, (int)Monitor.Height));
            composed.EnsureAnchor((int)Monitor.X, (int)Monitor.Y);
            composed.Nudge();
            GrabComposed(sending);
            if (composed.Stale())
            {
                composed.Restart();
            }

            return null;
        }

        if (!running || duplication == IntPtr.Zero)
        {
            return null;
        }

        var info = Marshal.AllocHGlobal(128);
        var acquired = false;
        var encode = false;
        var pointerOnly = false;
        var now = Stopwatch.GetTimestamp();
        long holdStarted = 0;
        IntPtr resource = IntPtr.Zero;
        try
        {
            var acquireStarted = Stopwatch.GetTimestamp();
            var hr = Com.Acquire(duplication, (uint)Math.Max(1, 1000 / Rate()), info, out resource);
            var acquireMs = ElapsedMs(acquireStarted);
            if (hr == unchecked((int)0x887A0027))
            {
                NoteTimeout(acquireMs);
                if (!PictureQueued())
                {
                    Publish(sending, Stopwatch.GetTimestamp());
                }

                return null;
            }

            if (hr == unchecked((int)0x887A0001))
            {
                Com.ReleaseFrame(duplication);
                return null;
            }

            if (hr == unchecked((int)0x887A0026))
            {
                Com.Release(duplication);
                duplication = Duplicate(new Rect { Left = (int)Monitor.X, Top = (int)Monitor.Y, Right = (int)(Monitor.X + Monitor.Width), Bottom = (int)(Monitor.Y + Monitor.Height) });
                return null;
            }

            if (hr < 0)
            {
                return null;
            }

            acquired = true;
            now = Stopwatch.GetTimestamp();
            holdStarted = now;
            var texture = resource == IntPtr.Zero ? IntPtr.Zero : Com.Query(resource, Mf.Texture2D);
            try
            {
                var readStarted = Stopwatch.GetTimestamp();
                cursor.Read(duplication, info);
                AddTime(ref traceReadMs, ref traceReadMax, ref traceReadCount, ElapsedMs(readStarted));
                if (texture == IntPtr.Zero)
                {
                    pointerOnly = true;
                    NotePointer();
                }
                else
                {
                    NoteAcquired(acquireMs);
                    var accumulated = Marshal.ReadInt32(info, 16);
                    NoteAccumulated(accumulated < 0 ? 0 : accumulated);
                    if (ShouldStore(now))
                    {
                        NoteStored();
                        if (Store(texture))
                        {
                            haveFrame = true;
                            if (PictureQueued())
                            {
                                NoteNewer();
                            }
                            else
                            {
                                var urgent = Urgent(now);
                                encode = sending && (urgent || Due(now));
                                if (urgent)
                                {
                                    NoteUrgent();
                                }
                            }
                        }
                    }
                    else
                    {
                        NoteSkipped();
                    }
                }
            }
            finally
            {
                if (texture != IntPtr.Zero)
                {
                    Com.Release(texture);
                }
            }
        }
        finally
        {
            if (resource != IntPtr.Zero)
            {
                Com.Release(resource);
            }

            if (acquired)
            {
                AddTime(ref traceHoldMs, ref traceHoldMax, ref traceHoldCount, ElapsedMs(holdStarted));
                Com.ReleaseFrame(duplication);
            }

            Marshal.FreeHGlobal(info);
        }

        if (pointerOnly)
        {
            Thread.Sleep(1);
        }

        if (encode)
        {
            Publish(sending, now);
        }

        return null;
    }

    void GrabComposed(bool sending)
    {
        if (!running)
        {
            return;
        }

        var started = Stopwatch.GetTimestamp();
        var got = composed.Consume(texture =>
        {
            var now = Stopwatch.GetTimestamp();
            NoteAcquired(ElapsedMs(started));
            if (!KeepComposed(texture))
            {
                return;
            }

            haveFrame = true;
            composedFresh = true;
            PublishReady(sending, now);
        });
        if (!got)
        {
            NoteTimeout(ElapsedMs(started));
            var now = Stopwatch.GetTimestamp();
            if (composedFresh)
            {
                PublishReady(sending, now);
            }
            else if (haveFrame && sending && Due(now) && !PictureQueued())
            {
                Publish(sending, now);
            }
        }

        if (composedFresh && sending && !Due(Stopwatch.GetTimestamp()))
        {
            var start = Stopwatch.GetTimestamp();
            var limit = Stopwatch.Frequency / 50;
            while (running && !Due(Stopwatch.GetTimestamp()) && Stopwatch.GetTimestamp() - start < limit)
            {
                Thread.SpinWait(50);
            }

            PublishReady(sending, Stopwatch.GetTimestamp());
        }
        else if (!got)
        {
            Thread.Sleep(1);
        }
    }

    bool KeepComposed(IntPtr texture)
    {
        if (!haveFrame)
        {
            if (!Store(texture))
            {
                return false;
            }

            NoteStored();
            return true;
        }

        var skipNewer = false;
        var queued = false;
        lock (gate)
        {
            if (newer)
            {
                skipNewer = true;
            }
            else
            {
                queued = published != taken;
            }
        }

        if (skipNewer)
        {
            NoteSkipNewer();
            return false;
        }

        if (queued && !EncoderBusy())
        {
            NoteSkipQueue();
            return false;
        }

        if (!Store(texture))
        {
            return false;
        }

        NoteStored();
        return true;
    }

    void PublishReady(bool sending, long now)
    {
        if (!composedFresh || !sending)
        {
            return;
        }

        if (!Due(now))
        {
            return;
        }

        if (PictureQueued())
        {
            NoteNewer();
            composedFresh = false;
            return;
        }

        composedFresh = false;
        Publish(sending, now);
    }

    public void ReleaseComposeAnchor()
    {
        composed.CloseAnchor();
    }

    public void PlacePointer(int x, int y) => cursor.Place(x, y, Monitor);

    public void ExpectChange()
    {
        lock (gate)
        {
            urgentUntil = Stopwatch.GetTimestamp() + Stopwatch.Frequency / 5;
        }
    }

    public void Wake() => encodeReady.Set();

    public EncodedFrame? EncodeNext()
    {
        if (!running)
        {
            return null;
        }

        int mine;
        lock (gate)
        {
            mine = published;
        }

        if (mine == taken && (!encodeReady.WaitOne(50) || !running))
        {
            return null;
        }

        lock (gate)
        {
            if (published == taken)
            {
                return null;
            }
        }

        ApplyRate();
        var frame = FinishEncode(Stopwatch.GetTimestamp());
        bool again;
        lock (gate)
        {
            taken = published;
            again = newer;
            newer = false;
        }

        if (again)
        {
            Publish(true, Stopwatch.GetTimestamp(), immediate: true);
        }

        return frame;
    }

    bool PictureQueued()
    {
        lock (gate)
        {
            return published != taken;
        }
    }

    bool ShouldStore(long now)
    {
        if (!haveFrame)
        {
            return true;
        }

        var queued = false;
        var skipNewer = false;
        lock (gate)
        {
            if (newer)
            {
                skipNewer = true;
            }
            else
            {
                queued = published != taken;
            }
        }

        if (skipNewer)
        {
            NoteSkipNewer();
            return false;
        }

        if (!Due(now))
        {
            NoteSkipDue();
            return false;
        }

        // The queued picture has not entered the encoder yet. Copying another one only replaces it.
        if (queued && !EncoderBusy())
        {
            NoteSkipQueue();
            return false;
        }

        return true;
    }

    bool EncoderBusy()
    {
        lock (draw)
        {
            return encoderDepth > 0;
        }
    }

    bool Urgent(long now)
    {
        lock (gate)
        {
            return urgentUntil != 0 && now < urgentUntil;
        }
    }

    void NoteNewer()
    {
        lock (gate)
        {
            newer = true;
            lastPublishTicks = Stopwatch.GetTimestamp();
            if (newerTicks == 0)
            {
                newerTicks = lastPublishTicks;
            }
        }

        feedReady.Set();
    }

    void Publish(bool sending, long now, bool immediate = false)
    {
        if (!sending || !haveFrame || (!immediate && !Due(now)))
        {
            return;
        }

        lock (gate)
        {
            published++;
            if (!immediate)
            {
                lastPublishTicks = Stopwatch.GetTimestamp();
            }
        }

        encodeReady.Set();
    }

    bool Due(long now)
    {
        int rate;
        long stamp;
        lock (gate)
        {
            rate = framesPerSecond;
            stamp = lastPublishTicks;
        }

        var interval = Stopwatch.Frequency / Math.Max(rate, 1);
        return stamp == 0 || now - stamp >= interval;
    }

    int Rate()
    {
        lock (gate)
        {
            return framesPerSecond;
        }
    }

    void ApplyRate()
    {
        lock (gate)
        {
            if (!rateChanged)
            {
                return;
            }

            rateChanged = false;
        }

        if (!encoderStarted && !RetryEncoder())
        {
            return;
        }

        try
        {
            lock (draw)
            {
                held = IntPtr.Zero;
                ReleaseEncoder();
                OpenEncoder();
            }

            lock (gate)
            {
                forceKeyframe = true;
            }
        }
        catch (DesktopException)
        {
            nextEncoderRetry = Stopwatch.GetTimestamp() + Stopwatch.Frequency;
        }
    }

    public DesktopPacket[] TakeCursor(uint session)
    {
        var update = cursor.Take(Width, Height, Monitor);
        return update is null ? Array.Empty<DesktopPacket>() : DesktopPacket.CursorPackets(session, update.Value);
    }

    public string? TakeTrace(long nowMs)
    {
        var depth = encoderDepth;
        lock (gate)
        {
            if (pendingTrace is not null)
            {
                var extra = pendingTrace;
                pendingTrace = pendingTrace2;
                pendingTrace2 = null;
                return extra;
            }

            if (traceWindowStart == 0)
            {
                traceWindowStart = nowMs;
                return null;
            }

            if (nowMs - traceWindowStart < 1000)
            {
                return null;
            }

            var line = "win " + Width + "x" + Height
                + " mode=" + framesPerSecond
                + " cap=" + composed.Label
                + " hz=" + refreshHz
                + " src=BGRA(" + traceFormat + ")->NV12"
                + " acquired=" + traceAcquired
                + " acquireAvgMs=" + Avg(traceAcquireMs, traceAcquired)
                + " pointer=" + tracePointer
                + " timeout=" + traceTimeout
                + " timeoutAvgMs=" + Avg(traceTimeoutMs, traceTimeout)
                + " stored=" + traceStored
                + " skipped=" + traceSkipped
                + " storeFail=" + traceStoreFail
                + " noBuffer=" + traceNoBuffer
                + " blitAvgMs=" + Avg(traceBlitMs, traceBlitCount)
                + " blitMaxMs=" + traceBlitMax
                + " encoded=" + traceEncoded
                + " fail=" + traceFail
                + " encodeAvgMs=" + Avg(traceEncodeMs, traceEncoded)
                + " encodeMaxMs=" + traceEncodeMax
                + " queueAvgMs=" + Avg(traceQueueMs, traceQueueCount)
                + " queueMaxMs=" + traceQueueMax
                + " flushAvgMs=" + Avg(traceFlushMs, traceFlushCount)
                + " flushMaxMs=" + traceFlushMax
                + " waitInAvgMs=" + Avg(traceWaitInMs, traceWaitInCount)
                + " waitInMaxMs=" + traceWaitInMax
                + " waitOutAvgMs=" + Avg(traceWaitOutMs, traceWaitOutCount)
                + " waitOutMaxMs=" + traceWaitOutMax
                + " outAvgMs=" + Avg(traceOutMs, traceOutCount)
                + " sendAvgMs=" + Avg(traceSendMs, traceSendCount)
                + " sendMaxMs=" + traceSendMax
                + " sendPkts=" + traceSendPackets
                + " sendBytes=" + traceSendBytes
                + " depth=" + depth;
            var detail = "win2"
                + " holdAvg=" + Avg(traceHoldMs, traceHoldCount)
                + " holdMax=" + traceHoldMax
                + " readAvg=" + Avg(traceReadMs, traceReadCount)
                + " readMax=" + traceReadMax
                + " accAvg=" + Avg(traceAccSum, traceAccCount)
                + " accMax=" + traceAccMax
                + " skipNew=" + traceSkipNewer
                + " skipDue=" + traceSkipDue
                + " skipQ=" + traceSkipQueue
                + " prepAvg=" + Avg(tracePrepMs, tracePrepCount)
                + " prepMax=" + tracePrepMax
                + " inAvg=" + Avg(traceInputMs, traceInputCount)
                + " inMax=" + traceInputMax
                + " lockAvg=" + Avg(traceLockMs, traceLockCount)
                + " lockMax=" + traceLockMax
                + " blockAvg=" + Avg(traceBlockMs, traceBlockCount)
                + " blockMax=" + traceBlockMax
                + " wake=" + traceWakeFeed
                + " gapAvg=" + Avg(traceGapMs, traceGapCount)
                + " gapMax=" + traceGapMax
                + " grabAvg=" + Avg(traceGrabMs, traceGrabCount)
                + " grabMax=" + traceGrabMax
                + " curAvg=" + Avg(traceCurMs, traceCurCount)
                + " curMax=" + traceCurMax
                + " urgent=" + traceUrgent;
            var third = "win3"
                + " feedTry=" + traceFeedTry
                + " feedOk=" + traceFeedOk
                + " feedFail=" + traceFeedFail
                + " same=" + traceRejectSame
                + " depthBlocked=" + traceRejectDepth
                + " need=" + traceNeed601
                + " have=" + traceHave602
                + " submitted=" + traceSubmitted
                + " inFail=" + traceInputFail
                + " hr=" + traceLastHr.ToString("X8")
                + " depth2=" + traceDepth2
                + " moves=" + traceMoves
                + " newerAvg=" + Avg(traceNewerMs, traceNewerCount)
                + " newerMax=" + traceNewerMax;
            traceStored = 0;
            traceSkipped = 0;
            traceEncoded = 0;
            traceFail = 0;
            traceEncodeMs = 0;
            traceEncodeMax = 0;
            tracePointer = 0;
            traceTimeout = 0;
            traceTimeoutMs = 0;
            traceAcquired = 0;
            traceAcquireMs = 0;
            traceStoreFail = 0;
            traceNoBuffer = 0;
            traceBlitMs = 0;
            traceBlitMax = 0;
            traceBlitCount = 0;
            traceQueueMs = 0;
            traceQueueMax = 0;
            traceQueueCount = 0;
            traceFlushMs = 0;
            traceFlushMax = 0;
            traceFlushCount = 0;
            traceWaitInMs = 0;
            traceWaitInMax = 0;
            traceWaitInCount = 0;
            traceWaitOutMs = 0;
            traceWaitOutMax = 0;
            traceWaitOutCount = 0;
            traceOutMs = 0;
            traceOutMax = 0;
            traceOutCount = 0;
            traceSendMs = 0;
            traceSendMax = 0;
            traceSendCount = 0;
            traceSendPackets = 0;
            traceSendBytes = 0;
            traceSkipNewer = 0;
            traceSkipDue = 0;
            traceSkipQueue = 0;
            traceHoldMs = 0;
            traceHoldMax = 0;
            traceHoldCount = 0;
            traceReadMs = 0;
            traceReadMax = 0;
            traceReadCount = 0;
            traceAccSum = 0;
            traceAccCount = 0;
            traceAccMax = 0;
            tracePrepMs = 0;
            tracePrepMax = 0;
            tracePrepCount = 0;
            traceInputMs = 0;
            traceInputMax = 0;
            traceInputCount = 0;
            traceLockMs = 0;
            traceLockMax = 0;
            traceLockCount = 0;
            traceBlockMs = 0;
            traceBlockMax = 0;
            traceBlockCount = 0;
            traceWakeFeed = 0;
            traceGapMs = 0;
            traceGapMax = 0;
            traceGapCount = 0;
            traceGrabMs = 0;
            traceGrabMax = 0;
            traceGrabCount = 0;
            traceCurMs = 0;
            traceCurMax = 0;
            traceCurCount = 0;
            traceUrgent = 0;
            traceFeedTry = 0;
            traceFeedOk = 0;
            traceFeedFail = 0;
            traceNeed601 = 0;
            traceHave602 = 0;
            traceSubmitted = 0;
            traceInputFail = 0;
            traceLastHr = 0;
            traceDepth2 = 0;
            traceRejectSame = 0;
            traceRejectDepth = 0;
            traceMoves = 0;
            traceNewerMs = 0;
            traceNewerMax = 0;
            traceNewerCount = 0;
            traceWindowStart = nowMs;
            pendingTrace = detail;
            pendingTrace2 = third;
            return line;
        }
    }

    public void NoteMove()
    {
        lock (gate)
        {
            traceMoves++;
        }
    }

    public void NoteLoop(long grabMilliseconds, long cursorMilliseconds)
    {
        AddTime(ref traceGrabMs, ref traceGrabMax, ref traceGrabCount, grabMilliseconds);
        AddTime(ref traceCurMs, ref traceCurMax, ref traceCurCount, cursorMilliseconds);
    }

    public void NoteSend(long milliseconds, int bytes, int packets)
    {
        AddTime(ref traceSendMs, ref traceSendMax, ref traceSendCount, milliseconds);
        lock (gate)
        {
            traceSendBytes += bytes;
            traceSendPackets += packets;
        }
    }

    void NoteSkipNewer()
    {
        lock (gate)
        {
            traceSkipNewer++;
        }
    }

    void NoteSkipDue()
    {
        lock (gate)
        {
            traceSkipDue++;
        }
    }

    void NoteSkipQueue()
    {
        lock (gate)
        {
            traceSkipQueue++;
        }
    }

    void NoteAccumulated(int frames)
    {
        lock (gate)
        {
            traceAccSum += frames;
            traceAccCount++;
            if (frames > traceAccMax)
            {
                traceAccMax = frames;
            }
        }
    }

    void NoteUrgent()
    {
        lock (gate)
        {
            traceUrgent++;
        }
    }

    void NoteAcquired(long milliseconds)
    {
        lock (gate)
        {
            traceAcquired++;
            traceAcquireMs += milliseconds;
        }
    }

    void NotePointer()
    {
        lock (gate)
        {
            tracePointer++;
        }
    }

    void NoteTimeout(long milliseconds)
    {
        lock (gate)
        {
            traceTimeout++;
            traceTimeoutMs += milliseconds;
        }
    }

    void NoteFormat(uint format)
    {
        lock (gate)
        {
            traceFormat = format;
        }
    }

    void NoteStoreFail()
    {
        lock (gate)
        {
            traceStoreFail++;
        }
    }

    void NoteNoBuffer()
    {
        lock (gate)
        {
            traceNoBuffer++;
        }
    }

    void AddTime(ref long sum, ref long max, ref int count, long milliseconds)
    {
        lock (gate)
        {
            sum += milliseconds;
            if (milliseconds > max)
            {
                max = milliseconds;
            }

            count++;
        }
    }

    static long Avg(long sum, int count) => count <= 0 ? 0 : sum / count;

    static long ElapsedMs(long started)
    {
        var ticks = Stopwatch.GetTimestamp() - started;
        return ticks <= 0 ? 0 : ticks * 1000 / Stopwatch.Frequency;
    }

    void NoteStored()
    {
        lock (gate)
        {
            traceStored++;
        }
    }

    void NoteSkipped()
    {
        lock (gate)
        {
            traceSkipped++;
        }
    }

    void NoteEncode(bool ok, long milliseconds)
    {
        lock (gate)
        {
            if (!ok)
            {
                traceFail++;
                return;
            }

            traceEncoded++;
            traceEncodeMs += milliseconds;
            if (milliseconds > traceEncodeMax)
            {
                traceEncodeMax = milliseconds;
            }
        }
    }

    EncodedFrame? FinishEncode(long now)
    {
        bool key;
        var started = Stopwatch.GetTimestamp();
        long queuedAt;
        lock (gate)
        {
            queuedAt = lastPublishTicks;
        }

        if (queuedAt != 0)
        {
            AddTime(ref traceQueueMs, ref traceQueueMax, ref traceQueueCount, ElapsedMs(queuedAt));
        }

        var packed = EncodeNv12(out key);
        var elapsed = Math.Max(0, (Stopwatch.GetTimestamp() - started) * 1000 / Stopwatch.Frequency);
        NoteEncode(packed is not null, elapsed);
        if (packed is null)
        {
            lock (gate)
            {
                forceKeyframe = true;
            }

            return null;
        }

        if (lastTicks != 0)
        {
            var gap = (now - lastTicks) * 1000 / Stopwatch.Frequency;
            AddTime(ref traceGapMs, ref traceGapMax, ref traceGapCount, gap < 0 ? 0 : gap);
        }

        lastTicks = now;
        return new EncodedFrame
        {
            Payload = packed,
            Keyframe = key,
            Picture = false,
            Width = (ushort)Width,
            Height = (ushort)Height,
        };
    }

    public void Dispose()
    {
        running = false;
        composed.Dispose();
        NvBoost.Release();
        if (timerRaised)
        {
            TimeEndPeriod(1);
            timerRaised = false;
        }

        cursor.Dispose();
        ReleaseEncoder();
        Com.Release(ref manager);
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        Com.Release(ref nv12);
        Com.Release(ref nv12Spare);
        Com.Release(ref nv12Third);
        encodeReady.Dispose();
        feedReady.Dispose();
        Com.Release(ref videoContext);
        Com.Release(ref videoDevice);
        Com.Release(ref duplication);
        Com.Release(ref context);
        Com.Release(ref output1);
        Com.Release(ref device);
    }

    static int DisplayHz()
    {
        var mode = new DevMode { Size = (short)Marshal.SizeOf<DevMode>() };
        return EnumDisplaySettings(null, -1, ref mode) && mode.Frequency > 0 ? mode.Frequency : 0;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "EnumDisplaySettingsW")]
    static extern bool EnumDisplaySettings(string? device, int modeNum, ref DevMode devMode);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DevMode
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;
        public short SpecVersion;
        public short DriverVersion;
        public short Size;
        public short DriverExtra;
        public int Fields;
        public int PositionX;
        public int PositionY;
        public int Orientation;
        public int FixedOutput;
        public short Color;
        public short Duplex;
        public short YResolution;
        public short TTOption;
        public short Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string FormName;
        public short LogPixels;
        public int BitsPerPel;
        public int PelsWidth;
        public int PelsHeight;
        public int DisplayFlags;
        public int Frequency;
    }

    [DllImport("winmm", EntryPoint = "timeBeginPeriod")]
    static extern uint TimeBeginPeriod(uint period);

    [DllImport("winmm", EntryPoint = "timeEndPeriod")]
    static extern uint TimeEndPeriod(uint period);

    void OpenEncoder()
    {
        if (videoDevice == IntPtr.Zero)
        {
            videoDevice = Com.Query(device, Mf.VideoDevice);
        }

        if (videoContext == IntPtr.Zero)
        {
            videoContext = Com.Query(context, Mf.VideoContext);
        }

        var encoderBind = 0x428u;
        if (nv12 == IntPtr.Zero)
        {
            nv12 = Com.CreateColorTexture(device, Width, Height, 103, encoderBind);
            if (nv12 == IntPtr.Zero)
            {
                encoderBind = 0x28;
                nv12 = Com.CreateColorTexture(device, Width, Height, 103, encoderBind);
            }
        }

        if (nv12Spare == IntPtr.Zero)
        {
            nv12Spare = Com.CreateColorTexture(device, Width, Height, 103, encoderBind);
        }

        if (nv12Third == IntPtr.Zero)
        {
            nv12Third = Com.CreateColorTexture(device, Width, Height, 103, encoderBind);
        }

        encoder = Mf.OpenHevcEncoder();
        if (videoDevice == IntPtr.Zero || videoContext == IntPtr.Zero || nv12 == IntPtr.Zero || nv12Spare == IntPtr.Zero || nv12Third == IntPtr.Zero || encoder == IntPtr.Zero)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        var attributes = Com.Attributes(encoder);
        asyncEncoder = attributes != IntPtr.Zero && Com.GetUint32(attributes, Mf.Async) == 1;
        if (attributes != IntPtr.Zero)
        {
            if (asyncEncoder)
            {
                Com.SetUint32(attributes, Mf.AsyncUnlock, 1);
            }

            Com.SetUint32(attributes, Mf.LowLatency, 1);
            Com.SetUint32(attributes, Mf.BindFlags, encoderBind);
            Com.Release(attributes);
        }

        if (manager == IntPtr.Zero)
        {
            manager = Mf.CreateDeviceManager(device, out _);
        }

        Com.SetManager(encoder, manager);
        Com.SetCodec(encoder, Mf.LowLatency, 11, -1);
        Com.SetCodec(encoder, Mf.RealTime, 11, -1);
        Com.SetCodec(encoder, Mf.BFrames, 19, 0);
        var rate = Rate();
        Com.ConfigureEncoder(encoder, rate);
        var output = Mf.VideoType(Mf.Hevc, Width, Height, 50_000_000, rate);
        Com.SetUint32(output, Mf.KeyframeSpacing, (uint)(rate * 60 * 60));
        var input = Mf.VideoType(Mf.Nv12, Width, Height, 0, rate);
        TagColor(output);
        TagColor(input);
        try
        {
            var outputHr = Com.SetType(encoder, 16, output);
            var inputHr = Com.SetType(encoder, 15, input);
            if (outputHr < 0 || inputHr < 0)
            {
                throw new DesktopException("The hardware encoder could not start.");
            }
        }
        finally
        {
            Com.Release(output);
            Com.Release(input);
        }

        Com.ConfigureEncoder(encoder, rate);
        Com.SetCodec(encoder, Mf.LowLatency, 11, -1);
        Com.SetCodec(encoder, Mf.RealTime, 11, -1);
        Com.SetCodec(encoder, Mf.BFrames, 19, 0);
        Com.Message(encoder, 0x10000000, IntPtr.Zero);
        Com.Message(encoder, 0x10000003, IntPtr.Zero);
        encoderStarted = true;
    }

    static void TagColor(IntPtr type)
    {
        Com.SetUint64(type, Mf.PixelAspect, ((ulong)1 << 32) | 1);
        Com.SetUint32(type, Mf.YuvMatrix, 1);
        Com.SetUint32(type, Mf.NominalRange, 2);
    }

    bool Store(IntPtr texture)
    {
        var width = 0;
        var height = 0;
        uint format = 0;
        if (nv12 == IntPtr.Zero || !Com.TextureSize(texture, out width, out height, out format) || format != 87 || width < 2 || height < 2)
        {
            NoteFormat(format);
            NoteStoreFail();
            return false;
        }

        NoteFormat(format);
        var started = Stopwatch.GetTimestamp();
        var lockStarted = Stopwatch.GetTimestamp();
        var stored = false;
        var noBuffer = false;
        long lockMs = -1;
        try
        {
            lock (draw)
            {
                lockMs = ElapsedMs(lockStarted);
                var target = WritableNv12();
                if (target == IntPtr.Zero)
                {
                    noBuffer = true;
                }
                else
                {
                    Blit(texture, target, width, height);
                    Com.Flush(context);
                    shown = target;
                    stored = true;
                }
            }
        }
        catch (DesktopException)
        {
            NoteStoreFail();
            return false;
        }
        finally
        {
            if (lockMs >= 0)
            {
                AddTime(ref traceLockMs, ref traceLockMax, ref traceLockCount, lockMs);
            }
        }

        if (noBuffer)
        {
            NoteNoBuffer();
            return false;
        }

        if (!stored)
        {
            NoteStoreFail();
            return false;
        }

        AddTime(ref traceBlitMs, ref traceBlitMax, ref traceBlitCount, ElapsedMs(started));
        return true;
    }

    void Blit(IntPtr texture, IntPtr target, int width, int height)
    {
        EnsureProcessor(width, height);
        var input = Com.CreateInputView(videoDevice, texture, processorEnum, 0);
        var output = Com.CreateOutputView(videoDevice, target, processorEnum);
        try
        {
            var source = new Rect { Right = width, Bottom = height };
            var destination = new Rect { Right = Width, Bottom = Height };
            Com.SetRect(videoContext, 30, processor, 0, 1, source);
            Com.SetRect(videoContext, 31, processor, 0, 1, destination);
            Com.Blt(videoContext, processor, output, input);
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
        }
    }

    void EnsureProcessor(int width, int height)
    {
        if (processor != IntPtr.Zero && processorEnum != IntPtr.Zero && processorInWidth == width && processorInHeight == height)
        {
            return;
        }

        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        var rate = (uint)Math.Max(Rate(), 1);
        var desc = new ProcessorDesc
        {
            InputFpsNum = rate,
            InputFpsDen = 1,
            InputWidth = (uint)width,
            InputHeight = (uint)height,
            OutputFpsNum = rate,
            OutputFpsDen = 1,
            OutputWidth = (uint)Width,
            OutputHeight = (uint)Height,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<ProcessorDesc>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            processorEnum = Com.CreateEnumerator(videoDevice, pointer);
            processor = Com.CreateProcessor(videoDevice, processorEnum);
            Com.SetOutputColor(videoContext, processor, 20);
            Com.SetStreamColor(videoContext, processor, 0, 20);
            processorInWidth = width;
            processorInHeight = height;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    byte[]? EncodeNv12(out bool keyframe)
    {
        keyframe = false;
        if (!encoderStarted || encoder == IntPtr.Zero || nv12 == IntPtr.Zero)
        {
            if (!RetryEncoder())
            {
                return null;
            }
        }

        bool force;
        lock (gate)
        {
            force = forceKeyframe;
            forceKeyframe = false;
        }

        // An encoder that still has not produced the requested keyframe is opened again. A new encoder starts with one.
        if (force)
        {
            var now = Stopwatch.GetTimestamp();
            if (keyframeAskedAt == 0)
            {
                keyframeAskedAt = now;
            }
            else if (now - keyframeAskedAt > Stopwatch.Frequency)
            {
                keyframeAskedAt = 0;
                RestartEncoder();
                if (!encoderStarted || encoder == IntPtr.Zero)
                {
                    return null;
                }
            }
        }

        try
        {
            var packed = Submit(force, out keyframe);
            if (packed is not null)
            {
                packed = WithParameters(packed, keyframe);
            }

            if (packed is not null && keyframe)
            {
                keyframeAskedAt = 0;
            }
            if (packed is not null && force && !keyframe)
            {
                lock (gate)
                {
                    forceKeyframe = true;
                }
            }

            if (packed is not null)
            {
                encodeMisses = 0;
                return packed;
            }
        }
        catch (DesktopException)
        {
        }

        if (force)
        {
            lock (gate)
            {
                forceKeyframe = true;
            }
        }

        encodeMisses++;
        if (encodeMisses < 8)
        {
            return null;
        }

        encodeMisses = 0;
        RestartEncoder();
        return null;
    }

    void RestartEncoder()
    {
        try
        {
            lock (draw)
            {
                held = IntPtr.Zero;
                ReleaseEncoder();
                OpenEncoder();
            }

            lock (gate)
            {
                forceKeyframe = true;
            }
        }
        catch (DesktopException)
        {
            nextEncoderRetry = Stopwatch.GetTimestamp() + Stopwatch.Frequency;
        }
    }

    bool RetryEncoder()
    {
        var now = Stopwatch.GetTimestamp();
        if (now < nextEncoderRetry)
        {
            return false;
        }

        nextEncoderRetry = now + Stopwatch.Frequency;
        RestartEncoder();
        return encoderStarted;
    }

    byte[]? Submit(bool force, out bool keyframe)
    {
        keyframe = false;
        if (asyncEncoder && pendingOutput)
        {
            pendingOutput = false;
            var drainedStarted = Stopwatch.GetTimestamp();
            var drained = TakeOutput(out keyframe);
            AddTime(ref traceOutMs, ref traceOutMax, ref traceOutCount, ElapsedMs(drainedStarted));
            ReleaseOldestInput();
            if (drained is not null)
            {
                return drained;
            }
        }

        if (!ShownIsQueued())
        {
            if (asyncEncoder)
            {
                var waitStarted = Stopwatch.GetTimestamp();
                var ready = WaitEncoder(601);
                AddTime(ref traceWaitInMs, ref traceWaitInMax, ref traceWaitInCount, ElapsedMs(waitStarted));
                if (!ready)
                {
                    if (!pendingOutput)
                    {
                        return null;
                    }

                    pendingOutput = false;
                    var drainedStarted = Stopwatch.GetTimestamp();
                    var drained = TakeOutput(out keyframe);
                    AddTime(ref traceOutMs, ref traceOutMax, ref traceOutCount, ElapsedMs(drainedStarted));
                    ReleaseOldestInput();
                    return drained;
                }
            }

            if (!SubmitShown(force))
            {
                return null;
            }

            AddTime(ref traceFlushMs, ref traceFlushMax, ref traceFlushCount, lastFlushMs);
        }
        else if (pendingInput)
        {
            pendingInput = false;
            if (SubmitShown(false))
            {
                AddTime(ref traceFlushMs, ref traceFlushMax, ref traceFlushCount, lastFlushMs);
            }
        }

        if (asyncEncoder)
        {
            var waitStarted = Stopwatch.GetTimestamp();
            var ready = WaitEncoder(602);
            AddTime(ref traceWaitOutMs, ref traceWaitOutMax, ref traceWaitOutCount, ElapsedMs(waitStarted));
            if (!ready)
            {
                RestartEncoder();
                return null;
            }
        }

        var outputStarted = Stopwatch.GetTimestamp();
        var packed = TakeOutput(out keyframe);
        AddTime(ref traceOutMs, ref traceOutMax, ref traceOutCount, ElapsedMs(outputStarted));
        ReleaseOldestInput();
        return packed;
    }

    bool ShownIsQueued()
    {
        lock (draw)
        {
            return shown != IntPtr.Zero && (shown == held || shown == queuedHeld);
        }
    }

    IntPtr WritableNv12()
    {
        if (shown != IntPtr.Zero && shown != held && shown != queuedHeld)
        {
            return shown;
        }

        if (nv12 != IntPtr.Zero && nv12 != held && nv12 != queuedHeld)
        {
            return nv12;
        }

        if (nv12Spare != IntPtr.Zero && nv12Spare != held && nv12Spare != queuedHeld)
        {
            return nv12Spare;
        }

        if (nv12Third != IntPtr.Zero && nv12Third != held && nv12Third != queuedHeld)
        {
            return nv12Third;
        }

        return IntPtr.Zero;
    }

    bool SubmitShown(bool force)
    {
        var lockStarted = Stopwatch.GetTimestamp();
        long lockMs;
        long prepMs = 0;
        long inputMs = 0;
        var attempted = false;
        var ok = false;
        var same = false;
        var depthBlocked = false;
        var hr = 0;
        var reachedTwo = false;
        lock (draw)
        {
            lockMs = ElapsedMs(lockStarted);
            if (encoder == IntPtr.Zero || shown == IntPtr.Zero || shown == held || shown == queuedHeld || encoderDepth >= 2)
            {
                same = shown != IntPtr.Zero && (shown == held || shown == queuedHeld);
                depthBlocked = encoderDepth >= 2;
                ok = false;
            }
            else
            {
                var flushStarted = Stopwatch.GetTimestamp();
                Com.Flush(context);
                lastFlushMs = ElapsedMs(flushStarted);
                var texture = shown;
                var prepStarted = Stopwatch.GetTimestamp();
                var buffer = Mf.CreateDxgiBuffer(texture);
                var sample = Mf.CreateSample(buffer);
                Com.Release(buffer);
                var duration = 10_000_000L / Math.Max(Rate(), 1);
                Com.SetSampleTime(sample, mediaTime);
                Com.SetSampleDuration(sample, duration);
                if (force)
                {
                    Com.SetUint32(sample, Mf.CleanPoint, 1);
                    Com.ForceKey(encoder);
                }

                prepMs = ElapsedMs(prepStarted);
                var inputStarted = Stopwatch.GetTimestamp();
                hr = Com.ProcessInput(encoder, sample);
                inputMs = ElapsedMs(inputStarted);
                attempted = true;
                if (hr < 0)
                {
                    Com.Release(sample);
                    ok = false;
                }
                else
                {
                    Com.Release(sample);
                    mediaTime += duration;
                    if (held == IntPtr.Zero)
                    {
                        held = texture;
                    }
                    else
                    {
                        queuedHeld = texture;
                    }

                    encoderDepth++;
                    reachedTwo = encoderDepth >= 2;
                    ok = true;
                }
            }
        }

        NoteSubmit(ok, attempted, hr, same, depthBlocked, reachedTwo);
        AddTime(ref traceLockMs, ref traceLockMax, ref traceLockCount, lockMs);
        if (attempted)
        {
            AddTime(ref tracePrepMs, ref tracePrepMax, ref tracePrepCount, prepMs);
            AddTime(ref traceInputMs, ref traceInputMax, ref traceInputCount, inputMs);
        }

        return ok;
    }

    void NoteSubmit(bool ok, bool attempted, int hr, bool same, bool depthBlocked, bool reachedTwo)
    {
        long stamp = 0;
        lock (gate)
        {
            if (same)
            {
                traceRejectSame++;
            }

            if (depthBlocked)
            {
                traceRejectDepth++;
            }

            if (ok)
            {
                traceSubmitted++;
                if (reachedTwo)
                {
                    traceDepth2++;
                }

                stamp = newerTicks;
                newerTicks = 0;
            }
            else if (attempted)
            {
                traceInputFail++;
                traceLastHr = hr;
            }
        }

        if (stamp != 0)
        {
            AddTime(ref traceNewerMs, ref traceNewerMax, ref traceNewerCount, ElapsedMs(stamp));
        }
    }

    void ReleaseOldestInput()
    {
        lock (draw)
        {
            if (encoderDepth > 0)
            {
                encoderDepth--;
            }

            if (queuedHeld != IntPtr.Zero)
            {
                held = queuedHeld;
                queuedHeld = IntPtr.Zero;
            }
            else
            {
                held = IntPtr.Zero;
            }
        }
    }

    byte[]? TakeOutput(out bool keyframe)
    {
        keyframe = false;
        var output = Com.ProcessDecoderOutput(encoder);
        if (output == IntPtr.Zero)
        {
            return null;
        }

        try
        {
            var annex = Annex(output);
            if (annex is null || annex.Length < 5)
            {
                return null;
            }

            keyframe = Irap(annex);
            return annex;
        }
        finally
        {
            Com.Release(output);
        }
    }

    void ReleaseEncoder()
    {
        var pending = false;
        lock (eventGate)
        {
            pending = eventPending;
        }

        if (pending)
        {
            eventDone.Wait(500);
        }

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
        }

        Com.Release(ref encoder);
        encoderStarted = false;
        pendingInput = false;
        pendingOutput = false;
        held = IntPtr.Zero;
        queuedHeld = IntPtr.Zero;
        encoderDepth = 0;
    }

    bool WaitEncoder(uint expected)
    {
        long blocked = 0;
        var feeds = 0;
        try
        {
            if (expected == 601 && pendingInput)
            {
                pendingInput = false;
                return true;
            }

            if (expected == 602 && pendingOutput)
            {
                pendingOutput = false;
                return true;
            }

            var until = Environment.TickCount64 + 250;
            while (Environment.TickCount64 < until)
            {
                if (!NextEncoderEvent(out var mediaEvent))
                {
                    var left = (int)Math.Max(0, until - Environment.TickCount64);
                    if (left == 0)
                    {
                        return false;
                    }

                    var blockStarted = Stopwatch.GetTimestamp();
                    var woke = WaitHandle.WaitAny(new[] { eventDone.WaitHandle, feedReady }, left);
                    blocked += ElapsedMs(blockStarted);
                    if (woke == WaitHandle.WaitTimeout)
                    {
                        return false;
                    }

                    if (woke == 1)
                    {
                        feeds++;
                    }

                    if (woke == 1 || !NextEncoderEvent(out mediaEvent))
                    {
                        if (expected == 602 && pendingInput && !ShownIsQueued())
                        {
                            pendingInput = false;
                            lock (gate)
                            {
                                traceFeedTry++;
                            }

                            if (SubmitShown(false))
                            {
                                lock (gate)
                                {
                                    traceFeedOk++;
                                }
                            }
                            else
                            {
                                lock (gate)
                                {
                                    traceFeedFail++;
                                }
                            }
                        }

                        continue;
                    }
                }

            var feed = false;
            try
            {
                var type = Com.EventType(mediaEvent);
                if (type == 601)
                {
                    if (expected == 602)
                    {
                        lock (gate)
                        {
                            traceNeed601++;
                        }
                    }

                    if (expected == 601)
                    {
                        return true;
                    }

                    feed = true;
                }
                else if (type == 602)
                {
                    if (expected == 602)
                    {
                        lock (gate)
                        {
                            traceHave602++;
                        }

                        return true;
                    }

                    pendingOutput = true;
                    return false;
                }
            }
            finally
            {
                Com.Release(mediaEvent);
            }

                if (feed)
                {
                    if (ShownIsQueued())
                    {
                        pendingInput = true;
                    }
                    else
                    {
                        pendingInput = false;
                        SubmitShown(false);
                    }
                }
            }

            return false;
        }
        finally
        {
            if (blocked > 0)
            {
                AddTime(ref traceBlockMs, ref traceBlockMax, ref traceBlockCount, blocked);
            }

            if (feeds > 0)
            {
                lock (gate)
                {
                    traceWakeFeed += feeds;
                }
            }
        }
    }

    bool NextEncoderEvent(out IntPtr mediaEvent)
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

    uint CallbackAdd(IntPtr self)
    {
        return (uint)Interlocked.Increment(ref callbackRefs);
    }

    uint CallbackRelease(IntPtr self)
    {
        return (uint)Interlocked.Decrement(ref callbackRefs);
    }

    int CallbackParams(IntPtr self, IntPtr flags, IntPtr queue)
    {
        return unchecked((int)0x80004001);
    }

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

    static byte[]? Annex(IntPtr sample)
    {
        var buffer = Com.Contiguous(sample);
        if (buffer == IntPtr.Zero || !Com.Lock(buffer, out var pointer, out var length) || length < 5)
        {
            Com.Release(buffer);
            return null;
        }

        var bytes = new byte[length];
        try
        {
            Marshal.Copy(pointer, bytes, 0, (int)length);
        }
        finally
        {
            Com.Unlock(buffer);
            Com.Release(buffer);
        }

        if (bytes[0] == 0 && bytes[1] == 0 && (bytes[2] == 1 || (bytes[2] == 0 && bytes[3] == 1)))
        {
            return bytes;
        }

        var built = HevcAnnex.Build(Array.Empty<byte[]>(), bytes);
        return built.Length >= 5 ? built : null;
    }

    static bool Irap(byte[] annex)
    {
        for (var index = 0; index + 5 < annex.Length; index++)
        {
            int header;
            if (annex[index] == 0 && annex[index + 1] == 0 && annex[index + 2] == 1)
            {
                header = index + 3;
            }
            else if (annex[index] == 0 && annex[index + 1] == 0 && annex[index + 2] == 0 && annex[index + 3] == 1)
            {
                header = index + 4;
            }
            else
            {
                continue;
            }

            var kind = (annex[header] >> 1) & 0x3F;
            if (kind is >= 16 and <= 21)
            {
                return true;
            }
        }

        return false;
    }

    byte[] WithParameters(byte[] packed, bool keyframe)
    {
        var sets = ParameterSets(packed);
        if (sets is not null)
        {
            parameterSets = sets;
            return packed;
        }

        if (!keyframe || parameterSets is not { Length: > 0 })
        {
            return packed;
        }

        var joined = new byte[parameterSets.Length + packed.Length];
        Buffer.BlockCopy(parameterSets, 0, joined, 0, parameterSets.Length);
        Buffer.BlockCopy(packed, 0, joined, parameterSets.Length, packed.Length);
        return joined;
    }

    static byte[]? ParameterSets(byte[] annex)
    {
        var output = new List<byte>();
        var index = 0;
        var found = false;
        while (index + 4 < annex.Length)
        {
            int header;
            int mark;
            if (annex[index] == 0 && annex[index + 1] == 0 && annex[index + 2] == 1)
            {
                mark = index;
                header = index + 3;
            }
            else if (annex[index] == 0 && annex[index + 1] == 0 && annex[index + 2] == 0 && annex[index + 3] == 1)
            {
                mark = index;
                header = index + 4;
            }
            else
            {
                index++;
                continue;
            }

            if (header >= annex.Length)
            {
                break;
            }

            var kind = (annex[header] >> 1) & 0x3F;
            if (kind is not (32 or 33 or 34))
            {
                if (found)
                {
                    break;
                }

                index = header;
                continue;
            }

            var next = header + 2;
            while (next + 3 < annex.Length)
            {
                var start = annex[next] == 0 && annex[next + 1] == 0 && (annex[next + 2] == 1 || (annex[next + 2] == 0 && annex[next + 3] == 1));
                if (start)
                {
                    break;
                }

                next++;
            }

            if (next + 3 >= annex.Length)
            {
                next = annex.Length;
            }

            output.AddRange(annex[mark..next]);
            found = true;
            index = next;
        }

        return found ? output.ToArray() : null;
    }

    IntPtr CreateDevice(Rect monitor)
    {
        var factory = Mf.OpenFactory();
        try
        {
            for (uint adapterIndex = 0; adapterIndex < 8; adapterIndex++)
            {
                var adapter = Com.EnumAdapters(factory, adapterIndex);
                if (adapter == IntPtr.Zero)
                {
                    break;
                }

                try
                {
                    for (uint outputIndex = 0; outputIndex < 8; outputIndex++)
                    {
                        var output = Com.EnumOutputs(adapter, outputIndex);
                        if (output == IntPtr.Zero)
                        {
                            break;
                        }

                        var matched = OutputMatches(output, monitor);
                        var outputDevice = matched ? Mf.CreateDevice(adapter) : IntPtr.Zero;
                        if (!matched)
                        {
                            Com.Release(output);
                            continue;
                        }

                        output1 = Com.Query(output, Mf.Output1);
                        if (output1 == IntPtr.Zero)
                        {
                            throw new DesktopException("This PC has no main display to share.");
                        }
                        Com.Release(output);
                        return outputDevice;
                    }
                }
                finally
                {
                    Com.Release(adapter);
                }
            }
        }
        finally
        {
            Com.Release(factory);
        }

        throw new DesktopException("This PC has no main display to share.");
    }

    IntPtr Duplicate(Rect monitor)
    {
        if (output1 == IntPtr.Zero)
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        return Com.Duplicate(output1, device) ?? throw new DesktopException("This PC has no main display to share.");
    }

    static bool OutputMatches(IntPtr output, Rect monitor)
    {
        var desc = Marshal.AllocHGlobal(128);
        try
        {
            if (Com.OutputDesc(output, desc) < 0)
            {
                return false;
            }

            var left = Marshal.ReadInt32(desc, 64);
            var top = Marshal.ReadInt32(desc, 68);
            var right = Marshal.ReadInt32(desc, 72);
            var bottom = Marshal.ReadInt32(desc, 76);
            return left == monitor.Left && top == monitor.Top && right == monitor.Right && bottom == monitor.Bottom;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    static bool TryPrimary(out Rect monitor)
    {
        Rect found = default;
        var ok = false;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (handle, _, _, _) =>
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            if (GetMonitorInfo(handle, ref info) && (info.Flags & 1) != 0)
            {
                found = info.Monitor;
                ok = true;
            }

            return true;
        }, IntPtr.Zero);
        monitor = found;
        return ok;
    }

    public static DesktopDisplay[] Monitors()
    {
        var found = new List<DesktopDisplay>();
        MonitorProc proc = (handle, _, _, _) =>
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            if (!GetMonitorInfo(handle, ref info))
            {
                return true;
            }

            var primary = (info.Flags & 1) != 0;
            var number = found.Count + 1;
            found.Add(new DesktopDisplay(
                info.Monitor.Left,
                info.Monitor.Top,
                info.Monitor.Right - info.Monitor.Left,
                info.Monitor.Bottom - info.Monitor.Top,
                primary,
                primary ? "Display " + number + " · main" : "Display " + number));
            return true;
        };
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, proc, IntPtr.Zero);
        return found.ToArray();
    }

    static IntPtr MonitorHandle(Rect monitor)
    {
        IntPtr found = IntPtr.Zero;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (handle, _, _, _) =>
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            if (GetMonitorInfo(handle, ref info) && info.Monitor.Left == monitor.Left && info.Monitor.Top == monitor.Top && info.Monitor.Right == monitor.Right && info.Monitor.Bottom == monitor.Bottom)
            {
                found = handle;
            }

            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static (int Width, int Height) Scale(int width, int height)
    {
        var scale = Math.Min(1.0, Math.Min(3840.0 / Math.Max(width, 1), 2160.0 / Math.Max(height, 1)));
        return (Math.Max(2, (int)Math.Round(width * scale) & ~1), Math.Max(2, (int)Math.Round(height * scale) & ~1));
    }

    [DllImport("user32.dll")]
    static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorProc proc, IntPtr data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    delegate bool MonitorProc(IntPtr monitor, IntPtr dc, IntPtr rect, IntPtr data);

    [StructLayout(LayoutKind.Sequential)]
    struct MonitorInfo
    {
        public int Size;
        public Rect Monitor;
        public Rect Work;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ProcessorDesc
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

    [StructLayout(LayoutKind.Sequential)]
    public struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

}

public sealed class DesktopPicture : IDisposable
{
    IntPtr device;
    IntPtr context;
    IntPtr swapChain;
    IntPtr decoder;
    IntPtr manager;
    IntPtr videoDevice;
    IntPtr videoContext;
    IntPtr processorEnum;
    IntPtr processor;
    IntPtr latest;
    uint ownBind = 0x28;
    IntPtr hwnd;
    bool asyncDecoder;
    bool decoderStarted;
    int pictureWidth;
    int pictureHeight;
    int chainWidth = 1280;
    int chainHeight = 720;
    bool showingJpeg;
    bool lengthMode;
    uint managerToken;
    int processorInWidth;
    int processorInHeight;
    int processorOutWidth;
    int processorOutHeight;
    long mediaTime;
    bool sawStamp;
    uint previousStamp;

    public bool NeedsGpuTexture { get; private set; }
    public bool Presented { get; private set; }
    public bool HasWindow => hwnd != IntPtr.Zero;

    public void Attach(IntPtr window)
    {
        if (device != IntPtr.Zero)
        {
            return;
        }

        Mf.Startup();
        hwnd = window;
        var factory = Mf.OpenFactory();
        try
        {
            device = Mf.CreatePlaybackDevice();
            context = Com.ImmediateContext(device);
            Com.Protect(device);
            swapChain = Com.CreateSwapChain(factory, device, window, 1280, 720);
        }
        finally
        {
            Com.Release(factory);
        }

        videoDevice = Com.Query(device, Mf.VideoDevice);
        videoContext = Com.Query(context, Mf.VideoContext);
        decoder = videoDevice == IntPtr.Zero ? IntPtr.Zero : Mf.OpenHevcDecoder();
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
            Com.SetUint32(attributes, Mf.BindFlags, 0x208);
            Com.Release(attributes);
        }

        manager = Mf.CreateDeviceManager(device, out managerToken);
        Com.SetManager(decoder, manager);
    }

    public bool Show(AssembledFrame frame) => Show(frame, true);

    public bool Show(AssembledFrame frame, bool present)
    {
        Presented = false;
        if (decoder == IntPtr.Zero)
        {
            return false;
        }

        if (!HevcAnnex.AccessUnit(frame.Payload, frame.IsKeyframe, !prepared || lengthMode, out var annex, out var sets))
        {
            return false;
        }

        if (frame.IsKeyframe && sets.Length > 0 && !prepared)
        {
            lengthMode = !Prepare(frame.Width, frame.Height, sets, annex: true) && Prepare(frame.Width, frame.Height, sets, annex: false);
            if (!prepared)
            {
                return false;
            }
        }
        else if (!prepared)
        {
            return false;
        }

        var bitstream = lengthMode ? HevcAnnex.LengthPrefixed(sets, HevcAnnex.Split(annex, frame.IsKeyframe).Sample) : annex;
        if (bitstream.Length == 0)
        {
            return false;
        }

        var buffer = Mf.CreateMemory(bitstream);
        var sample = Mf.CreateSample(buffer);
        Com.Release(buffer);
        try
        {
            var duration = SampleDuration(frame.Timestamp);
            Com.SetSampleTime(sample, mediaTime);
            Com.SetSampleDuration(sample, duration);
            mediaTime += duration;
            if (frame.IsKeyframe)
            {
                Com.SetUint32(sample, Mf.CleanPoint, 1);
            }

            if (asyncDecoder && !WaitEvent(601))
            {
                return false;
            }

            if (Com.ProcessInput(decoder, sample) < 0)
            {
                return false;
            }
        }
        finally
        {
            Com.Release(sample);
        }

        if (asyncDecoder && !WaitEvent(602))
        {
            return false;
        }

        var output = Com.ProcessDecoderOutput(decoder);
        if (output == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            var texture = TextureOf(output, out var slice);
            if (texture == IntPtr.Zero)
            {
                NeedsGpuTexture = true;
                return false;
            }

            // The decoder's texture goes back before the picture is shown. Holding its array until the next
            // frame made the decoder allocate another one.
            bool kept;
            try
            {
                showingJpeg = false;
                pictureWidth = frame.Width == 0 ? pictureWidth : frame.Width;
                pictureHeight = frame.Height == 0 ? pictureHeight : frame.Height;
                if (!present)
                {
                    return true;
                }

                kept = Keep(texture, slice);
            }
            finally
            {
                Com.Release(texture);
            }

            Presented = kept && Present();
            return true;
        }
        finally
        {
            Com.Release(output);
        }
    }

    /// Copies a decoded picture into the NV12 texture the viewer owns, so the decoder can reuse its own at once.
    bool Keep(IntPtr texture, uint slice)
    {
        if (!Com.TextureSize(texture, out var width, out var height, out var format) || format != 103)
        {
            return false;
        }

        if (!SameDevice(texture))
        {
            return false;
        }

        if (latest != IntPtr.Zero && (!Com.TextureSize(latest, out var ownWidth, out var ownHeight, out var ownFormat) || ownWidth != width || ownHeight != height || ownFormat != 103))
        {
            Com.Release(ref latest);
        }

        if (latest == IntPtr.Zero)
        {
            latest = Com.CreateColorTexture(device, width, height, 103, ownBind);
            if (latest == IntPtr.Zero && ownBind != 0x8)
            {
                ownBind = 0x8;
                latest = Com.CreateColorTexture(device, width, height, 103, ownBind);
            }

            if (latest == IntPtr.Zero)
            {
                return false;
            }
        }

        Com.CopyBox(context, latest, texture, slice, width, height);
        Com.Flush(context);
        return true;
    }

    public bool ShowJpeg(byte[] jpeg)
    {
        if (device == IntPtr.Zero || swapChain == IntPtr.Zero || !JpegFrame.Decode(jpeg, out var pixels, out var width, out var height))
        {
            return false;
        }

        if (latest == IntPtr.Zero || !showingJpeg || pictureWidth != width || pictureHeight != height)
        {
            Com.Release(ref latest);
            latest = Com.CreateColorTexture(device, width, height, 87);
            showingJpeg = true;
        }

        if (latest == IntPtr.Zero)
        {
            return false;
        }

        pictureWidth = width;
        pictureHeight = height;
        if (chainWidth != width || chainHeight != height)
        {
            Com.Resize(swapChain, (uint)width, (uint)height);
            chainWidth = width;
            chainHeight = height;
        }

        Com.UpdateTexture(context, latest, pixels, (uint)(width * 4));
        var target = Com.BackBuffer(swapChain);
        if (target == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            Com.CopyResource(context, target, latest);
            Com.Flush(context);
            Com.Present(swapChain);
            return true;
        }
        finally
        {
            Com.Release(target);
        }
    }

    public void Resize(int width, int height)
    {
        if (width <= 0 || height <= 0)
        {
            return;
        }

        if (showingJpeg || pictureWidth > 0 || swapChain == IntPtr.Zero)
        {
            return;
        }

        ReleaseProcessor();
        Com.Resize(swapChain, (uint)width, (uint)height);
        Present();
    }

    public void Dispose()
    {
        if (decoder != IntPtr.Zero)
        {
            Com.Message(decoder, 0x10000002, IntPtr.Zero);
            Com.Message(decoder, 0, IntPtr.Zero);
            Com.Message(decoder, 0x10000001, IntPtr.Zero);
            Com.Message(decoder, 0x10000004, IntPtr.Zero);
        }

        Com.Release(ref latest);
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        Com.Release(ref decoder);
        Com.Release(ref manager);
        if (context != IntPtr.Zero)
        {
            Com.Flush(context);
        }

        Com.Release(ref videoContext);
        Com.Release(ref videoDevice);
        Com.Release(ref swapChain);
        Com.Release(ref context);
        Com.Release(ref device);
        hwnd = IntPtr.Zero;
    }

    bool prepared;

    bool Prepare(int width, int height, byte[][] sets, bool annex)
    {
        if (width <= 0 || height <= 0 || prepared)
        {
            return prepared;
        }

        var input = Mf.VideoType(Mf.Hevc, width, height, 0);
        var header = annex ? HevcAnnex.Build(sets, Array.Empty<byte>()) : HevcAnnex.Configuration(sets);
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
            return true;
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
        }
    }

    long SampleDuration(uint stamp)
    {
        var duration = 166_667L;
        if (sawStamp && stamp - previousStamp <= 12)
        {
            duration = 83_333;
        }

        sawStamp = true;
        previousStamp = stamp;
        return duration;
    }

    bool Present()
    {
        if (latest == IntPtr.Zero || swapChain == IntPtr.Zero)
        {
            return false;
        }

        if (!Com.TextureSize(latest, out var width, out var height, out var format) || format != 103)
        {
            return false;
        }

        var pictureW = pictureWidth > 0 && pictureWidth <= width ? pictureWidth : width;
        var pictureH = pictureHeight > 0 && pictureHeight <= height ? pictureHeight : height;
        if (chainWidth != pictureW || chainHeight != pictureH)
        {
            ReleaseProcessor();
            Com.Resize(swapChain, (uint)pictureW, (uint)pictureH);
            chainWidth = pictureW;
            chainHeight = pictureH;
        }

        if (videoDevice == IntPtr.Zero || videoContext == IntPtr.Zero)
        {
            return false;
        }

        EnsureProcessor(width, height, pictureW, pictureH);
        var target = Com.BackBuffer(swapChain);
        if (target == IntPtr.Zero)
        {
            return false;
        }

        var input = IntPtr.Zero;
        var output = IntPtr.Zero;
        try
        {
            input = Com.CreateInputView(videoDevice, latest, processorEnum);
            output = Com.CreateOutputView(videoDevice, target, processorEnum);
            var source = new DesktopCapture.Rect { Right = pictureW, Bottom = pictureH };
            var destination = new DesktopCapture.Rect { Right = pictureW, Bottom = pictureH };
            Com.SetRect(videoContext, 30, processor, 0, 1, source);
            Com.SetRect(videoContext, 31, processor, 0, 1, destination);
            Com.Blt(videoContext, processor, output, input);
            Com.Flush(context);
            return Com.TryPresent(swapChain);
        }
        finally
        {
            Com.Release(input);
            Com.Release(output);
            Com.Release(target);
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
            InputFpsNum = 10,
            InputFpsDen = 1,
            InputWidth = (uint)inWidth,
            InputHeight = (uint)inHeight,
            OutputFpsNum = 10,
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

    void ReleaseProcessor()
    {
        Com.Release(ref processor);
        Com.Release(ref processorEnum);
        processorInWidth = 0;
        processorInHeight = 0;
        processorOutWidth = 0;
        processorOutHeight = 0;
    }

    bool WaitEvent(uint expected)
    {
        var events = Com.Query(decoder, Mf.EventGenerator);
        if (events == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            var until = Environment.TickCount64 + 250;
            while (Environment.TickCount64 < until)
            {
                var mediaEvent = Com.GetEvent(events);
                if (mediaEvent == IntPtr.Zero)
                {
                    Thread.Sleep(1);
                    continue;
                }

                try
                {
                    if (Com.EventType(mediaEvent) == expected)
                    {
                        return true;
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

        return false;
    }

    /// The decoded picture's texture and its slice. The hardware decoder writes every picture into one texture array.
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
}

public static class HevcAnnex
{
    static ReadOnlySpan<byte> Start => new byte[] { 0, 0, 0, 1 };

    public static bool AccessUnit(byte[] payload, bool keyframe, out byte[] annex, out byte[][] sets)
        => AccessUnit(payload, keyframe, true, out annex, out sets);

    /// needSets is false once the caller has the parameter sets, so a stream with start codes is passed on as it is.
    public static bool AccessUnit(byte[] payload, bool keyframe, bool needSets, out byte[] annex, out byte[][] sets)
    {
        annex = Array.Empty<byte>();
        sets = Array.Empty<byte[]>();
        if (payload.Length < 4)
        {
            return false;
        }

        if (payload[0] == 0 && payload[1] == 0 && (payload[2] == 1 || (payload[2] == 0 && payload[3] == 1)))
        {
            // Splitting copies the whole bitstream. Only a keyframe carries parameter sets, and they are
            // only read while the decoder still waits for them.
            annex = payload;
            if (keyframe && needSets)
            {
                sets = Split(payload, keyframe).Sets;
            }

            return true;
        }

        var unpacked = VideoPayload.Unpack(payload);
        if (unpacked is null)
        {
            return false;
        }

        sets = unpacked.Value.Sets;
        annex = Build(sets, unpacked.Value.Sample);
        return annex.Length > 0;
    }

    public static byte[] LengthPrefixed(byte[][] sets, byte[] sample)
    {
        var size = sample.Length;
        foreach (var set in sets)
        {
            size += 4 + set.Length;
        }

        var output = new byte[size];
        var offset = 0;
        foreach (var set in sets)
        {
            BinaryPrimitives.WriteInt32BigEndian(output.AsSpan(offset), set.Length);
            offset += 4;
            set.AsSpan().CopyTo(output.AsSpan(offset));
            offset += set.Length;
        }

        sample.CopyTo(output.AsSpan(offset));
        return output;
    }

    public static byte[] Build(byte[][] sets, byte[] sample)
    {
        var size = 0;
        foreach (var set in sets)
        {
            size += 4 + set.Length;
        }

        size += sample.Length + 64;
        var output = new List<byte>(size);
        foreach (var set in sets)
        {
            output.AddRange(Start);
            output.AddRange(set);
        }

        if (HasStart(sample))
        {
            output.AddRange(sample);
            return output.ToArray();
        }

        var offset = 0;
        var emitted = false;
        while (offset + 4 <= sample.Length)
        {
            var length = BinaryPrimitives.ReadInt32BigEndian(sample.AsSpan(offset));
            offset += 4;
            if (length <= 0 || offset + length > sample.Length)
            {
                break;
            }

            output.AddRange(Start);
            output.AddRange(sample.AsSpan(offset, length));
            offset += length;
            emitted = true;
        }

        if (!emitted && sample.Length > 0)
        {
            output.AddRange(Start);
            output.AddRange(sample);
        }

        return output.ToArray();
    }

    public static (byte[][] Sets, byte[] Sample) Split(byte[] bitstream, bool keyframe)
    {
        var nals = new List<byte[]>();
        var index = 0;
        while (index < bitstream.Length)
        {
            var start = FindStart(bitstream, index);
            if (start < 0)
            {
                break;
            }

            var header = start + (bitstream[start + 2] == 1 ? 3 : 4);
            var next = FindStart(bitstream, header);
            var end = next < 0 ? bitstream.Length : next;
            if (header < end)
            {
                nals.Add(bitstream[header..end]);
            }

            index = end;
        }

        if (nals.Count == 0)
        {
            return ParseLengths(bitstream, keyframe);
        }

        var sets = new List<byte[]>();
        var sample = new List<byte>();
        foreach (var nal in nals)
        {
            var kind = (nal[0] >> 1) & 0x3F;
            if (keyframe && kind is 32 or 33 or 34)
            {
                sets.Add(nal);
            }
            else
            {
                var length = nal.Length;
                sample.Add((byte)(length >> 24));
                sample.Add((byte)(length >> 16));
                sample.Add((byte)(length >> 8));
                sample.Add((byte)length);
                sample.AddRange(nal);
            }
        }

        return (sets.ToArray(), sample.ToArray());
    }

    public static byte[] Configuration(byte[][] sets)
    {
        var profile = new byte[12];
        profile[0] = 1;
        profile[1] = 0x60;
        profile[11] = 123;
        foreach (var set in sets)
        {
            if (set.Length >= 15 && ((set[0] >> 1) & 0x3F) == 33)
            {
                Buffer.BlockCopy(set, 3, profile, 0, 12);
                break;
            }
        }

        var output = new List<byte>(64 + sets.Sum(set => set.Length + 4));
        output.Add(1);
        output.AddRange(profile);
        output.Add(0xF0);
        output.Add(0x00);
        output.Add(0xFC);
        output.Add(0xFD);
        output.Add(0xF8);
        output.Add(0xF8);
        output.Add(0);
        output.Add(0);
        output.Add(0x0F);
        var grouped = new Dictionary<byte, List<byte[]>>();
        foreach (var set in sets)
        {
            if (set.Length == 0)
            {
                continue;
            }

            var kind = (byte)((set[0] >> 1) & 0x3F);
            if (!grouped.TryGetValue(kind, out var list))
            {
                list = new List<byte[]>();
                grouped[kind] = list;
            }

            list.Add(set);
        }

        output.Add((byte)grouped.Count);
        foreach (var pair in grouped)
        {
            output.Add((byte)(0x80 | pair.Key));
            output.Add((byte)(pair.Value.Count >> 8));
            output.Add((byte)pair.Value.Count);
            foreach (var nal in pair.Value)
            {
                output.Add((byte)(nal.Length >> 8));
                output.Add((byte)nal.Length);
                output.AddRange(nal);
            }
        }

        return output.ToArray();
    }

    static (byte[][] Sets, byte[] Sample) ParseLengths(byte[] bitstream, bool keyframe)
    {
        var sets = new List<byte[]>();
        var sample = new List<byte>();
        var offset = 0;
        var found = false;
        while (offset + 4 <= bitstream.Length)
        {
            var length = BinaryPrimitives.ReadInt32BigEndian(bitstream.AsSpan(offset));
            if (length <= 0 || offset + 4 + length > bitstream.Length)
            {
                break;
            }

            var nal = bitstream.AsSpan(offset + 4, length).ToArray();
            found = true;
            var kind = (nal[0] >> 1) & 0x3F;
            if (keyframe && kind is 32 or 33 or 34)
            {
                sets.Add(nal);
            }
            else
            {
                sample.AddRange(bitstream.AsSpan(offset, 4 + length));
            }

            offset += 4 + length;
        }

        if (!found)
        {
            return (Array.Empty<byte[]>(), bitstream);
        }

        return (sets.ToArray(), sample.ToArray());
    }

    static bool HasStart(byte[] sample) => FindStart(sample, 0) == 0;

    static int FindStart(byte[] data, int from)
    {
        for (var index = from; index + 3 < data.Length; index++)
        {
            if (data[index] == 0 && data[index + 1] == 0 && (data[index + 2] == 1 || (data[index + 2] == 0 && index + 3 < data.Length && data[index + 3] == 1)))
            {
                return index;
            }
        }

        return -1;
    }
}

static class Mf
{
    public static readonly Guid EncoderCategory = new("f79eac7d-e545-4387-bdee-d647d7bde42a");
    public static readonly Guid DecoderCategory = new("d6c02d4b-6833-45b4-971a-05a4b04bab91");
    public static readonly Guid Video = new("73646976-0000-0010-8000-00AA00389B71");
    public static readonly Guid Nv12 = new("3231564E-0000-0010-8000-00AA00389B71");
    public static readonly Guid Hevc = new("43564548-0000-0010-8000-00AA00389B71");
    public static readonly Guid Major = new("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    public static readonly Guid Subtype = new("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    public static readonly Guid FrameSize = new("1652c33d-d6b2-4012-b834-72030849a37d");
    public static readonly Guid FrameRate = new("c459a2e8-3d2c-4e44-b132-fee5156c7bb0");
    public static readonly Guid Bitrate = new("20332624-fb0d-4d9e-bd0d-cbf6786c102e");
    public static readonly Guid Interlace = new("e2724bb8-e676-4806-b4b2-a8d6efb44ccd");
    public static readonly Guid LowLatency = new("9c27891a-ed7a-40e1-88e8-b22727a024ee");
    public static readonly Guid Async = new("f81a699a-649a-497d-8c73-29f8fed6ad7a");
    public static readonly Guid AsyncUnlock = new("e5666d6b-3422-4eb6-a421-da7db1f8e207");
    public static readonly Guid BindFlags = new("eacf97ad-065c-4408-bee3-fdcbfd128be2");
    public static readonly Guid CleanPoint = new("9cdf01d8-a0f0-43ba-b077-eaa06cbd728a");
    public static readonly Guid SequenceHeader = new("3c036de7-3ad0-4c9e-9216-ee7dce4a5c6b");
    public static readonly Guid Transform = new("bf94c121-5b05-4e6f-8000-ba598961414d");
    public static readonly Guid Unknown = new("00000000-0000-0000-C000-000000000046");
    public static readonly Guid AsyncCallback = new("A27003CF-2354-4F2A-8D6A-AB7CFF15437E");
    public static readonly Guid EventGenerator = new("2CD0BD52-BCD5-4B89-B62C-EADC0C031E7D");
    public static readonly Guid DxgiBuffer = new("e7174cfa-1c9e-48b1-8866-626226bfc258");
    public static readonly Guid Texture2D = new("6f15aaf2-d208-4e89-9ab4-489535d34f9c");
    public static readonly Guid VideoDevice = new("10EC4D5B-975A-4689-B9E4-D0AAC30FE333");
    public static readonly Guid VideoContext = new("61F21C45-3C0E-4a74-9CEA-67100D9AD5E4");
    public static readonly Guid Output1 = new("00cddea8-939b-4b83-a340-a685226666cc");
    public static readonly Guid Factory1 = new("770aae78-f26f-4dba-a829-253c83d1b387");
    public static readonly Guid Factory2 = new("50c83a1c-e072-4c48-87b0-3630fa36a6d0");
    public static readonly Guid SwapChain = new("310d36a0-d2e7-4c0a-aa04-6a9d23b8886a");
    public static readonly Guid Device = new("db6f6ddb-ac77-4e88-8253-819df9bbf140");
    public static readonly Guid CodecApi = new("901db4c7-31ce-41a2-85dc-8fa0bf41b8da");
    public static readonly Guid RateMode = new("1c0608e9-370c-4710-8a58-cb6181c42423");
    public static readonly Guid MeanBitrate = new("f7222374-2144-4815-b550-a37f8e12ee52");
    public static readonly Guid MaxBitrate = new("9651eae4-39b9-4ebf-85ef-d7f444ec7465");
    public static readonly Guid BufferSize = new("0db96574-b6a4-4c8b-8106-3773de0310cd");
    public static readonly Guid QualityVsSpeed = new("98332df8-03cd-476b-89fa-3f9e442dec9f");
    public static readonly Guid RealTime = new("143a0ff6-a131-43da-b81e-98fbb8ec378e");
    public static readonly Guid Gop = new("95f31b26-95a4-41aa-9303-246a7fc6eef1");
    public static readonly Guid KeyframeSpacing = new("c16eb52b-73a1-476f-8d62-839d6a020652");
    public static readonly Guid ForceKeyframe = new("398c1b98-8353-475a-9ef2-8f265d260345");
    public static readonly Guid BFrames = new("8d390aac-dc5c-4200-b57f-814d04babab2");
    public static readonly Guid PixelAspect = new("c6376a1e-8d0a-4027-be45-6d9a0ad39bb6");
    public static readonly Guid YuvMatrix = new("3e23d450-2c75-4d25-a00e-b91670d12327");
    public static readonly Guid NominalRange = new("c21b8ee5-b956-4071-8daf-325edf5cab11");
    static bool started;

    public static bool JoinApartment()
    {
        var result = CoInitializeEx(IntPtr.Zero, 2);
        return result >= 0;
    }

    public static void LeaveApartment() => CoUninitialize();

    public static void Startup()
    {
        if (started)
        {
            return;
        }

        CoInitializeEx(IntPtr.Zero, 0);
        if (MFStartup(0x00020070, 1) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        started = true;
    }

    public static readonly Guid HevcMain = new("5b11d51b-2f4c-4452-bcc3-09f2a1160cc0");
    public static readonly Guid HevcMain10 = new("107af0e0-ef1a-4d19-aba8-67a163073d13");

    public static IntPtr OpenHevcDecoder()
    {
        var hardware = ActivateFirst(DecoderCategory, Hevc, Nv12) ?? ActivateFirst(DecoderCategory, Hevc, Guid.Empty);
        if (hardware is IntPtr ready && ready != IntPtr.Zero)
        {
            return ready;
        }

        if (!HasDxvaHevc())
        {
            return IntPtr.Zero;
        }

        return ActivateFirst(DecoderCategory, Hevc, Nv12, 0x3F) ?? IntPtr.Zero;
    }

    public static IntPtr CreatePlaybackDevice()
    {
        var adapter = FindHevcAdapter();
        try
        {
            return CreateDevice(adapter);
        }
        finally
        {
            Com.Release(adapter);
        }
    }

    public static IntPtr? ActivateFirst(Guid category, Guid input, Guid output, uint flags = 0x44)
    {
        var activates = Enumerate(category, input, output, out var count, flags);
        IntPtr? transform = null;
        for (var index = 0; index < count; index++)
        {
            var activate = Marshal.ReadIntPtr(activates, index * IntPtr.Size);
            if (transform is null)
            {
                transform = Com.Activate(activate);
            }

            Com.Release(activate);
        }

        if (activates != IntPtr.Zero)
        {
            Marshal.FreeCoTaskMem(activates);
        }

        return transform;
    }

    public static IntPtr OpenHevcEncoder()
    {
        return ActivateFirst(EncoderCategory, Nv12, Hevc) ?? IntPtr.Zero;
    }

    public static IntPtr VideoType(Guid subtype, int width, int height, int bitrate, int framesPerSecond = 60)
    {
        var type = CreateMediaType();
        Com.SetGuid(type, Major, Video);
        Com.SetGuid(type, Subtype, subtype);
        Com.SetUint64(type, FrameSize, Pack((uint)width, (uint)height));
        Com.SetUint64(type, FrameRate, Pack((uint)Math.Max(framesPerSecond, 1), 1));
        Com.SetUint32(type, Interlace, 2);
        Com.SetUint32(type, LowLatency, 1);
        if (bitrate > 0)
        {
            Com.SetUint32(type, Bitrate, (uint)bitrate);
        }

        return type;
    }

    public static IntPtr CreateSample(IntPtr buffer)
    {
        if (MFCreateSample(out var sample) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        Com.AddBuffer(sample, buffer);
        return sample;
    }

    public static IntPtr CreateMemory(byte[] bytes)
    {
        if (MFCreateMemoryBuffer((uint)bytes.Length, out var buffer) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        if (Com.Lock(buffer, out var pointer, out _))
        {
            Marshal.Copy(bytes, 0, pointer, bytes.Length);
            Com.SetLength(buffer, (uint)bytes.Length);
            Com.Unlock(buffer);
        }

        return buffer;
    }

    public static IntPtr CreateDxgiBuffer(IntPtr texture)
    {
        var iid = Texture2D;
        if (MFCreateDXGISurfaceBuffer(ref iid, texture, 0, 0, out var buffer) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        return buffer;
    }

    public static IntPtr CreateDeviceManager(IntPtr device, out uint token)
    {
        if (MFCreateDXGIDeviceManager(out token, out var manager) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        Com.ResetDevice(manager, device, token);
        return manager;
    }

    public static IntPtr OpenFactory()
    {
        var iid = Factory1;
        if (CreateDXGIFactory1(ref iid, out var factory) < 0)
        {
            throw new DesktopException("This PC has no main display to share.");
        }

        return factory;
    }

    public static IntPtr CreateDevice(IntPtr adapter)
    {
        var levels = new[] { 0xb100, 0xb000 };
        var flags = 0x20 | 0x800;
        var hr = D3D11CreateDevice(adapter, adapter == IntPtr.Zero ? 1 : 0, IntPtr.Zero, (uint)flags, levels, (uint)levels.Length, 7, out var device, out _, out var context);
        if (hr < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        Com.Release(context);
        return device;
    }

    static bool HasDxvaHevc() => FindHevcAdapter() is var adapter && ReleaseFound(adapter);

    static bool ReleaseFound(IntPtr adapter)
    {
        var found = adapter != IntPtr.Zero;
        Com.Release(adapter);
        return found;
    }

    static IntPtr FindHevcAdapter()
    {
        var factory = OpenFactory();
        try
        {
            for (uint index = 0; index < 8; index++)
            {
                var adapter = Com.EnumAdapters(factory, index);
                if (adapter == IntPtr.Zero)
                {
                    break;
                }

                if (AdapterDecodesHevc(adapter))
                {
                    return adapter;
                }

                Com.Release(adapter);
            }
        }
        finally
        {
            Com.Release(factory);
        }

        return IntPtr.Zero;
    }

    static bool AdapterDecodesHevc(IntPtr adapter)
    {
        var levels = new[] { 0xb100, 0xb000 };
        var hr = D3D11CreateDevice(adapter, 0, IntPtr.Zero, 0x820, levels, (uint)levels.Length, 7, out var device, out _, out var context);
        Com.Release(context);
        if (hr < 0 || device == IntPtr.Zero)
        {
            return false;
        }

        var video = Com.Query(device, VideoDevice);
        Com.Release(device);
        if (video == IntPtr.Zero)
        {
            return false;
        }

        try
        {
            var count = Com.DecoderProfileCount(video);
            for (uint index = 0; index < count && index < 64; index++)
            {
                var profile = Com.DecoderProfile(video, index);
                if (profile == HevcMain || profile == HevcMain10)
                {
                    return true;
                }
            }
        }
        finally
        {
            Com.Release(video);
        }

        return false;
    }

    static IntPtr Enumerate(Guid category, Guid input, Guid output, out int count, uint flags = 0x44)
    {
        IntPtr inputPointer = IntPtr.Zero;
        IntPtr outputPointer = IntPtr.Zero;
        if (input != Guid.Empty)
        {
            inputPointer = TypeInfo(Video, input);
        }

        if (output != Guid.Empty)
        {
            outputPointer = TypeInfo(Video, output);
        }

        try
        {
            if (MFTEnumEx(ref category, flags, inputPointer, outputPointer, out var activates, out var found) < 0)
            {
                count = 0;
                return IntPtr.Zero;
            }

            count = (int)found;
            return activates;
        }
        finally
        {
            if (inputPointer != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(inputPointer);
            }

            if (outputPointer != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(outputPointer);
            }
        }
    }

    static IntPtr TypeInfo(Guid major, Guid subtype)
    {
        var pointer = Marshal.AllocHGlobal(32);
        Marshal.StructureToPtr(major, pointer, false);
        Marshal.StructureToPtr(subtype, pointer + 16, false);
        return pointer;
    }

    static IntPtr CreateMediaType()
    {
        if (MFCreateMediaType(out var type) < 0)
        {
            throw new DesktopException("The hardware encoder could not start.");
        }

        return type;
    }

    static ulong Pack(uint high, uint low) => ((ulong)high << 32) | low;

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint coinit);

    [DllImport("ole32.dll")]
    static extern void CoUninitialize();

    [DllImport("mfplat.dll")]
    static extern int MFStartup(uint version, uint flags);

    [DllImport("mfplat.dll")]
    static extern int MFTEnumEx(ref Guid category, uint flags, IntPtr input, IntPtr output, out IntPtr activates, out uint count);

    [DllImport("mfplat.dll")]
    static extern int MFCreateMediaType(out IntPtr type);

    [DllImport("mfplat.dll")]
    static extern int MFCreateSample(out IntPtr sample);

    [DllImport("mfplat.dll")]
    static extern int MFCreateMemoryBuffer(uint max, out IntPtr buffer);

    [DllImport("mfplat.dll")]
    static extern int MFCreateDXGISurfaceBuffer(ref Guid iid, IntPtr surface, uint subresource, int bottomUp, out IntPtr buffer);

    [DllImport("mfplat.dll")]
    static extern int MFCreateDXGIDeviceManager(out uint token, out IntPtr manager);

    [DllImport("dxgi.dll")]
    static extern int CreateDXGIFactory1(ref Guid iid, out IntPtr factory);

    [DllImport("d3d11.dll")]
    static extern int D3D11CreateDevice(IntPtr adapter, int driverType, IntPtr software, uint flags, int[] levels, uint levelCount, uint sdk, out IntPtr device, out int chosen, out IntPtr context);
}

static class Com
{
    public static IntPtr Query(IntPtr com, Guid iid)
    {
        if (com == IntPtr.Zero)
        {
            return IntPtr.Zero;
        }

        var hr = Fn<Qi>(com, 0)(com, ref iid, out var result);
        return hr < 0 ? IntPtr.Zero : result;
    }

    public static void Release(IntPtr com)
    {
        if (com != IntPtr.Zero)
        {
            Fn<Rel>(com, 2)(com);
        }
    }

    public static void Release(ref IntPtr com)
    {
        Release(com);
        com = IntPtr.Zero;
    }

    public static IntPtr ImmediateContext(IntPtr device)
    {
        Fn<GetOne>(device, 40)(device, out var context);
        return context;
    }

    public static void Protect(IntPtr device)
    {
        var multithread = Query(device, new Guid("9B7E4E00-342C-4106-A19F-4F2704F689F0"));
        if (multithread != IntPtr.Zero)
        {
            Fn<SetBool>(multithread, 5)(multithread, 1);
            Release(multithread);
        }
    }

    public static IntPtr EnumAdapters(IntPtr factory, uint index)
    {
        return Fn<EnumOne>(factory, 7)(factory, index, out var adapter) < 0 ? IntPtr.Zero : adapter;
    }

    public static IntPtr EnumOutputs(IntPtr adapter, uint index)
    {
        return Fn<EnumOne>(adapter, 7)(adapter, index, out var output) < 0 ? IntPtr.Zero : output;
    }

    public static int OutputDesc(IntPtr output, IntPtr desc) => Fn<GetDesc>(output, 7)(output, desc);

    public static IntPtr? Duplicate(IntPtr output1, IntPtr device)
    {
        return Fn<Dup>(output1, 22)(output1, device, out var duplication) < 0 ? null : duplication;
    }

    public static int Acquire(IntPtr duplication, uint timeout, IntPtr info, out IntPtr resource)
        => Fn<AcquireFn>(duplication, 8)(duplication, timeout, info, out resource);

    public static void ReleaseFrame(IntPtr duplication) => Fn<Hr0>(duplication, 14)(duplication);

    public static void CopyResource(IntPtr context, IntPtr destination, IntPtr source) => Fn<CopyFn>(context, 47)(context, destination, source);

    public static void CopyBox(IntPtr context, IntPtr destination, IntPtr source, int width, int height)
        => CopyBox(context, destination, source, 0, width, height);

    /// Copies the top-left width×height of one subresource, such as one slice of a decoder's texture array.
    public static void CopyBox(IntPtr context, IntPtr destination, IntPtr source, uint sourceSubresource, int width, int height)
    {
        var box = Marshal.AllocHGlobal(24);
        try
        {
            Marshal.WriteInt32(box, 0, 0);
            Marshal.WriteInt32(box, 4, 0);
            Marshal.WriteInt32(box, 8, 0);
            Marshal.WriteInt32(box, 12, width);
            Marshal.WriteInt32(box, 16, height);
            Marshal.WriteInt32(box, 20, 1);
            Fn<CopyBoxFn>(context, 46)(context, destination, 0, 0, 0, 0, source, sourceSubresource, box);
        }
        finally
        {
            Marshal.FreeHGlobal(box);
        }
    }

    public static void UpdateTexture(IntPtr context, IntPtr texture, byte[] pixels, uint rowPitch)
    {
        var pinned = GCHandle.Alloc(pixels, GCHandleType.Pinned);
        try
        {
            Fn<UpdateFn>(context, 48)(context, texture, 0, IntPtr.Zero, pinned.AddrOfPinnedObject(), rowPitch, 0);
        }
        finally
        {
            pinned.Free();
        }
    }

    public static bool TextureSize(IntPtr texture, out int width, out int height, out uint format)
    {
        var desc = Marshal.AllocHGlobal(48);
        try
        {
            Fn<ReadDesc>(texture, 10)(texture, desc);
            width = Marshal.ReadInt32(desc, 0);
            height = Marshal.ReadInt32(desc, 4);
            format = (uint)Marshal.ReadInt32(desc, 16);
            return width > 0 && height > 0 && format != 0;
        }
        finally
        {
            Marshal.FreeHGlobal(desc);
        }
    }

    public static IntPtr CreateStagingTexture(IntPtr device, int width, int height, uint format)
    {
        var desc = new TextureDesc
        {
            Width = (uint)width,
            Height = (uint)height,
            MipLevels = 1,
            ArraySize = 1,
            Format = format,
            SampleCount = 1,
            Usage = 3,
            CpuAccess = 0x20000,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<TextureDesc>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            return Fn<CreateTex>(device, 5)(device, pointer, IntPtr.Zero, out var texture) < 0 ? IntPtr.Zero : texture;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static bool MapRead(IntPtr context, IntPtr texture, out IntPtr data, out int rowPitch)
        => MapRead(context, texture, 0, out data, out rowPitch, out _);

    /// Maps a staging texture for reading without waiting on the GPU. While the copy into it is still running this
    /// returns false with stillDrawing set, so the caller can retry later instead of holding the device lock.
    public static bool TryMapRead(IntPtr context, IntPtr texture, out IntPtr data, out int rowPitch, out bool stillDrawing)
        => MapRead(context, texture, 0x100000, out data, out rowPitch, out stillDrawing);

    static bool MapRead(IntPtr context, IntPtr texture, uint flags, out IntPtr data, out int rowPitch, out bool stillDrawing)
    {
        data = IntPtr.Zero;
        rowPitch = 0;
        stillDrawing = false;
        var mapped = Marshal.AllocHGlobal(16);
        try
        {
            var hr = Fn<MapFn>(context, 14)(context, texture, 0, 1, flags, mapped);
            if (hr < 0)
            {
                stillDrawing = hr == unchecked((int)0x887A000A);
                return false;
            }

            data = Marshal.ReadIntPtr(mapped);
            rowPitch = Marshal.ReadInt32(mapped, 8);
            if (data != IntPtr.Zero && rowPitch > 0)
            {
                return true;
            }

            Unmap(context, texture);
            return false;
        }
        finally
        {
            Marshal.FreeHGlobal(mapped);
        }
    }

    public static void Unmap(IntPtr context, IntPtr texture) => Fn<UnmapFn>(context, 15)(context, texture, 0);

    public static IntPtr CreateColorTexture(IntPtr device, int width, int height, uint format, uint bindFlags = 0x28)
    {
        var desc = new TextureDesc
        {
            Width = (uint)width,
            Height = (uint)height,
            MipLevels = 1,
            ArraySize = 1,
            Format = format,
            SampleCount = 1,
            BindFlags = bindFlags,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<TextureDesc>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            return Fn<CreateTex>(device, 5)(device, pointer, IntPtr.Zero, out var texture) < 0 ? IntPtr.Zero : texture;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static IntPtr CreateEnumerator(IntPtr videoDevice, IntPtr desc)
    {
        var hr = Fn<CreateEnum>(videoDevice, 10)(videoDevice, desc, out var enumerator);
        if (hr < 0)
        {
            Release(enumerator);
            Fail("CreateVideoProcessorEnumerator", hr);
        }

        return enumerator;
    }

    public static IntPtr CreateProcessor(IntPtr videoDevice, IntPtr enumerator)
    {
        var hr = Fn<CreateProc>(videoDevice, 4)(videoDevice, enumerator, 0, out var processor);
        if (hr < 0)
        {
            Release(processor);
            Fail("CreateVideoProcessor", hr);
        }

        return processor;
    }

    public static IntPtr CreateInputView(IntPtr videoDevice, IntPtr texture, IntPtr enumerator, int fourcc = 0x3231564E)
        => CreateInputView(videoDevice, texture, enumerator, 0, fourcc);

    /// An input view on one slice of a texture array, as a hardware decoder hands its pictures out.
    public static IntPtr CreateInputView(IntPtr videoDevice, IntPtr texture, IntPtr enumerator, uint arraySlice, int fourcc = 0x3231564E)
    {
        var pointer = Marshal.AllocHGlobal(16);
        try
        {
            for (var index = 0; index < 16; index++)
            {
                Marshal.WriteByte(pointer, index, 0);
            }

            Marshal.WriteInt32(pointer, 0, fourcc);
            Marshal.WriteInt32(pointer, 4, 1);
            Marshal.WriteInt32(pointer, 12, (int)arraySlice);
            var hr = Fn<CreateView>(videoDevice, 8)(videoDevice, texture, enumerator, pointer, out var view);
            if (hr < 0)
            {
                Release(view);
                Fail("CreateVideoProcessorInputView", hr);
            }

            return view;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static IntPtr CreateOutputView(IntPtr videoDevice, IntPtr texture, IntPtr enumerator)
    {
        var pointer = Marshal.AllocHGlobal(16);
        try
        {
            for (var index = 0; index < 16; index++)
            {
                Marshal.WriteByte(pointer, index, 0);
            }

            Marshal.WriteInt32(pointer, 0, 1);
            var hr = Fn<CreateView>(videoDevice, 9)(videoDevice, texture, enumerator, pointer, out var view);
            if (hr < 0)
            {
                Release(view);
                Fail("CreateVideoProcessorOutputView", hr);
            }

            return view;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static void SetOutputColor(IntPtr videoContext, IntPtr processor, int value)
    {
        var color = Marshal.AllocHGlobal(4);
        Marshal.WriteInt32(color, value);
        try
        {
            Fn<SetColorOut>(videoContext, 15)(videoContext, processor, color);
        }
        finally
        {
            Marshal.FreeHGlobal(color);
        }
    }

    /// Fills the part of the output that the stream does not cover with opaque black.
    public static void SetOutputBlack(IntPtr videoContext, IntPtr processor)
    {
        var color = Marshal.AllocHGlobal(16);
        try
        {
            Marshal.WriteInt32(color, 0, 0);
            Marshal.WriteInt32(color, 4, 0);
            Marshal.WriteInt32(color, 8, 0);
            Marshal.WriteInt32(color, 12, BitConverter.SingleToInt32Bits(1f));
            Fn<SetBackgroundFn>(videoContext, 14)(videoContext, processor, 0, color);
        }
        finally
        {
            Marshal.FreeHGlobal(color);
        }
    }

    public static void SetStreamColor(IntPtr videoContext, IntPtr processor, uint stream, int value)
    {
        var color = Marshal.AllocHGlobal(4);
        Marshal.WriteInt32(color, value);
        try
        {
            Fn<SetColorStream>(videoContext, 28)(videoContext, processor, stream, color);
        }
        finally
        {
            Marshal.FreeHGlobal(color);
        }
    }

    public static void SetRect(IntPtr videoContext, int slot, IntPtr processor, uint stream, int enable, DesktopCapture.Rect rect)
    {
        var pointer = Marshal.AllocHGlobal(16);
        Marshal.StructureToPtr(rect, pointer, false);
        try
        {
            Fn<SetRectVoid>(videoContext, slot)(videoContext, processor, stream, enable, pointer);
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static void Blt(IntPtr videoContext, IntPtr processor, IntPtr output, IntPtr input)
    {
        var stream = Marshal.AllocHGlobal(72);
        for (var index = 0; index < 72; index++)
        {
            Marshal.WriteByte(stream, index, 0);
        }

        Marshal.WriteInt32(stream, 0, 1);
        Marshal.WriteIntPtr(stream, 32, input);
        try
        {
            var hr = Fn<BltFn>(videoContext, 53)(videoContext, processor, output, 0, 1, stream);
            if (hr < 0)
            {
                Fail("VideoProcessorBlt", hr);
            }
        }
        finally
        {
            Marshal.FreeHGlobal(stream);
        }
    }

    public static IntPtr ChildDevice(IntPtr child)
    {
        Fn<GetDeviceFn>(child, 3)(child, out var result);
        return result;
    }

    static void Fail(string name, int hr) => throw new DesktopException($"The hardware encoder could not start. {name} {hr:X8}");

    public static void Flush(IntPtr context) => Fn<Hr0>(context, 111)(context);

    public static IntPtr Attributes(IntPtr transform)
    {
        return Fn<GetOne>(transform, 8)(transform, out var attributes) < 0 ? IntPtr.Zero : attributes;
    }

    public static int GetUint32(IntPtr attributes, Guid key)
    {
        return Fn<GetU32>(attributes, 7)(attributes, ref key, out var value) < 0 ? 0 : (int)value;
    }

    public static void SetUint32(IntPtr attributes, Guid key, uint value) => Fn<SetU32>(attributes, 21)(attributes, ref key, value);

    public static void SetBlob(IntPtr attributes, Guid key, byte[] bytes)
    {
        var pointer = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, pointer, bytes.Length);
            Fn<SetBlobFn>(attributes, 26)(attributes, ref key, pointer, (uint)bytes.Length);
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
        }
    }

    public static void SetUint64(IntPtr attributes, Guid key, ulong value) => Fn<SetU64>(attributes, 22)(attributes, ref key, value);

    public static void SetGuid(IntPtr attributes, Guid key, Guid value) => Fn<SetGuidFn>(attributes, 24)(attributes, ref key, ref value);

    public static void SetManager(IntPtr transform, IntPtr manager) => Fn<MessageFn>(transform, 23)(transform, 2, manager);

    public static void Message(IntPtr transform, int message, IntPtr param) => Fn<MessageFn>(transform, 23)(transform, message, param);

    public static int SetType(IntPtr transform, int slot, IntPtr type) => Fn<SetTypeFn>(transform, slot)(transform, 0, type, 0);

    public static int ProcessInput(IntPtr transform, IntPtr sample) => Fn<ProcessIn>(transform, 24)(transform, 0, sample, 0);

    public static IntPtr ProcessDecoderOutput(IntPtr transform)
    {
        var sample = ReadOutput(transform, out var hr);
        if (sample != IntPtr.Zero || hr != unchecked((int)0xC00D6D61))
        {
            return sample;
        }

        var type = Fn<GetAvailable>(transform, 14)(transform, 0, 0, out var mediaType) < 0 ? IntPtr.Zero : mediaType;
        if (type == IntPtr.Zero)
        {
            return IntPtr.Zero;
        }

        SetType(transform, 16, type);
        Release(type);
        return ReadOutput(transform, out _);
    }

    static IntPtr ReadOutput(IntPtr transform, out int hr)
    {
        var data = Marshal.AllocHGlobal(32);
        for (var index = 0; index < 32; index++)
        {
            Marshal.WriteByte(data, index, 0);
        }

        try
        {
            hr = Fn<ProcessOut>(transform, 25)(transform, 0, 1, data, out _);
            // The transform may hand back a collection of events with the sample. It belongs to the caller.
            Release(Marshal.ReadIntPtr(data, 24));
            var sample = Marshal.ReadIntPtr(data, 8);
            if (hr < 0)
            {
                Release(sample);
                return IntPtr.Zero;
            }

            return sample;
        }
        finally
        {
            Marshal.FreeHGlobal(data);
        }
    }

    public static uint DecoderProfileCount(IntPtr video) => Fn<ProfileCount>(video, 11)(video);

    public static Guid DecoderProfile(IntPtr video, uint index)
    {
        Fn<ProfileAt>(video, 12)(video, index, out var profile);
        return profile;
    }

    public static void AddBuffer(IntPtr sample, IntPtr buffer) => Fn<AddBuf>(sample, 42)(sample, buffer);

    public static void SetSampleTime(IntPtr sample, long time) => Fn<SetLong>(sample, 36)(sample, time);

    /// IMFSample::GetSampleTime, in 100 ns units. -1 when the sample has no time.
    public static long GetSampleTime(IntPtr sample) => Fn<GetLong>(sample, 35)(sample, out var time) < 0 ? -1 : time;

    public static void SetSampleDuration(IntPtr sample, long duration) => Fn<SetLong>(sample, 38)(sample, duration);

    public static IntPtr Contiguous(IntPtr sample)
    {
        if (Fn<GetOne>(sample, 41)(sample, out var buffer) < 0)
        {
            return IntPtr.Zero;
        }

        return buffer;
    }

    public static bool Lock(IntPtr buffer, out IntPtr pointer, out uint length)
    {
        var hr = Fn<LockFn>(buffer, 3)(buffer, out pointer, IntPtr.Zero, out length);
        return hr >= 0;
    }

    public static void Unlock(IntPtr buffer) => Fn<Hr0>(buffer, 4)(buffer);

    public static void SetLength(IntPtr buffer, uint length) => Fn<SetLen>(buffer, 6)(buffer, length);

    public static IntPtr? Activate(IntPtr activate)
    {
        var iid = Mf.Transform;
        return Fn<ActivateFn>(activate, 33)(activate, ref iid, out var transform) < 0 ? null : transform;
    }

    public static void ConfigureEncoder(IntPtr transform, int framesPerSecond)
    {
        var codec = Query(transform, Mf.CodecApi);
        if (codec == IntPtr.Zero)
        {
            return;
        }

        var rate = Math.Max(framesPerSecond, 1);
        try
        {
            // 50 Mbit/s is the ceiling for one frame. A still picture stays smaller.
            // CBR emits each frame on its own. Peak VBR held a frame until the next one arrived,
            // so a still video stayed slow and only cursor updates pushed the next frame in.
            // An hour between keyframes: one at the start, then only when the viewer asks.
            SetVariant(codec, Mf.RateMode, 19, 0);
            SetVariant(codec, Mf.MeanBitrate, 19, 50_000_000);
            SetVariant(codec, Mf.MaxBitrate, 19, 50_000_000);
            // 0 is the fast end of this setting. 100 is the slowest quality and kept every frame near 16 ms.
            SetVariant(codec, Mf.QualityVsSpeed, 19, 0);
            SetVariant(codec, Mf.BufferSize, 19, Math.Max(50_000_000 / rate, 1));
            SetVariant(codec, Mf.Gop, 19, rate * 60 * 60);
        }
        finally
        {
            Release(codec);
        }
    }

    public static void SetCodec(IntPtr transform, Guid key, ushort kind, int value)
    {
        var codec = Query(transform, Mf.CodecApi);
        if (codec == IntPtr.Zero)
        {
            return;
        }

        try
        {
            SetVariant(codec, key, kind, value);
        }
        finally
        {
            Release(codec);
        }
    }

    public static int ForceKey(IntPtr transform)
    {
        var codec = Query(transform, Mf.CodecApi);
        if (codec == IntPtr.Zero)
        {
            return -1;
        }

        try
        {
            // CODECAPI_AVEncVideoForceKeyFrame is a UINT32. The NVIDIA HEVC encoder ignores a VT_BOOL here,
            // so a viewer that lost a frame waited for a keyframe that never came.
            var hr = SetVariant(codec, Mf.ForceKeyframe, 19, 1);
            return hr >= 0 ? hr : SetVariant(codec, Mf.ForceKeyframe, 11, -1);
        }
        finally
        {
            Release(codec);
        }
    }

    public static IntPtr GetEvent(IntPtr generator)
    {
        return Fn<GetEventFn>(generator, 3)(generator, 1, out var mediaEvent) < 0 ? IntPtr.Zero : mediaEvent;
    }

    public static int BeginGetEvent(IntPtr generator, IntPtr callback)
    {
        return Fn<BeginEventFn>(generator, 4)(generator, callback, IntPtr.Zero);
    }

    public static int EndGetEvent(IntPtr generator, IntPtr result, out IntPtr mediaEvent)
    {
        var hr = Fn<EndEventFn>(generator, 5)(generator, result, out mediaEvent);
        if (hr < 0)
        {
            mediaEvent = IntPtr.Zero;
        }

        return hr;
    }

    public static uint EventType(IntPtr mediaEvent)
    {
        Fn<GetTypeFn>(mediaEvent, 33)(mediaEvent, out var type);
        return type;
    }

    /// Which slice of the texture array a decoded picture is in. A hardware decoder writes into one array.
    public static uint SubresourceIndex(IntPtr dxgi) => Fn<GetU32Plain>(dxgi, 4)(dxgi, out var index) < 0 ? 0 : index;

    public static IntPtr GetResource(IntPtr dxgi, Guid iid)
    {
        return Fn<GetRes>(dxgi, 3)(dxgi, ref iid, out var resource) < 0 ? IntPtr.Zero : resource;
    }

    public static void ResetDevice(IntPtr manager, IntPtr device, uint token) => Fn<ResetFn>(manager, 7)(manager, device, token);

    public static IntPtr CreateSwapChain(IntPtr factory, IntPtr device, IntPtr window, uint width, uint height)
    {
        var newer = Query(factory, Mf.Factory2);
        if (newer == IntPtr.Zero)
        {
            throw new DesktopException("This PC has no hardware HEVC decoder.");
        }

        var desc = new SwapDesc1
        {
            Width = width,
            Height = height,
            Format = 87,
            SampleCount = 1,
            BufferUsage = 32,
            BufferCount = 2,
            SwapEffect = 4,
            Alpha = 3,
            Flags = 0x800,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<SwapDesc1>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            if (Fn<CreateHwnd>(newer, 15)(newer, device, window, pointer, IntPtr.Zero, IntPtr.Zero, out var chain) < 0)
            {
                throw new DesktopException("This PC has no hardware HEVC decoder.");
            }

            return chain;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
            Release(newer);
        }
    }

    public static IntPtr CreateCompositionSwapChain(IntPtr factory, IntPtr device, uint width, uint height)
    {
        var newer = Query(factory, Mf.Factory2);
        if (newer == IntPtr.Zero)
        {
            return IntPtr.Zero;
        }

        var desc = new SwapDesc1
        {
            Width = width,
            Height = height,
            Format = 87,
            SampleCount = 1,
            BufferUsage = 32,
            BufferCount = 2,
            SwapEffect = 4,
            Alpha = 3,
            Flags = 0x800,
        };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<SwapDesc1>());
        Marshal.StructureToPtr(desc, pointer, false);
        try
        {
            return Fn<CreateComposition>(newer, 24)(newer, device, pointer, IntPtr.Zero, out var chain) < 0 ? IntPtr.Zero : chain;
        }
        finally
        {
            Marshal.FreeHGlobal(pointer);
            Release(newer);
        }
    }

    public static IntPtr BackBuffer(IntPtr chain)
    {
        var iid = Mf.Texture2D;
        return Fn<GetBufferFn>(chain, 9)(chain, 0, ref iid, out var texture) < 0 ? IntPtr.Zero : texture;
    }

    public static void Present(IntPtr chain)
    {
        if (Fn<PresentFn>(chain, 8)(chain, 0, 0x200) < 0)
        {
            Fn<PresentFn>(chain, 8)(chain, 0, 0);
        }
    }

    public static bool TryPresent(IntPtr chain) => Fn<PresentFn>(chain, 8)(chain, 0, 0x200) >= 0;

    /// Present with sync interval 1: the picture waits for the next refresh and is never replaced before it is shown.
    public static void PresentOnRefresh(IntPtr chain) => Fn<PresentFn>(chain, 8)(chain, 1, 0);

    public static void Resize(IntPtr chain, uint width, uint height) => Resize(chain, width, height, 0x800);

    public static void Resize(IntPtr chain, uint width, uint height, uint flags) => Fn<ResizeFn>(chain, 13)(chain, 0, width, height, 0, flags);

    static int SetVariant(IntPtr codec, Guid key, ushort kind, int value)
    {
        var variant = Marshal.AllocHGlobal(24);
        for (var index = 0; index < 24; index++)
        {
            Marshal.WriteByte(variant, index, 0);
        }

        Marshal.WriteInt16(variant, 0, (short)kind);
        Marshal.WriteInt32(variant, 8, value);
        try
        {
            return Fn<SetValueFn>(codec, 9)(codec, ref key, variant);
        }
        finally
        {
            Marshal.FreeHGlobal(variant);
        }
    }

    static T Fn<T>(IntPtr com, int slot) where T : Delegate
        => Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(com), slot * IntPtr.Size));

    delegate void GetDeviceFn(IntPtr self, out IntPtr device);
    delegate int Qi(IntPtr self, ref Guid iid, out IntPtr result);
    delegate uint Rel(IntPtr self);
    delegate int GetOne(IntPtr self, out IntPtr result);
    delegate int SetBool(IntPtr self, int value);
    delegate int EnumOne(IntPtr self, uint index, out IntPtr result);
    delegate int GetDesc(IntPtr self, IntPtr desc);
    delegate void ReadDesc(IntPtr self, IntPtr desc);
    delegate int Dup(IntPtr self, IntPtr device, out IntPtr duplication);
    delegate int AcquireFn(IntPtr self, uint timeout, IntPtr info, out IntPtr resource);
    delegate int Hr0(IntPtr self);
    delegate int CreateTex(IntPtr self, IntPtr desc, IntPtr initial, out IntPtr texture);
    delegate void CopyFn(IntPtr self, IntPtr destination, IntPtr source);
    delegate void CopyBoxFn(IntPtr self, IntPtr destination, uint destSubresource, uint x, uint y, uint z, IntPtr source, uint sourceSubresource, IntPtr box);
    delegate int MapFn(IntPtr self, IntPtr resource, uint subresource, uint type, uint flags, IntPtr mapped);
    delegate void UnmapFn(IntPtr self, IntPtr resource, uint subresource);
    delegate void UpdateFn(IntPtr self, IntPtr resource, uint subresource, IntPtr box, IntPtr data, uint rowPitch, uint depthPitch);
    delegate int CreateEnum(IntPtr self, IntPtr desc, out IntPtr enumerator);
    delegate int CreateProc(IntPtr self, IntPtr enumerator, uint rate, out IntPtr processor);
    delegate int CreateView(IntPtr self, IntPtr resource, IntPtr enumerator, IntPtr desc, out IntPtr view);
    delegate void SetRectVoid(IntPtr self, IntPtr processor, uint stream, int enable, IntPtr rect);
    delegate void SetColorOut(IntPtr self, IntPtr processor, IntPtr color);
    delegate void SetBackgroundFn(IntPtr self, IntPtr processor, int ycbcr, IntPtr color);
    delegate void SetColorStream(IntPtr self, IntPtr processor, uint stream, IntPtr color);
    delegate int BltFn(IntPtr self, IntPtr processor, IntPtr output, uint frame, uint count, IntPtr streams);
    delegate int GetU32(IntPtr self, ref Guid key, out uint value);
    delegate int SetU32(IntPtr self, ref Guid key, uint value);
    delegate int SetBlobFn(IntPtr self, ref Guid key, IntPtr buffer, uint size);
    delegate int SetU64(IntPtr self, ref Guid key, ulong value);
    delegate int SetGuidFn(IntPtr self, ref Guid key, ref Guid value);
    delegate int MessageFn(IntPtr self, int message, IntPtr param);
    delegate int SetTypeFn(IntPtr self, uint stream, IntPtr type, uint flags);
    delegate int ProcessIn(IntPtr self, uint stream, IntPtr sample, uint flags);
    delegate int ProcessOut(IntPtr self, uint flags, uint count, IntPtr buffers, out uint status);
    delegate int GetStreamType(IntPtr self, uint stream, out IntPtr type);
    delegate int GetAvailable(IntPtr self, uint stream, uint index, out IntPtr type);
    delegate uint ProfileCount(IntPtr self);
    delegate int ProfileAt(IntPtr self, uint index, out Guid profile);
    delegate int AddBuf(IntPtr self, IntPtr buffer);
    delegate int SetLong(IntPtr self, long value);
    delegate int GetLong(IntPtr self, out long value);
    delegate int LockFn(IntPtr self, out IntPtr data, IntPtr max, out uint current);
    delegate int SetLen(IntPtr self, uint length);
    delegate int ActivateFn(IntPtr self, ref Guid iid, out IntPtr obj);
    delegate int GetEventFn(IntPtr self, uint flags, out IntPtr mediaEvent);
    delegate int BeginEventFn(IntPtr self, IntPtr callback, IntPtr state);
    delegate int EndEventFn(IntPtr self, IntPtr result, out IntPtr mediaEvent);
    public delegate int CallbackQi(IntPtr self, ref Guid iid, out IntPtr result);
    public delegate uint CallbackCount(IntPtr self);
    public delegate int CallbackParams(IntPtr self, IntPtr flags, IntPtr queue);
    public delegate int CallbackInvoke(IntPtr self, IntPtr result);
    delegate int GetTypeFn(IntPtr self, out uint type);
    delegate int GetRes(IntPtr self, ref Guid iid, out IntPtr resource);
    delegate int GetU32Plain(IntPtr self, out uint value);
    delegate int ResetFn(IntPtr self, IntPtr device, uint token);
    delegate int CreateHwnd(IntPtr self, IntPtr device, IntPtr window, IntPtr desc, IntPtr fullscreen, IntPtr output, out IntPtr chain);

    delegate int CreateComposition(IntPtr self, IntPtr device, IntPtr desc, IntPtr output, out IntPtr chain);
    delegate int GetBufferFn(IntPtr self, uint index, ref Guid iid, out IntPtr texture);
    delegate int PresentFn(IntPtr self, uint sync, uint flags);
    delegate int ResizeFn(IntPtr self, uint count, uint width, uint height, uint format, uint flags);
    delegate int SetValueFn(IntPtr self, ref Guid key, IntPtr variant);

    [StructLayout(LayoutKind.Sequential)]
    struct TextureDesc
    {
        public uint Width;
        public uint Height;
        public uint MipLevels;
        public uint ArraySize;
        public uint Format;
        public uint SampleCount;
        public uint SampleQuality;
        public uint Usage;
        public uint BindFlags;
        public uint CpuAccess;
        public uint MiscFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SwapDesc1
    {
        public uint Width;
        public uint Height;
        public uint Format;
        public int Stereo;
        public uint SampleCount;
        public uint SampleQuality;
        public uint BufferUsage;
        public uint BufferCount;
        public uint Scaling;
        public uint SwapEffect;
        public uint Alpha;
        public uint Flags;
    }
}

static class NvBoost
{
    public static int Limit { get; private set; }

    public static void Release()
    {
        Apply(16);
    }

    static int Apply(uint pstate)
    {
        try
        {
            var query = QueryInterface(0x0150E828);
            if (query == IntPtr.Zero)
            {
                return unchecked((int)0xFFFFFFFE);
            }

            var initialize = Marshal.GetDelegateForFunctionPointer<InitFn>(query);
            var status = initialize();
            if (status != 0)
            {
                return status;
            }

            var enumeratePointer = QueryInterface(0xE5AC921F);
            var setPointer = QueryInterface(0x025BFB10);
            if (enumeratePointer == IntPtr.Zero || setPointer == IntPtr.Zero)
            {
                return unchecked((int)0xFFFFFFFD);
            }

            var enumerate = Marshal.GetDelegateForFunctionPointer<EnumFn>(enumeratePointer);
            var set = Marshal.GetDelegateForFunctionPointer<SetFn>(setPointer);
            var handles = new IntPtr[64];
            status = enumerate(handles, out var count);
            if (status != 0 || count == 0)
            {
                return status == 0 ? unchecked((int)0xFFFFFFFC) : status;
            }

            var limitsPointer = QueryInterface(0xFDFC7D49);
            LimitFn? limits = limitsPointer == IntPtr.Zero ? null : Marshal.GetDelegateForFunctionPointer<LimitFn>(limitsPointer);
            for (var index = 0; index < count; index++)
            {
                status = set(handles[index], pstate, 0);
                if (status != 0)
                {
                    status = set(handles[index], pstate, 2);
                }

                if (status != 0)
                {
                    return status;
                }

                if (limits is not null)
                {
                    Limit = limits(handles[index], 1, pstate);
                }
            }

            return 0;
        }
        catch (DllNotFoundException)
        {
            return unchecked((int)0xFFFFFFFB);
        }
        catch (EntryPointNotFoundException)
        {
            return unchecked((int)0xFFFFFFFA);
        }
    }

    [DllImport("nvapi64", EntryPoint = "nvapi_QueryInterface")]
    static extern IntPtr QueryInterface(uint id);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int InitFn();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int EnumFn([Out] IntPtr[] handles, out uint count);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int SetFn(IntPtr gpu, uint pstate, uint setType);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    delegate int LimitFn(IntPtr gpu, uint limitId, uint pstate);
}
