using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text.Json;
using Nexus.DeviceDiscovery;
using Nexus.Pairing;
using Nexus.RemoteCamera;
using Nexus.RemoteDesktop;

namespace Nexus.App;

/// Relays browser screen viewing and input to another trusted computer over NXRD. This PC stays the
/// only HTTPS peer for the browser: it decodes the remote HEVC screen, encodes H.264 for the browser,
/// and sends browser input back through the remote viewer.
public sealed class WebRemoteDesktop : IDisposable
{
    sealed class Session
    {
        public required Guid Device { get; init; }
        public required DesktopViewer Viewer { get; init; }
        public required string Host { get; init; }
        public required ushort Port { get; init; }
        public (int Width, int Height)? Display { get; init; }
        public readonly ConcurrentQueue<string> Inputs = new();
        public readonly object Sync = new();
        public Thread? Thread;
        public Nv12H264Encoder? Encoder;
        public volatile bool Running = true;
        public volatile bool Screen;
        public volatile bool InputActive;
        public volatile bool KeyframeWanted;
        public int Width = 1920;
        public int Height = 1080;
        public int Fps = 60;
        public string Status = "";
        public long LastInput;
        public double PointerX = 0.5;
        public double PointerY = 0.5;
        public readonly HashSet<int> HeldButtons = new();
        public readonly HashSet<ushort> HeldKeys = new();
        public bool Reported;
    }

    readonly SessionModel model;
    readonly object gate = new();
    readonly Dictionary<Guid, Session> sessions = new();
    bool disposed;

    public WebRemoteDesktop(SessionModel model)
    {
        this.model = model;
    }

    static JsonDocument? Parse(string json)
    {
        try
        {
            return JsonDocument.Parse(json);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    static Guid? DeviceOf(JsonElement root) =>
        root.TryGetProperty("device", out var value) && value.ValueKind == JsonValueKind.String && Guid.TryParse(value.GetString(), out var id)
            ? id
            : null;

    static string? StringOf(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    static bool BoolOf(JsonElement root, string name, bool fallback = false) =>
        root.TryGetProperty(name, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False ? value.GetBoolean() : fallback;

    static int IntOf(JsonElement root, string name, int fallback) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var number) ? number : fallback;

    static double DoubleOf(JsonElement root, string name, double fallback) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out var number) ? number : fallback;

    (string Host, ushort Port)? Endpoint(Guid id)
    {
        var device = model.Devices.FirstOrDefault(item => item.DeviceId == id && item.Trust == TrustState.Trusted && item.Online);
        var lan = device?.Lan?.Host;
        if (string.IsNullOrWhiteSpace(lan))
        {
            return null;
        }

        var host = DesktopTarget.Choose(lan, null, true, true);
        if (string.IsNullOrWhiteSpace(host))
        {
            host = lan.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault();
        }

        return string.IsNullOrWhiteSpace(host) ? null : (host, DesktopTarget.Port);
    }

    Session? EnsureSession(Guid device, (int Width, int Height)? display)
    {
        lock (gate)
        {
            if (sessions.TryGetValue(device, out var existing))
            {
                if (existing.Running)
                {
                    return existing;
                }

                sessions.Remove(device);
            }
        }

        var endpoint = Endpoint(device);
        if (endpoint is null)
        {
            model.WebReportError("device_offline", "That computer is not on this network.");
            return null;
        }

        var viewer = new DesktopViewer();
        viewer.SetIdentity(model.DevicePublicKey(), model.AgreeUdp);
        var session = new Session
        {
            Device = device,
            Viewer = viewer,
            Host = endpoint.Value.Host,
            Port = endpoint.Value.Port,
            Display = display,
        };
        viewer.Status += text =>
        {
            session.Status = text;
            if (text.Contains("declined", StringComparison.OrdinalIgnoreCase) && !session.Reported)
            {
                session.Reported = true;
                model.WebReportError("permission", text);
            }
        };
        viewer.OnDecoded = (nv12, width, height) => OnDecoded(session, nv12, width, height);
        lock (gate)
        {
            if (disposed)
            {
                viewer.Dispose();
                return null;
            }

            if (sessions.TryGetValue(device, out var raced))
            {
                viewer.Dispose();
                return raced;
            }

            sessions[device] = session;
        }

        session.Thread = new Thread(() => Run(session))
        {
            IsBackground = true,
            Name = "nexus-web-remote-" + device.ToString("N")[..8],
        };
        session.Thread.SetApartmentState(ApartmentState.STA);
        session.Thread.Start();
        return session;
    }

    void Run(Session session)
    {
        var joined = CoInitializeEx(IntPtr.Zero, 2) >= 0;
        try
        {
            session.Viewer.ArmWait();
            try
            {
                session.Viewer.Open(
                    session.Host,
                    session.Port,
                    model.PresenceId() ?? Guid.NewGuid(),
                    session.Device,
                    session.Display
                );
            }
            catch (Exception error)
            {
                if (!disposed && session.Running)
                {
                    model.WebReportError("device_offline", error.Message);
                }

                return;
            }

            session.Viewer.AttachHeadless();
            var viewer = session.Viewer;
            while (!disposed && session.Running && viewer.Running && !viewer.Interrupted)
            {
                DrainInputs(session);
                if (session.KeyframeWanted)
                {
                    session.KeyframeWanted = false;
                    viewer.AskKeyframe();
                    lock (session.Sync)
                    {
                        session.Encoder?.RequestKeyframe();
                    }
                }

                viewer.Pump(null);
                if (!viewer.Incoming)
                {
                    viewer.Wait(10);
                }
            }

            if (!disposed && session.Running && !session.Reported)
            {
                var status = session.Status;
                if (status.Contains("stopped", StringComparison.OrdinalIgnoreCase))
                {
                    session.Reported = true;
                    model.WebReportError("session", status.Length > 0 ? status : "The other computer stopped sharing.");
                }
            }
        }
        catch (Exception error)
        {
            if (!disposed && session.Running && !session.Reported)
            {
                session.Reported = true;
                model.WebReportError("core", error.Message);
            }
        }
        finally
        {
            session.Running = false;
            lock (gate)
            {
                if (sessions.TryGetValue(session.Device, out var current) && ReferenceEquals(current, session))
                {
                    sessions.Remove(session.Device);
                }
            }

            Nv12H264Encoder? encoder;
            lock (session.Sync)
            {
                encoder = session.Encoder;
                session.Encoder = null;
            }

            encoder?.Dispose();
            session.Viewer.Close();
            session.Viewer.Dispose();
            if (joined)
            {
                CoUninitialize();
            }
        }
    }

    void DrainInputs(Session session)
    {
        while (session.Inputs.TryDequeue(out var json))
        {
            ProcessInput(session, json);
        }

        if (session.InputActive && Environment.TickCount64 - session.LastInput >= 2000)
        {
            ReleaseInput(session);
            session.LastInput = Environment.TickCount64;
        }
    }

    void ProcessInput(Session session, string json)
    {
        using var document = Parse(json);
        if (document is null)
        {
            return;
        }

        var root = document.RootElement;
        var kind = StringOf(root, "kind");
        var viewer = session.Viewer;
        if (kind == "control")
        {
            switch (StringOf(root, "action"))
            {
                case "start":
                    session.InputActive = true;
                    session.LastInput = Environment.TickCount64;
                    break;
                case "release":
                    ReleaseInput(session);
                    session.LastInput = Environment.TickCount64;
                    break;
                case "stop":
                    ReleaseInput(session);
                    session.InputActive = false;
                    if (!session.Screen)
                    {
                        session.Running = false;
                    }

                    break;
            }

            return;
        }

        if (!session.InputActive)
        {
            return;
        }

        if (kind == "pointer")
        {
            var action = StringOf(root, "action");
            var x = Math.Clamp(DoubleOf(root, "x", session.PointerX), 0, 1);
            var y = Math.Clamp(DoubleOf(root, "y", session.PointerY), 0, 1);
            switch (action)
            {
                case "move":
                    session.PointerX = x;
                    session.PointerY = y;
                    viewer.Move(x, y, 1, 1);
                    break;
                case "button":
                {
                    var button = Math.Clamp(IntOf(root, "button", 0), 0, 4);
                    var pressed = BoolOf(root, "pressed");
                    if (pressed)
                    {
                        session.HeldButtons.Add(button);
                    }
                    else
                    {
                        session.HeldButtons.Remove(button);
                    }

                    session.PointerX = x;
                    session.PointerY = y;
                    viewer.Button((byte)button, pressed, x, y, 1, 1);
                    break;
                }
                case "wheel":
                {
                    var delta = Math.Clamp((int)Math.Round(DoubleOf(root, "delta", 0) * 10), short.MinValue, short.MaxValue);
                    if (delta != 0)
                    {
                        viewer.Scroll((short)delta);
                    }

                    break;
                }
            }
        }
        else if (kind == "key")
        {
            var action = StringOf(root, "action");
            if (action == "text")
            {
                var text = StringOf(root, "text") ?? "";
                foreach (var character in text)
                {
                    SendText(session, character);
                }
            }
            else if (action is "down" or "up")
            {
                if (MapCode(StringOf(root, "code"), out var code))
                {
                    var modifiers = Modifiers(root);
                    var down = action == "down";
                    if (down)
                    {
                        session.HeldKeys.Add(code);
                    }
                    else
                    {
                        session.HeldKeys.Remove(code);
                    }

                    viewer.Key(code, down, modifiers);
                }
            }
        }

        session.LastInput = Environment.TickCount64;
    }

    static void SendText(Session session, char character)
    {
        var viewer = session.Viewer;
        if (character is '\n' or '\r')
        {
            TapKey(viewer, 0x24, 0);
            return;
        }

        if (character == '\t')
        {
            TapKey(viewer, 0x30, 0);
            return;
        }

        if (character == ' ')
        {
            TapKey(viewer, 0x31, 0);
            return;
        }

        if (!TextKey(character, out var code, out var shift))
        {
            return;
        }

        if (shift)
        {
            viewer.Key(code, true, 1);
            viewer.Key(code, false, 0);
        }
        else
        {
            viewer.Key(code, true, 0);
            viewer.Key(code, false, 0);
        }
    }

    static void TapKey(DesktopViewer viewer, ushort code, byte modifiers)
    {
        viewer.Key(code, true, modifiers);
        viewer.Key(code, false, 0);
    }

    void ReleaseInput(Session session)
    {
        var viewer = session.Viewer;
        foreach (var button in session.HeldButtons.ToArray())
        {
            viewer.Button((byte)button, false, session.PointerX, session.PointerY, 1, 1);
        }

        session.HeldButtons.Clear();
        foreach (var code in session.HeldKeys.ToArray())
        {
            viewer.Key(code, false, 0);
        }

        session.HeldKeys.Clear();
    }

    static byte Modifiers(JsonElement root)
    {
        byte mask = 0;
        if (!root.TryGetProperty("modifiers", out var value) || value.ValueKind != JsonValueKind.Array)
        {
            return 0;
        }

        foreach (var item in value.EnumerateArray())
        {
            var name = item.GetString()?.ToLowerInvariant();
            switch (name)
            {
                case "shift":
                    mask |= MacKeys.Shift;
                    break;
                case "control":
                case "ctrl":
                    mask |= MacKeys.Control;
                    break;
                case "alt":
                case "option":
                    mask |= MacKeys.Option;
                    break;
                case "cmd":
                case "command":
                case "meta":
                    mask |= MacKeys.Command;
                    break;
                case "caps":
                case "capslock":
                    mask |= MacKeys.Caps;
                    break;
            }
        }

        return mask;
    }

    static bool MapCode(string? name, out ushort mac)
    {
        mac = 0;
        if (name is null || WebKeys.Map(name) is not ushort virtualKey)
        {
            return false;
        }

        return MacKeys.TryVirtualKeyToMac(virtualKey, out mac);
    }

    static bool TextKey(char character, out ushort mac, out bool shift)
    {
        mac = 0;
        shift = false;
        ushort virtualKey;
        switch (character)
        {
            case >= 'a' and <= 'z':
                virtualKey = (ushort)('A' + (character - 'a'));
                break;
            case >= 'A' and <= 'Z':
                virtualKey = (ushort)character;
                shift = true;
                break;
            case >= '0' and <= '9':
                virtualKey = (ushort)character;
                break;
            case ' ':
                return MapCode("Space", out mac);
            case '\n':
            case '\r':
                return MapCode("Enter", out mac);
            case '\t':
                return MapCode("Tab", out mac);
            default:
                if (!SymbolKey(character, out virtualKey, out shift))
                {
                    return false;
                }

                break;
        }

        return MacKeys.TryVirtualKeyToMac(virtualKey, out mac);
    }

    static bool SymbolKey(char character, out ushort virtualKey, out bool shift)
    {
        shift = false;
        virtualKey = 0;
        switch (character)
        {
            case '!': virtualKey = 0x31; shift = true; return true;
            case '@': virtualKey = 0x32; shift = true; return true;
            case '#': virtualKey = 0x33; shift = true; return true;
            case '$': virtualKey = 0x34; shift = true; return true;
            case '%': virtualKey = 0x35; shift = true; return true;
            case '^': virtualKey = 0x36; shift = true; return true;
            case '&': virtualKey = 0x37; shift = true; return true;
            case '*': virtualKey = 0x38; shift = true; return true;
            case '(': virtualKey = 0x39; shift = true; return true;
            case ')': virtualKey = 0x30; shift = true; return true;
            case '-': virtualKey = 0xBD; return true;
            case '_': virtualKey = 0xBD; shift = true; return true;
            case '=': virtualKey = 0xBB; return true;
            case '+': virtualKey = 0xBB; shift = true; return true;
            case '[': virtualKey = 0xDB; return true;
            case '{': virtualKey = 0xDB; shift = true; return true;
            case ']': virtualKey = 0xDD; return true;
            case '}': virtualKey = 0xDD; shift = true; return true;
            case '\\': virtualKey = 0xDC; return true;
            case '|': virtualKey = 0xDC; shift = true; return true;
            case ';': virtualKey = 0xBA; return true;
            case ':': virtualKey = 0xBA; shift = true; return true;
            case '\'': virtualKey = 0xDE; return true;
            case '"': virtualKey = 0xDE; shift = true; return true;
            case ',': virtualKey = 0xBC; return true;
            case '<': virtualKey = 0xBC; shift = true; return true;
            case '.': virtualKey = 0xBE; return true;
            case '>': virtualKey = 0xBE; shift = true; return true;
            case '/': virtualKey = 0xBF; return true;
            case '?': virtualKey = 0xBF; shift = true; return true;
            case '`': virtualKey = 0xC0; return true;
            case '~': virtualKey = 0xC0; shift = true; return true;
            case '№': virtualKey = 0x33; shift = true; return true;
        }

        var lower = character;
        if (character is >= 'А' and <= 'Я' or 'Ё')
        {
            lower = char.ToLowerInvariant(character);
            shift = true;
        }

        // Russian letter positions on the ЙЦУКЕН layout, sent as physical US keys.
        switch (lower)
        {
            case 'й': virtualKey = 0x51; return true;
            case 'ц': virtualKey = 0x57; return true;
            case 'у': virtualKey = 0x45; return true;
            case 'к': virtualKey = 0x52; return true;
            case 'е': virtualKey = 0x54; return true;
            case 'н': virtualKey = 0x59; return true;
            case 'г': virtualKey = 0x55; return true;
            case 'ш': virtualKey = 0x49; return true;
            case 'щ': virtualKey = 0x4F; return true;
            case 'з': virtualKey = 0x50; return true;
            case 'х': virtualKey = 0xDB; return true;
            case 'ъ': virtualKey = 0xDD; return true;
            case 'ф': virtualKey = 0x41; return true;
            case 'ы': virtualKey = 0x53; return true;
            case 'в': virtualKey = 0x44; return true;
            case 'а': virtualKey = 0x46; return true;
            case 'п': virtualKey = 0x47; return true;
            case 'р': virtualKey = 0x48; return true;
            case 'о': virtualKey = 0x4A; return true;
            case 'л': virtualKey = 0x4B; return true;
            case 'д': virtualKey = 0x4C; return true;
            case 'ж': virtualKey = 0xBA; return true;
            case 'э': virtualKey = 0xDE; return true;
            case 'я': virtualKey = 0x5A; return true;
            case 'ч': virtualKey = 0x58; return true;
            case 'с': virtualKey = 0x43; return true;
            case 'м': virtualKey = 0x56; return true;
            case 'и': virtualKey = 0x42; return true;
            case 'т': virtualKey = 0x4E; return true;
            case 'ь': virtualKey = 0x4D; return true;
            case 'б': virtualKey = 0xBC; return true;
            case 'ю': virtualKey = 0xBE; return true;
            case 'ё': virtualKey = 0xC0; return true;
            default: return false;
        }
    }

    public bool HandleScreen(string json)
    {
        using var document = Parse(json);
        if (document is null)
        {
            return false;
        }

        var root = document.RootElement;
        var action = StringOf(root, "action");
        var device = DeviceOf(root);
        if (device is null)
        {
            if (action == "stop")
            {
                StopAllScreens();
            }

            return false;
        }

        if (device == model.LocalId)
        {
            return false;
        }

        switch (action)
        {
            case "start":
                StartScreen(device.Value, root);
                break;
            case "stop":
                StopScreen(device.Value);
                break;
            case "keyframe":
            case "refresh":
                lock (gate)
                {
                    if (sessions.TryGetValue(device.Value, out var current))
                    {
                        current.KeyframeWanted = true;
                    }
                }

                break;
            case "quality":
                UpdateQuality(device.Value, root);
                break;
        }

        return true;
    }

    void StartScreen(Guid device, JsonElement root)
    {
        var virtualDisplay = BoolOf(root, "virtual");
        var width = NormalizeWidth(IntOf(root, "width", 1920));
        var height = NormalizeHeight(IntOf(root, "height", 1080));
        var fps = Math.Clamp(IntOf(root, "fps", 60), 1, 120);
        var session = EnsureSession(device, virtualDisplay ? ((int Width, int Height)?)(width, height) : null);
        if (session is null)
        {
            return;
        }

        lock (session.Sync)
        {
            session.Screen = true;
            session.Width = width;
            session.Height = height;
            session.Fps = fps;
            ReplaceEncoder(session, width, height, fps);
        }

        session.KeyframeWanted = true;
    }

    void UpdateQuality(Guid device, JsonElement root)
    {
        Session? session;
        lock (gate)
        {
            sessions.TryGetValue(device, out session);
        }

        if (session is null || !session.Screen)
        {
            return;
        }

        var width = NormalizeWidth(IntOf(root, "width", session.Width));
        var height = NormalizeHeight(IntOf(root, "height", session.Height));
        var fps = Math.Clamp(IntOf(root, "fps", session.Fps), 1, 120);
        lock (session.Sync)
        {
            session.Width = width;
            session.Height = height;
            session.Fps = fps;
            ReplaceEncoder(session, width, height, fps);
        }

        session.KeyframeWanted = true;
    }

    static int NormalizeWidth(int width) => Math.Max(640, Math.Min(3840, width)) & ~1;

    static int NormalizeHeight(int height) => Math.Max(360, Math.Min(2160, height)) & ~1;

    void ReplaceEncoder(Session session, int width, int height, int fps)
    {
        var previous = session.Encoder;
        session.Encoder = null;
        previous?.Dispose();
        var encoder = new Nv12H264Encoder(
            width,
            height,
            fps,
            (bytes, keyframe, timestampUs) =>
            {
                if (!disposed && session.Running)
                {
                    model.WebScreenFrame(bytes, timestampUs, keyframe, (ushort)width, (ushort)height, (ushort)fps);
                }
            },
            message =>
            {
                if (!disposed && session.Running)
                {
                    model.WebReportError("no_encoder", message);
                }
            }
        );
        session.Encoder = encoder;
        encoder.Start();
    }

    void OnDecoded(Session session, byte[] nv12, int width, int height)
    {
        Nv12H264Encoder? encoder;
        int targetWidth;
        int targetHeight;
        lock (session.Sync)
        {
            encoder = session.Encoder;
            targetWidth = session.Width;
            targetHeight = session.Height;
        }

        if (encoder is null || width <= 0 || height <= 0)
        {
            return;
        }

        var frame = width == targetWidth && height == targetHeight
            ? nv12
            : ScaleNv12(nv12, width, height, targetWidth, targetHeight);
        var timestampUs = (ulong)DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000;
        encoder.Enqueue(frame, timestampUs);
    }

    static byte[] ScaleNv12(byte[] source, int sourceWidth, int sourceHeight, int width, int height)
    {
        sourceWidth &= ~1;
        sourceHeight &= ~1;
        width &= ~1;
        height &= ~1;
        if (sourceWidth == width && sourceHeight == height)
        {
            return source;
        }

        if (sourceWidth < 2 || sourceHeight < 2)
        {
            return source;
        }

        var output = new byte[width * height * 3 / 2];
        var xMap = new int[width];
        for (var x = 0; x < width; x++)
        {
            xMap[x] = (int)((long)x * sourceWidth / width);
        }

        for (var y = 0; y < height; y++)
        {
            var sourceRow = (int)((long)y * sourceHeight / height) * sourceWidth;
            var targetRow = y * width;
            for (var x = 0; x < width; x++)
            {
                output[targetRow + x] = source[sourceRow + xMap[x]];
            }
        }

        var ySize = width * height;
        var sourceChromaHeight = Math.Max(1, sourceHeight / 2);
        var targetChromaHeight = Math.Max(1, height / 2);
        var sourceChromaBase = sourceWidth * sourceHeight;
        var pairs = width / 2;
        for (var y = 0; y < targetChromaHeight; y++)
        {
            var sourceRow = sourceChromaBase + (int)((long)y * sourceChromaHeight / targetChromaHeight) * sourceWidth;
            var targetRow = ySize + y * width;
            for (var pair = 0; pair < pairs; pair++)
            {
                var sourcePair = sourceWidth / 2 == 0 ? 0 : (int)((long)pair * (sourceWidth / 2) / pairs);
                output[targetRow + pair * 2] = source[sourceRow + sourcePair * 2];
                output[targetRow + pair * 2 + 1] = source[sourceRow + sourcePair * 2 + 1];
            }
        }

        return output;
    }

    void StopScreen(Guid device)
    {
        Session? session;
        lock (gate)
        {
            sessions.TryGetValue(device, out session);
        }

        if (session is null)
        {
            return;
        }

        lock (session.Sync)
        {
            session.Screen = false;
            var encoder = session.Encoder;
            session.Encoder = null;
            encoder?.Dispose();
        }

        if (!session.InputActive)
        {
            StopSession(session);
        }
    }

    void StopAllScreens()
    {
        List<Session> current;
        lock (gate)
        {
            current = sessions.Values.ToList();
        }

        foreach (var session in current)
        {
            lock (session.Sync)
            {
                session.Screen = false;
                var encoder = session.Encoder;
                session.Encoder = null;
                encoder?.Dispose();
            }

            if (!session.InputActive)
            {
                StopSession(session);
            }
        }
    }

    public bool HandleInput(string json)
    {
        using var document = Parse(json);
        if (document is null)
        {
            return false;
        }

        var root = document.RootElement;
        var kind = StringOf(root, "kind");
        var device = DeviceOf(root);
        if (device is not null)
        {
            if (device == model.LocalId)
            {
                return false;
            }

            if (kind == "control" && StringOf(root, "action") is "release" or "stop")
            {
                List<Session> all;
                lock (gate)
                {
                    all = sessions.Values.ToList();
                }

                foreach (var item in all)
                {
                    item.Inputs.Enqueue(json);
                }

                return false;
            }

            Session? session;
            if (kind == "control" && StringOf(root, "action") == "start")
            {
                session = EnsureSession(device.Value, null);
                if (session is null)
                {
                    return true;
                }
            }
            else
            {
                lock (gate)
                {
                    sessions.TryGetValue(device.Value, out session);
                }
            }

            if (session is not null)
            {
                session.Inputs.Enqueue(json);
            }

            return true;
        }

        if (kind == "control" && StringOf(root, "action") is "release" or "stop")
        {
            List<Session> all;
            lock (gate)
            {
                all = sessions.Values.ToList();
            }

            foreach (var item in all)
            {
                item.Inputs.Enqueue(json);
            }
        }

        return false;
    }

    void StopSession(Session session)
    {
        lock (gate)
        {
            if (sessions.TryGetValue(session.Device, out var current) && ReferenceEquals(current, session))
            {
                sessions.Remove(session.Device);
            }
        }

        session.Running = false;
        Nv12H264Encoder? encoder;
        lock (session.Sync)
        {
            encoder = session.Encoder;
            session.Encoder = null;
        }

        encoder?.Dispose();
    }

    public void Dispose()
    {
        List<Session> all;
        lock (gate)
        {
            if (disposed)
            {
                return;
            }

            disposed = true;
            all = sessions.Values.ToList();
            sessions.Clear();
        }

        foreach (var session in all)
        {
            session.Running = false;
            Nv12H264Encoder? encoder;
            lock (session.Sync)
            {
                encoder = session.Encoder;
                session.Encoder = null;
            }

            encoder?.Dispose();
        }
    }

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(IntPtr reserved, uint apartment);

    [DllImport("ole32.dll")]
    static extern void CoUninitialize();
}
