using Nexus.Protocol;
using Nexus.RemoteDesktop;

namespace Nexus.RemoteInput;

/// Converts validated feature messages to local input. All calls run on the same thread.
public sealed class PhoneTrackpad : IDisposable
{
    static readonly string[] Actions = ["move", "button", "click", "scroll", "text", "key"];
    static readonly TimeSpan IdleTimeout = TimeSpan.FromSeconds(2);

    // A wheel detent is 120 Windows units and scrolls three lines by default.
    // Map roughly 48 pixels of finger travel to one detent and send partial detents.
    const double WheelUnitsPerPixel = 120.0 / 48.0;

    readonly Action<int, int> move;
    readonly Func<byte, bool, bool> button;
    readonly Action<byte, int> click;
    readonly Action<int, int> wheel;
    readonly Action<ushort> key;
    readonly Action<string> text;
    readonly ITrackpadGestures gestures;
    readonly TimeProvider clock;
    readonly Dictionary<Guid, PeerInput> peers = new();
    readonly Dictionary<byte, Guid> held = new();
    readonly HashSet<byte> pendingReleases = new();
    Guid? pinchOwner;
    Guid? switchOwner;
    bool? switchEnding;

    public PhoneTrackpad() : this(DesktopInput.MoveRelative, DesktopInput.PointerButton, DesktopInput.Click,
        DesktopInput.Wheel, DesktopInput.TapKey, DesktopInput.TypeText,
        new WindowsGestures(), TimeProvider.System)
    {
    }

    internal PhoneTrackpad(Action<int, int> move, Func<byte, bool, bool> button, Action<byte, int> click,
        Action<int, int> wheel, Action<ushort> key, Action<string> text,
        ITrackpadGestures gestures, TimeProvider clock)
    {
        this.move = move;
        this.button = button;
        this.click = click;
        this.wheel = wheel;
        this.key = key;
        this.text = text;
        this.gestures = gestures;
        this.clock = clock;
    }

    public string State(bool enabled) => FeatureWire.Encode(new
    {
        Feature = FeatureName.RemoteInput,
        Kind = "state",
        Enabled = enabled,
        Actions = enabled ? Actions : [],
        Spaces = enabled,
        Magnify = enabled && gestures.PinchAvailable,
        WindowSwitcher = enabled,
    });

    public static bool TakesInput(string? kind) => kind is
        "move" or "button" or "click" or "scroll" or "text" or "key" or "space" or "magnify" or "magnify-end" or "window-switch";

    public void Receive(Guid peer, string json)
    {
        if (FeatureWire.Decode<InputMessage>(json) is not { } input)
        {
            return;
        }

        if (input.Kind == "release")
        {
            Release(peer);
            return;
        }

        if (!TakesInput(input.Kind))
        {
            return;
        }

        if (!peers.TryGetValue(peer, out var state))
        {
            state = new PeerInput();
            peers.Add(peer, state);
        }

        state.LastInput = clock.GetTimestamp();
        switch (input.Kind)
        {
            case "move":
                move(TakeWhole(ref state.X, input.Dx), TakeWhole(ref state.Y, input.Dy));
                break;
            case "scroll":
                wheel(TakeWhole(ref state.ScrollX, input.Dx * WheelUnitsPerPixel),
                    TakeWhole(ref state.ScrollY, -input.Dy * WheelUnitsPerPixel));
                break;
            case "magnify":
                if (switchOwner is null && (pinchOwner is null || pinchOwner == peer) && input.Scale is >= 0.5 and <= 2.0)
                {
                    pinchOwner = gestures.Pinch(input.Scale) ? peer : null;
                }
                break;
            case "magnify-end":
                EndPinch(peer);
                break;
            case "space":
                if (input.Direction is "next" or "previous" && switchOwner is null)
                {
                    SelectWindow(peer, input.Direction == "previous");
                    EndWindowSwitch(peer, cancel: false);
                }
                break;
            case "window-switch":
                switch (input.Action)
                {
                    case "next":
                    case "previous":
                        SelectWindow(peer, input.Action == "previous");
                        break;
                    case "commit":
                    case "cancel":
                        EndWindowSwitch(peer, input.Action == "cancel");
                        break;
                    // "hold" refreshes LastInput without changing the selection.
                }
                break;
            case "button":
            case "click":
                if (input.Button is "left" or "right" or "middle")
                {
                    HandleButton(peer, input);
                }
                break;
            case "key":
                if (input.Key is "enter" or "backspace")
                {
                    key(input.Key == "enter" ? (ushort)0x0D : (ushort)0x08);
                }
                break;
            case "text":
                if (!string.IsNullOrEmpty(input.Text))
                {
                    text(input.Text);
                }
                break;
        }
    }

    void HandleButton(Guid peer, InputMessage input)
    {
        byte index = input.Button switch { "right" => 1, "middle" => 2, _ => 0 };
        if (held.TryGetValue(index, out var owner))
        {
            if (owner == peer && input.Kind == "button" && !input.Down)
            {
                ReleaseButton(index);
            }
            return;
        }

        if (pendingReleases.Contains(index))
        {
            return;
        }

        if (input.Kind == "click")
        {
            click(index, Math.Clamp(input.Count, 1, 2));
        }
        else if (input.Down && button(index, true))
        {
            held.Add(index, peer);
        }
    }

    void SelectWindow(Guid peer, bool previous)
    {
        if (switchEnding.HasValue || (switchOwner.HasValue && switchOwner != peer))
        {
            return;
        }

        if (pinchOwner is Guid owner)
        {
            EndPinch(owner);
        }

        if (gestures.SelectWindow(previous, begin: switchOwner is null))
        {
            switchOwner = peer;
        }
    }

    void EndPinch(Guid peer)
    {
        if (pinchOwner == peer)
        {
            gestures.EndPinch();
            pinchOwner = null;
        }
    }

    void EndWindowSwitch(Guid peer, bool cancel)
    {
        if (switchOwner == peer)
        {
            switchEnding ??= cancel;
            FinishWindowSwitch();
        }
    }

    void FinishWindowSwitch()
    {
        if (switchEnding is bool cancel && gestures.FinishWindowSwitch(cancel))
        {
            switchOwner = null;
            switchEnding = null;
        }
    }

    public void Dispose()
    {
        ReleaseWhere(_ => true);
        FinishWindowSwitch();
        gestures.Dispose();
    }

    public void Release(Guid peer)
    {
        peers.Remove(peer);
        EndPinch(peer);
        EndWindowSwitch(peer, cancel: true);
        foreach (var entry in held.Where(entry => entry.Value == peer).ToArray())
        {
            ReleaseButton(entry.Key);
        }
    }

    public void ReleaseWhere(Func<Guid, bool> matches)
    {
        foreach (var peer in peers.Keys.Where(matches).ToArray())
        {
            Release(peer);
        }
    }

    public void Tick()
    {
        FinishWindowSwitch();
        foreach (var index in pendingReleases.ToArray())
        {
            if (button(index, false))
            {
                pendingReleases.Remove(index);
            }
        }

        var now = clock.GetTimestamp();
        ReleaseWhere(peer => clock.GetElapsedTime(peers[peer].LastInput, now) >= IdleTimeout);
    }

    void ReleaseButton(byte index)
    {
        held.Remove(index);
        if (!button(index, false))
        {
            pendingReleases.Add(index);
        }
    }

    static int TakeWhole(ref double remainder, double delta)
    {
        remainder += delta;
        var whole = (int)remainder;
        remainder -= whole;
        return whole;
    }

    sealed class PeerInput
    {
        public long LastInput;
        public double X, Y, ScrollX, ScrollY;
    }

    sealed class InputMessage
    {
        public string Kind { get; set; } = "";
        public string? Button { get; set; }
        public bool Down { get; set; }
        public int Count { get; set; }
        public double Dx { get; set; }
        public double Dy { get; set; }
        public string? Key { get; set; }
        public string? Text { get; set; }
        public string? Direction { get; set; }
        public double Scale { get; set; }
        public string? Action { get; set; }
    }

    sealed class WindowsGestures : ITrackpadGestures
    {
        readonly SyntheticTouchpad touchpad = new();

        public bool PinchAvailable => touchpad.Available;
        public bool Pinch(double scale) => touchpad.Pinch(scale);
        public void EndPinch() => touchpad.EndPinch();
        public bool SelectWindow(bool previous, bool begin) => DesktopInput.SelectWindow(previous, begin);
        public bool FinishWindowSwitch(bool cancel) => DesktopInput.FinishWindowSwitch(cancel);
        public void Dispose() => touchpad.Dispose();
    }
}


internal interface ITrackpadGestures : IDisposable
{
    bool PinchAvailable { get; }
    bool Pinch(double scale);
    void EndPinch();
    bool SelectWindow(bool previous, bool begin);
    bool FinishWindowSwitch(bool cancel);
}
