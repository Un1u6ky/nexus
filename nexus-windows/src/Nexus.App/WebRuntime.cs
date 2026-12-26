using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Dispatching;
using Nexus.RemoteAudio;
using Nexus.RemoteCamera;
using Nexus.RemoteDesktop;
using Nexus.VirtualDisplay;

namespace Nexus.App;

/// Runs what a browser asks the PC to do through Nexus Web: screen capture and H.264, remote input,
/// the browser camera and microphone as Nexus Camera/Microphone, and this PC's sound to browsers.
public sealed class WebRuntime : IDisposable
{
    readonly SessionModel model;
    readonly FeatureHub hub;
    readonly DispatcherQueue dispatcher;
    readonly WebInput input = new();
    readonly WebRemoteDesktop remoteDesktop;
    readonly object screenGate = new();
    readonly object mediaRelayGate = new();
    Guid? mediaRelayTarget;
    bool mediaRelayCamera;
    bool mediaRelayMicrophone;
    bool mediaRelaySending;
    DesktopCapture? capture;
    Thread? screenThread;
    volatile bool screenRunning;
    int screenWidth = 1920;
    int screenHeight = 1080;
    int screenFps = 60;
    bool screenVirtual;
    long lastAdapt = Environment.TickCount64;
    MicrophonePlayback? webMicrophone;
    CameraSurface? webCamera;
    int cameraWidth = 1920;
    int cameraHeight = 1080;
    bool webMicrophoneOn;
    bool webCameraOn;
    bool soundOn;
    bool disposed;

    public WebRuntime(SessionModel model, FeatureHub hub, DispatcherQueue dispatcher)
    {
        this.model = model;
        this.hub = hub;
        this.dispatcher = dispatcher;
        remoteDesktop = new WebRemoteDesktop(model);
        model.WebEvent = HandleEvent;
        model.Media += OnMedia;
    }

    /// True while a browser camera or microphone relayed to another PC uses this PC's media session.
    public bool IsRelayingMediaTo(Guid? id)
    {
        lock (mediaRelayGate)
        {
            return id is Guid target && mediaRelayTarget == target && (mediaRelayCamera || mediaRelayMicrophone);
        }
    }

    void HandleEvent(NexusEvent ev)
    {
        switch (ev)
        {
            case NexusEvent.WebInput inputEvent:
                if (inputEvent.Json.Contains("\"device\"", StringComparison.Ordinal))
                {
                    dispatcher.TryEnqueue(() =>
                    {
                        if (!remoteDesktop.HandleInput(inputEvent.Json))
                        {
                            _ = Task.Run(() => input.Handle(inputEvent.Json));
                        }
                    });
                }
                else if (!remoteDesktop.HandleInput(inputEvent.Json))
                {
                    _ = Task.Run(() => input.Handle(inputEvent.Json));
                }

                break;
            case NexusEvent.WebScreen screen:
                dispatcher.TryEnqueue(() =>
                {
                    if (!remoteDesktop.HandleScreen(screen.Json))
                    {
                        HandleScreen(screen.Json);
                    }
                });
                break;
            case NexusEvent.WebMedia media:
                dispatcher.TryEnqueue(() => HandleMedia(media.Json));
                break;
            case NexusEvent.WebSound sound:
                dispatcher.TryEnqueue(() => HandleSound(sound.Action));
                break;
        }
    }

    void HandleScreen(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            var action = root.TryGetProperty("action", out var value) ? value.GetString() : null;
            switch (action)
            {
                case "start":
                    screenVirtual = TryFlag(root, "virtual", out var virtualRequested) && virtualRequested;
                    StartScreen(Quality(root, "width", 1920), Quality(root, "height", 1080), Quality(root, "fps", 60));
                    break;
                case "stop":
                    StopScreen();
                    break;
                case "keyframe":
                case "refresh":
                    lock (screenGate)
                    {
                        capture?.RequestKeyframe();
                    }
                    break;
                case "quality":
                    StartScreen(Quality(root, "width", screenWidth), Quality(root, "height", screenHeight), Quality(root, "fps", screenFps), screenVirtual);
                    break;
                case "stats":
                    Adapt(root);
                    break;
            }
        }
        catch (JsonException)
        {
        }
    }

    static int Quality(JsonElement root, string name, int fallback) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetInt32() : fallback;

    static (int Width, int Height, int Fps) Step(int width, int height, int fps)
    {
        var size = width >= 3000 || height >= 2000 ? (3840, 2160)
            : width >= 2000 || height >= 1300 ? (2560, 1440)
            : width >= 1700 || height >= 1000 ? (1920, 1080)
            : (1280, 720);
        var rate = fps >= 90 ? 120 : fps >= 45 ? 60 : 30;
        return (size.Item1, size.Item2, rate);
    }

    static (int Width, int Height, int Fps) Lower(int width, int height, int fps) => fps >= 120 ? (width, height, 60)
        : fps >= 60 && width >= 3840 ? (2560, 1440, 60)
        : fps >= 60 && width >= 2560 ? (1920, 1080, 60)
        : fps >= 60 && width >= 1920 ? (1280, 720, 60)
        : fps >= 60 ? (width, height, 30)
        : width >= 1920 ? (1280, 720, 30)
        : (width, height, 30);

    void Adapt(JsonElement root)
    {
        var dropped = Quality(root, "dropped", 0);
        var latency = root.TryGetProperty("latencyMs", out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : 0;
        var queue = Quality(root, "queue", 0);
        if (dropped <= 2 && latency <= 250 && queue <= 2)
        {
            return;
        }
        var now = Environment.TickCount64;
        if (now - lastAdapt < 4000)
        {
            return;
        }
        lastAdapt = now;
        var next = Lower(screenWidth, screenHeight, screenFps);
        if (next != (screenWidth, screenHeight, screenFps))
        {
            StartScreen(next.Width, next.Height, next.Fps, screenVirtual);
        }
    }

    void StartScreen(int width, int height, int fps, bool virtualDisplay = false)
    {
        var size = Step(width, height, fps);
        StopScreen();
        screenVirtual = virtualDisplay;
        screenWidth = size.Width;
        screenHeight = size.Height;
        screenFps = size.Fps;
        DesktopCapture created;
        try
        {
            if (virtualDisplay)
            {
                var rate = screenFps >= 120 ? 120 : 60;
                var monitor = DisplayDriver.AddMonitor(screenWidth, screenHeight, rate);
                created = new DesktopCapture(screenFps, monitor, screenWidth, screenHeight, h264: true);
            }
            else
            {
                // The real main display unless the browser asked for its own virtual monitor.
                created = new DesktopCapture(screenFps, null, screenWidth, screenHeight, h264: true);
            }
        }
        catch (Exception error)
        {
            DisplayDriver.RemoveMonitor();
            model.WebReportError(virtualDisplay ? "core" : "no_screen_recording", error.Message);
            return;
        }
        lock (screenGate)
        {
            capture = created;
            screenRunning = true;
            screenThread = new Thread(() =>
            {
                while (screenRunning && !disposed)
                {
                    try
                    {
                        created.Grab(true);
                        var frame = created.EncodeNext();
                        if (frame is not null)
                        {
                            var timestamp = (ulong)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000;
                            model.WebScreenFrame(frame.Payload, timestamp, frame.Keyframe, (ushort)screenWidth, (ushort)screenHeight, (ushort)screenFps);
                        }
                        else
                        {
                            Thread.Sleep(1);
                        }
                    }
                    catch (Exception)
                    {
                        Thread.Sleep(5);
                    }
                }
            })
            {
                IsBackground = true,
                Name = "nexus-web-screen",
            };
            screenThread.Start();
        }
    }

    void StopScreen()
    {
        Thread? thread;
        DesktopCapture? old;
        lock (screenGate)
        {
            screenRunning = false;
            thread = screenThread;
            old = capture;
            screenThread = null;
            capture = null;
        }
        if (thread is not null && thread != Thread.CurrentThread)
        {
            thread.Join(500);
        }
        old?.Dispose();
        if (screenVirtual)
        {
            DisplayDriver.RemoveMonitor();
        }
    }

    [DllImport("user32.dll")]
    static extern int GetSystemMetrics(int index);

    static bool TryFlag(JsonElement root, string name, out bool value)
    {
        if (root.TryGetProperty(name, out var element) && element.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            value = element.GetBoolean();
            return true;
        }
        value = false;
        return false;
    }

    void CloseLocalWebMedia()
    {
        if (webCamera is not null)
        {
            webCamera.Dispose();
            webCamera = null;
        }

        if (webMicrophone is not null)
        {
            webMicrophone.Reset();
            webMicrophone.Dispose();
            webMicrophone = null;
        }

        webCameraOn = false;
        webMicrophoneOn = false;
    }

    void HandleMedia(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            var camera = TryFlag(root, "camera", out var cameraValue) && cameraValue;
            var microphone = TryFlag(root, "microphone", out var microphoneValue) && microphoneValue;
            var requested = root.TryGetProperty("device", out var deviceValue) && deviceValue.ValueKind == JsonValueKind.String
                && Guid.TryParse(deviceValue.GetString(), out var parsed) ? parsed : (Guid?)null;
            var target = requested == model.LocalId ? null : requested;
            lock (mediaRelayGate)
            {
                if (target != mediaRelayTarget)
                {
                    if (mediaRelayTarget is Guid old)
                    {
                        model.SendFeature(old, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
                    }

                    if (mediaRelaySending)
                    {
                        model.StopMedia();
                        mediaRelaySending = false;
                    }

                    mediaRelayTarget = target;
                }

                if (target is Guid id)
                {
                    CloseLocalWebMedia();
                    if (camera || microphone)
                    {
                        mediaRelayCamera = camera;
                        mediaRelayMicrophone = microphone;
                        var payload = JsonSerializer.Serialize(new { feature = "camera", kind = "web-open", camera, microphone });
                        model.SendFeature(id, payload);
                    }
                    else
                    {
                        model.SendFeature(id, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
                        mediaRelayCamera = false;
                        mediaRelayMicrophone = false;
                        if (mediaRelaySending)
                        {
                            model.StopMedia();
                            mediaRelaySending = false;
                        }

                        mediaRelayTarget = null;
                    }

                    return;
                }

                mediaRelayCamera = false;
                mediaRelayMicrophone = false;
            }
            if (camera && webCamera is null)
            {
                webCamera = new CameraSurface();
                webCamera.SetPreview(false);
            }
            if (!camera && webCamera is not null)
            {
                webCamera.Dispose();
                webCamera = null;
            }
            webCameraOn = camera;
            if (microphone && webMicrophone is null)
            {
                webMicrophone = new MicrophonePlayback();
                _ = webMicrophone.StartAsync();
            }
            if (!microphone && webMicrophone is not null)
            {
                webMicrophone.Reset();
                webMicrophone.Dispose();
                webMicrophone = null;
            }
            webMicrophoneOn = microphone;
        }
        catch (JsonException)
        {
        }
    }

    void OnMedia(NexusMedia media)
    {
        switch (media)
        {
            case NexusMedia.Opened opened:
            {
                bool ready = false;
                bool relayCamera;
                bool relayMicrophone;
                lock (mediaRelayGate)
                {
                    if (mediaRelayTarget is Guid target && opened.Device == target && (mediaRelayCamera || mediaRelayMicrophone))
                    {
                        mediaRelaySending = true;
                        ready = true;
                    }

                    relayCamera = mediaRelayCamera;
                    relayMicrophone = mediaRelayMicrophone;
                }

                if (ready)
                {
                    model.MediaReady(
                        relayCamera ? 1920 : 0,
                        relayCamera ? 1080 : 0,
                        relayCamera ? 30 : 0,
                        relayMicrophone ? 48_000u : 0,
                        relayMicrophone ? 1 : 0
                    );
                }

                break;
            }
            case NexusMedia.Stopped:
                lock (mediaRelayGate)
                {
                    mediaRelaySending = false;
                }

                break;
            case NexusMedia.Video video:
            {
                bool relay;
                lock (mediaRelayGate)
                {
                    relay = mediaRelaySending;
                }

                if (relay)
                {
                    model.MediaSend(true, video.Keyframe, video.TimestampUs, video.Bytes);
                    break;
                }

                if (webCameraOn)
                {
                    webCamera?.Submit(video.Bytes, video.Keyframe, cameraWidth, cameraHeight, video.TimestampUs);
                }

                break;
            }
            case NexusMedia.Audio audio:
            {
                bool relay;
                lock (mediaRelayGate)
                {
                    relay = mediaRelaySending;
                }

                if (relay)
                {
                    model.MediaSend(false, false, audio.TimestampUs, audio.Bytes);
                    break;
                }

                if (webMicrophoneOn)
                {
                    webMicrophone?.Push(audio.Bytes);
                }

                break;
            }
        }
    }

    void HandleSound(string action)
    {
        if (action == "mute")
        {
            hub.Streaming.SetWebMute(true);
            return;
        }
        if (action == "unmute")
        {
            hub.Streaming.SetWebMute(false);
            return;
        }
        if (action == "start")
        {
            if (soundOn)
            {
                return;
            }
            soundOn = true;
            hub.Streaming.StartWebSound((time, data, length) =>
            {
                var copy = new byte[length];
                Buffer.BlockCopy(data, 0, copy, 0, length);
                model.WebSoundAudio(time, copy);
            }, failed => model.WebReportError("sound_failed", failed));
        }
        else
        {
            soundOn = false;
            hub.Streaming.StopWebSound();
        }
    }

    public void Dispose()
    {
        if (disposed)
        {
            return;
        }
        disposed = true;
        model.Media -= OnMedia;
        model.WebEvent = null;
        lock (mediaRelayGate)
        {
            if (mediaRelayTarget is Guid target)
            {
                model.SendFeature(target, "{\"feature\":\"camera\",\"kind\":\"web-stop\"}");
                mediaRelayTarget = null;
            }

            if (mediaRelaySending)
            {
                mediaRelaySending = false;
                model.StopMedia();
            }

            mediaRelayCamera = false;
            mediaRelayMicrophone = false;
        }

        remoteDesktop.Dispose();
        StopScreen();
        input.Dispose();
        CloseLocalWebMedia();
        if (soundOn)
        {
            soundOn = false;
            hub.Streaming.StopWebSound();
        }
    }
}

/// Validates browser input and inserts it with SendInput. Held buttons and keys are released after two
/// seconds without events, on stop, and when the app closes.
sealed class WebInput : IDisposable
{
    readonly object gate = new();
    readonly HashSet<int> buttons = [];
    readonly HashSet<ushort> keys = [];
    readonly Timer timer;
    bool active;
    double x = 0.5;
    double y = 0.5;

    public WebInput()
    {
        timer = new Timer(_ => ReleaseAll(), null, Timeout.Infinite, Timeout.Infinite);
    }

    public void Handle(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (!root.TryGetProperty("kind", out var kindElement))
            {
                return;
            }
            var kind = kindElement.GetString();
            if (kind == "control")
            {
                var action = root.TryGetProperty("action", out var value) ? value.GetString() : null;
                lock (gate)
                {
                    if (action == "start")
                    {
                        active = true;
                    }
                    else if (action == "stop")
                    {
                        ReleaseAllLocked();
                        active = false;
                        timer.Change(Timeout.Infinite, Timeout.Infinite);
                    }
                    else if (action == "release")
                    {
                        ReleaseAllLocked();
                    }
                }
                return;
            }
            lock (gate)
            {
                if (!active)
                {
                    return;
                }
                if (kind == "pointer")
                {
                    Pointer(root);
                }
                else if (kind == "key")
                {
                    Key(root);
                }
                TimerReset();
            }
        }
        catch (JsonException)
        {
        }
    }

    void TimerReset()
    {
        timer.Change(2000, Timeout.Infinite);
    }

    void Pointer(JsonElement root)
    {
        if (!root.TryGetProperty("action", out var actionValue))
        {
            return;
        }
        if (root.TryGetProperty("x", out var xv) && xv.ValueKind == JsonValueKind.Number)
        {
            x = Math.Clamp(xv.GetDouble(), 0, 1);
        }
        if (root.TryGetProperty("y", out var yv) && yv.ValueKind == JsonValueKind.Number)
        {
            y = Math.Clamp(yv.GetDouble(), 0, 1);
        }
        var width = Math.Max(1, GetSystemMetrics(0));
        var height = Math.Max(1, GetSystemMetrics(1));
        var px = (int)Math.Round(x * (width - 1));
        var py = (int)Math.Round(y * (height - 1));
        switch (actionValue.GetString())
        {
            case "move":
                DesktopInput.Move(px, py);
                break;
            case "button":
                if (root.TryGetProperty("button", out var buttonValue) && buttonValue.ValueKind == JsonValueKind.Number
                    && root.TryGetProperty("pressed", out var pressedValue) && pressedValue.ValueKind is JsonValueKind.True or JsonValueKind.False)
                {
                    var button = buttonValue.GetInt32();
                    var pressed = pressedValue.GetBoolean();
                    if (pressed)
                    {
                        buttons.Add(button);
                    }
                    else
                    {
                        buttons.Remove(button);
                    }
                    DesktopInput.Button(px, py, (byte)Math.Clamp(button, 0, 2), pressed);
                }
                break;
            case "wheel":
                if (root.TryGetProperty("delta", out var deltaValue) && deltaValue.ValueKind == JsonValueKind.Number)
                {
                    var vertical = (int)Math.Clamp(Math.Round(deltaValue.GetDouble() * 10), short.MinValue, short.MaxValue);
                    var horizontal = 0;
                    if (root.TryGetProperty("deltaX", out var deltaXValue) && deltaXValue.ValueKind == JsonValueKind.Number)
                    {
                        horizontal = (int)Math.Clamp(Math.Round(deltaXValue.GetDouble() * 10), short.MinValue, short.MaxValue);
                    }
                    DesktopInput.Wheel(horizontal, vertical);
                }
                break;
        }
    }

    void Key(JsonElement root)
    {
        if (!root.TryGetProperty("action", out var actionValue))
        {
            return;
        }
        var action = actionValue.GetString();
        if (action == "text")
        {
            if (root.TryGetProperty("text", out var text) && text.ValueKind == JsonValueKind.String)
            {
                DesktopInput.TypeText(text.GetString() ?? "");
            }
            return;
        }
        if (action is not ("down" or "up") || !root.TryGetProperty("code", out var codeValue) || codeValue.ValueKind != JsonValueKind.String)
        {
            return;
        }
        if (WebKeys.Map(codeValue.GetString() ?? "") is not ushort virtualKey)
        {
            return;
        }
        byte modifiers = 0;
        if (root.TryGetProperty("modifiers", out var list) && list.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in list.EnumerateArray())
            {
                modifiers |= (item.GetString() ?? "").ToLowerInvariant() switch
                {
                    "shift" => MacKeys.Shift,
                    "control" or "ctrl" => MacKeys.Control,
                    "alt" or "option" => MacKeys.Option,
                    "cmd" or "command" or "meta" => MacKeys.Command,
                    _ => (byte)0,
                };
            }
        }
        var down = action == "down";
        if (down)
        {
            keys.Add(virtualKey);
        }
        else
        {
            keys.Remove(virtualKey);
        }
        DesktopInput.Key(virtualKey, down, modifiers);
    }

    void ReleaseAll()
    {
        lock (gate)
        {
            ReleaseAllLocked();
        }
    }

    void ReleaseAllLocked()
    {
        foreach (var button in buttons.ToArray())
        {
            DesktopInput.Button(0, 0, (byte)Math.Clamp(button, 0, 2), false);
        }
        buttons.Clear();
        foreach (var key in keys.ToArray())
        {
            DesktopInput.Key(key, false, 0);
        }
        keys.Clear();
    }

    public void Dispose()
    {
        timer.Dispose();
        lock (gate)
        {
            ReleaseAllLocked();
            active = false;
        }
    }

    [DllImport("user32.dll")]
    static extern int GetSystemMetrics(int index);
}

static class WebKeys
{
    public static ushort? Map(string code)
    {
        if (code.Length == 4 && code.StartsWith("Key", StringComparison.Ordinal) && code[3] is >= 'A' and <= 'Z')
        {
            return (ushort)('A' + (code[3] - 'A'));
        }
        if (code.Length == 6 && code.StartsWith("Digit", StringComparison.Ordinal) && code[5] is >= '0' and <= '9')
        {
            return (ushort)('0' + (code[5] - '0'));
        }
        return code switch
        {
            "Space" => 0x20,
            "Enter" => 0x0D,
            "NumpadEnter" => 0x0D,
            "Tab" => 0x09,
            "Backspace" => 0x08,
            "Escape" => 0x1B,
            "Delete" => 0x2E,
            "Home" => 0x24,
            "End" => 0x23,
            "PageUp" => 0x21,
            "PageDown" => 0x22,
            "ArrowLeft" => 0x25,
            "ArrowUp" => 0x26,
            "ArrowRight" => 0x27,
            "ArrowDown" => 0x28,
            "ShiftLeft" => 0xA0,
            "ShiftRight" => 0xA1,
            "ControlLeft" => 0xA2,
            "ControlRight" => 0xA3,
            "AltLeft" => 0xA4,
            "AltRight" => 0xA5,
            "MetaLeft" => 0x5B,
            "MetaRight" => 0x5C,
            "CapsLock" => 0x14,
            "Minus" => 0xBD,
            "Equal" => 0xBB,
            "BracketLeft" => 0xDB,
            "BracketRight" => 0xDD,
            "Backslash" => 0xDC,
            "Semicolon" => 0xBA,
            "Quote" => 0xDE,
            "Backquote" => 0xC0,
            "Comma" => 0xBC,
            "Period" => 0xBE,
            "Slash" => 0xBF,
            "F1" => 0x70,
            "F2" => 0x71,
            "F3" => 0x72,
            "F4" => 0x73,
            "F5" => 0x74,
            "F6" => 0x75,
            "F7" => 0x76,
            "F8" => 0x77,
            "F9" => 0x78,
            "F10" => 0x79,
            "F11" => 0x7A,
            "F12" => 0x7B,
            "Numpad0" => 0x60,
            "Numpad1" => 0x61,
            "Numpad2" => 0x62,
            "Numpad3" => 0x63,
            "Numpad4" => 0x64,
            "Numpad5" => 0x65,
            "Numpad6" => 0x66,
            "Numpad7" => 0x67,
            "Numpad8" => 0x68,
            "Numpad9" => 0x69,
            "NumpadMultiply" => 0x6A,
            "NumpadAdd" => 0x6B,
            "NumpadSubtract" => 0x6D,
            "NumpadDecimal" => 0x6E,
            "NumpadDivide" => 0x6F,
            _ => null,
        };
    }
}
