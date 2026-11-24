using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Nexus.RemoteDesktop;

namespace Nexus.SharedPointer;

public sealed record PointerNeighbor(Guid Id, int Width, int Height, string Host);

public sealed class PointerEngine : IDisposable
{
    readonly object gate = new();
    readonly object inputGate = new();
    readonly Dictionary<Guid, PointerNeighbor> neighbors = new();
    readonly Dictionary<Guid, long> heard = new();
    readonly Dictionary<Guid, string> hosts = new();
    readonly HashSet<Guid> trusted = new();
    readonly HashSet<Guid> naturalScroll = new();
    readonly object cipherGate = new();
    /// Keys for packets to each peer (from its nonce) and from each peer (from this run's nonce).
    readonly Dictionary<Guid, byte[]> sendKeys = new();
    readonly Dictionary<Guid, byte[]> openKeys = new();
    readonly Dictionary<Guid, byte[]> peerNonces = new();
    /// This run's nonce, in every announcement. Peers seal what they send here with the key for it.
    readonly byte[] ownNonce = PointerSeal.Nonce();
    readonly PointerCounter counter = new();
    readonly PointerReplay replay = new();
    byte[]? localPublic;
    /// The core's key for a trusted device and a context, or null when it is not trusted.
    Func<Guid, byte[], byte[]?>? agree;
    readonly HashSet<byte> buttons = new();
    readonly HashSet<byte> pressed = new();
    readonly PointerAdvertiser advertiser = new();
    readonly PointerBrowser browser = new();
    readonly Dictionary<Guid, string> discovered = new();
    Guid identity;
    /// The id in the current announcement and service record. Never the device id.
    Guid announcedId = Guid.NewGuid();
    string announcedLabel = "Windows";

    /// The rotating id from the core, announced instead of the device id.
    public Func<Guid?>? Presence { get; set; }

    /// Turns a heard id into the trusted computer that sent it.
    public Func<Guid, Guid>? Resolve
    {
        get => browser.ResolvePresence;
        set => browser.ResolvePresence = value;
    }
    Guid? target;
    bool enabled;
    bool keyboard;
    bool dragging;
    bool dragSent;
    // The left button was already held when the pointer left this screen, so a local drag waits on it.
    bool dragAtEntry;
    PointerDrops? drops;
    readonly PointerDropPlan dropPlan = new();
    Guid? dropPeer;
    string[] dropPaths = Array.Empty<string>();
    // Files are being carried home from the other computer: the button is held here, not there.
    bool pulling;
    bool languageArmed;
    byte heldModifiers;
    readonly HashSet<ushort> swallowUp = new();
    volatile bool away;
    bool exitedLeft;
    PointerSide side;
    volatile bool receiving;
    int generation;
    bool cursorHidden;
    bool running;
    PointerSpot spot;
    long lastHeard;
    long lastRemote;
    int applying;
    int rawDepth;
    UdpClient? socket;
    CancellationTokenSource? receiveCancel;
    Thread? inputThread;
    uint inputThreadId;
    IntPtr window;
    IntPtr hook;
    IntPtr keyHook;
    GCHandle self;
    static PointerEngine? activeEngine;
    static readonly WndProc ClassProc = DispatchWindow;
    static readonly HookProc ClassHook = DispatchHook;
    static readonly HookProc ClassKeyHook = DispatchKeyHook;

    public event Action<IReadOnlyList<PointerNeighbor>>? NeighborsChanged;
    public event Action<IReadOnlyList<Guid>>? AnnouncedChanged;
    public event Action<bool>? AwayChanged;
    public Action<Guid, string[]>? SendFiles { get; set; }

    /// Dragged files arrived after the button came up on this PC. The app keeps them in its save folder.
    public Action<string[]>? SaveDropped { get; set; }

    public PointerEngine()
    {
        browser.Found += NoteDiscovered;
    }

    public void SetEnabled(bool on, Guid id, string name)
    {
        var label = string.IsNullOrWhiteSpace(name) ? "Windows" : name;
        lock (gate)
        {
            identity = id;
            if (on == enabled)
            {
                return;
            }

            enabled = on;
            if (on)
            {
                drops ??= new PointerDrops();
                OpenSocket();
            }
            else
            {
                ComeHome();
                generation++;
            }
        }

        if (on)
        {
            announcedLabel = label;
            announcedId = Presence?.Invoke() ?? announcedId;
            advertiser.Publish(label, announcedId, PointerPacket.Port);
            browser.SelfId = id;
            browser.Start();
            lock (inputGate)
            {
                StartInput();
            }

            var mine = 0;
            lock (gate)
            {
                if (!enabled)
                {
                    mine = -1;
                }
                else
                {
                    mine = ++generation;
                }
            }

            if (mine < 0)
            {
                browser.Stop();
                return;
            }

            _ = Task.Run(() => TickLoop(mine));
            return;
        }

        SetKeyboard(false);
        advertiser.Stop();
        browser.Stop();
        lock (inputGate)
        {
            StopInput();
        }
        lock (gate)
        {
            CloseSocket();
            neighbors.Clear();
            heard.Clear();
            Publish();
        }
    }

    /// Which edge of this screen leads to the other computer. A pointer already there stays until it comes back.
    public void SetSide(PointerSide value)
    {
        lock (gate)
        {
            side = value;
        }
    }

    public void SetKeyboard(bool on)
    {
        lock (gate)
        {
            keyboard = on && enabled;
        }
    }

    public void SetHosts(IEnumerable<(Guid Id, string Host)> found)
    {
        lock (gate)
        {
            hosts.Clear();
            foreach (var (id, host) in found)
            {
                if (!string.IsNullOrWhiteSpace(host))
                {
                    hosts[id] = host;
                }
            }
        }
    }

    public void SetCipher(byte[]? publicKey, Func<Guid, byte[], byte[]?>? agreeWith)
    {
        lock (cipherGate)
        {
            localPublic = publicKey is { Length: 65 } ? publicKey : null;
            agree = agreeWith;
        }
    }

    public void SetTrusted(IEnumerable<Guid> ids)
    {
        Guid[] announced;
        lock (gate)
        {
            trusted.Clear();
            foreach (var id in ids)
            {
                trusted.Add(id);
            }

            if (target is Guid chosen && !trusted.Contains(chosen))
            {
                ComeHome();
                target = null;
            }

            // A removed or blocked computer keeps no pointer key here: its sealed packets no longer open.
            lock (cipherGate)
            {
                foreach (var id in sendKeys.Keys.Concat(openKeys.Keys).Where(item => !trusted.Contains(item)).Distinct().ToArray())
                {
                    DropKeys(id);
                }
            }

            var dropped = neighbors.Keys.Where(item => !trusted.Contains(item)).ToArray();
            foreach (var id in dropped)
            {
                neighbors.Remove(id);
            }

            if (dropped.Length > 0)
            {
                Publish();
            }

            announced = AnnouncedIds();
        }

        AnnouncedChanged?.Invoke(announced);
    }

    public void SetNaturalScroll(IEnumerable<Guid> ids)
    {
        lock (gate)
        {
            naturalScroll.Clear();
            foreach (var id in ids)
            {
                naturalScroll.Add(id);
            }
        }
    }

    public void SetTarget(Guid? id)
    {
        lock (gate)
        {
            if (id == target)
            {
                return;
            }

            ComeHome();
            target = id;
        }
    }

    public void Dispose()
    {
        SetEnabled(false, identity, "");
        advertiser.Dispose();
        browser.Dispose();
    }

    void TickLoop(int mine)
    {
        while (true)
        {
            Thread.Sleep(400);
            lock (gate)
            {
                if (!enabled || generation != mine)
                {
                    return;
                }

                var screen = Screen();
                Send(new PointerPacket(PointerKind.Hello, identity, 0, 0, screen.Width, screen.Height, 0, false, 0), null);
                var now = PointerClock.Now();
                var stale = heard.Where(pair => now - pair.Value > 3000).Select(pair => pair.Key).ToArray();
                foreach (var id in stale)
                {
                    heard.Remove(id);
                    neighbors.Remove(id);
                }

                if (stale.Length > 0)
                {
                    Publish();
                }

                if (away && now - lastHeard > 1000)
                {
                    ReleaseButtons();
                    ComeHome();
                }

                if (receiving && now - lastRemote > 1000)
                {
                    RevealCursor();
                    receiving = false;
                    if (dropPeer is Guid peer)
                    {
                        dropPeer = null;
                        if (dropPlan.Left(peer) is { } action)
                        {
                            Act(action);
                            continue;
                        }
                    }

                    ReleaseLocalButtons();
                }
            }
        }
    }

    void Receive(PointerPacket packet, string host)
    {
        ushort? keyCode = null;
        var keyDown = false;
        byte keyModifiers = 0;
        lock (gate)
        {
            if (!enabled || packet.Id == identity || !trusted.Contains(packet.Id))
            {
                return;
            }

            var now = PointerClock.Now();
            heard[packet.Id] = now;
            if (packet.Kind == PointerKind.Hello && packet.Width > 0 && packet.Height > 0)
            {
                var neighbor = new PointerNeighbor(packet.Id, packet.Width, packet.Height, host);
                var changed = !neighbors.TryGetValue(packet.Id, out var previous) || previous != neighbor;
                neighbors[packet.Id] = neighbor;
                if (changed)
                {
                    Publish();
                }
            }

            if (packet.Id == target)
            {
                lastHeard = now;
            }

            if (packet.Kind == PointerKind.Hello && packet.Id == dropPeer)
            {
                // A drag held still over the target sends no moves. The peer is still there.
                lastRemote = now;
            }

            if (packet.Kind == PointerKind.Hello || away)
            {
                return;
            }

            lastRemote = now;
            receiving = packet.Kind != PointerKind.Leave;
            var screen = Screen();
            switch (packet.Kind)
            {
                case PointerKind.Enter:
                case PointerKind.Move:
                    receiving = true;
                    RevealCursor();
                    InjectMove(screen.X + packet.X, screen.Y + packet.Y);

                    if (packet.Kind == PointerKind.Enter && packet.Down && packet.Button == 0)
                    {
                        dropPeer = packet.Id;
                        Act(dropPlan.Held(packet.Id, now));
                    }

                    break;
                case PointerKind.Button:
                    receiving = true;
                    if (packet.Button == 0 && !packet.Down && packet.Id == dropPeer)
                    {
                        dropPeer = null;
                        if (dropPlan.Released(packet.Id) is { } released)
                        {
                            Act(released);
                            break;
                        }

                        if (!pressed.Contains(0))
                        {
                            break;
                        }
                    }

                    if (packet.Button == 0 && packet.Down && dropPeer is null && drops is not null)
                    {
                        // The other computer may drag a file from here and take it home.
                        drops.Catcher.Arm(screen.X, screen.Y, screen.Width, screen.Height);
                    }

                    InjectButton(screen.X + packet.X, screen.Y + packet.Y, packet.Button, packet.Down);
                    break;
                case PointerKind.Scroll:
                    receiving = true;
                    InjectScroll(packet.Scroll);
                    break;
                case PointerKind.Key:
                    receiving = true;
                    keyCode = (ushort)packet.X;
                    keyDown = packet.Down;
                    keyModifiers = packet.Button;
                    break;
                case PointerKind.Leave:
                    RevealCursor();
                    receiving = false;
                    if (dropPeer is null && pressed.Contains(0) && drops is not null)
                    {
                        SendHome(packet.Id);
                        break;
                    }

                    if (packet.Id == dropPeer)
                    {
                        dropPeer = null;
                        if (dropPlan.Left(packet.Id) is { } left)
                        {
                            Act(left);
                            break;
                        }
                    }

                    ReleaseLocalButtons();
                    break;
            }
        }

        if (keyCode is ushort code)
        {
            InjectKey(code, keyDown, keyModifiers);
        }
    }

    void OfferFiles(Guid neighbor)
    {
        if (!dragging || dragSent || SendFiles is null || drops is null)
        {
            return;
        }

        dragSent = true;
        var send = SendFiles;
        var catcher = drops.Catcher;
        _ = Task.Run(async () =>
        {
            // Explorer tells the edge window what it drags on the next mouse message over it.
            for (var attempt = 0; attempt < 10; attempt++)
            {
                var paths = catcher.Caught();
                if (PointerDrag.Offer(true, true, paths, neighbor, out var id))
                {
                    send(id, paths);
                    return;
                }

                await Task.Delay(50);
                lock (gate)
                {
                    if (!away || !dragging)
                    {
                        return;
                    }

                    Nudge(attempt);
                }
            }
        });
    }

    /// Moves the parked cursor one pixel along the edge, so the local drag loop looks at the window under it.
    void Nudge(int attempt)
    {
        if (!GetCursorPos(out var point))
        {
            return;
        }

        Interlocked.Increment(ref applying);
        try
        {
            SetCursorPos(point.X, point.Y + (attempt % 2 == 0 ? 1 : -1));
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    /// The other computer pressed the button here, dragged files, and took the pointer back.
    /// Send the files with it and end the drag here over a window that refuses the drop.
    void SendHome(Guid peer)
    {
        var catcher = drops!.Catcher;
        var send = SendFiles;
        var screen = Screen();
        _ = Task.Run(async () =>
        {
            var paths = catcher.Caught();
            for (var attempt = 0; paths.Length == 0 && attempt < 8; attempt++)
            {
                // A fast move can leave the screen without touching the edge window, so Explorer never
                // showed it the files. Put the cursor on the nearest edge and wiggle it there.
                lock (gate)
                {
                    if (GetCursorPos(out var at))
                    {
                        var leftEdge = at.X - screen.X < screen.X + screen.Width - at.X;
                        var edge = leftEdge ? screen.X : screen.X + Math.Max(screen.Width - 1, 0);
                        InjectMove(edge, at.Y + (attempt % 2 == 0 ? 1 : -1));
                    }
                }

                await Task.Delay(40);
                paths = catcher.Caught();
            }

            if (paths.Length > 0 && GetCursorPos(out var point))
            {
                send?.Invoke(peer, paths);
                catcher.ShieldAt(point.X, point.Y);
                await Task.Delay(80);
            }

            lock (gate)
            {
                ReleaseLocalButtons();
            }

            catcher.Disarm(400);
        });
    }

    /// Files dragged in by peer are stored and can be dropped.
    public void FilesReady(Guid peer, string[] paths)
    {
        lock (gate)
        {
            Act(dropPlan.Ready(peer, paths, PointerClock.Now()));
        }
    }

    void Act(PointerDropPlan.Action? action)
    {
        switch (action)
        {
            case PointerDropPlan.Action.Start start when drops is not null:
                dropPaths = start.Paths;
                if (!GetCursorPos(out var point))
                {
                    point = default;
                }

                drops.Source.Start(start.Paths, point.X, point.Y, PressForDrop, _ => { });
                break;
            case PointerDropPlan.Action.Drop:
                dropPaths = Array.Empty<string>();
                if (pressed.Contains(0) && GetCursorPos(out var at))
                {
                    InjectButton(at.X, at.Y, 0, false);
                }

                break;
            case PointerDropPlan.Action.Cancel when drops is not null:
                dropPaths = Array.Empty<string>();
                drops.Source.Cancel();
                Nudge(0);
                _ = Task.Delay(100).ContinueWith(_ =>
                {
                    lock (gate)
                    {
                        ReleaseLocalButtons();
                    }
                }, TaskScheduler.Default);
                break;
            case PointerDropPlan.Action.Save save:
                var keep = SaveDropped;
                _ = Task.Run(() => keep?.Invoke(save.Paths));
                break;
        }
    }

    /// Presses the button inside the drop source window. It starts the drag with the stored files.
    void PressForDrop()
    {
        lock (gate)
        {
            if (!dropPlan.Dragging)
            {
                // The button came up while the window was being shown. Keep the files instead.
                var paths = dropPaths;
                dropPaths = Array.Empty<string>();
                drops?.Source.Cancel();
                var keep = SaveDropped;
                if (paths.Length > 0)
                {
                    _ = Task.Run(() => keep?.Invoke(paths));
                }

                return;
            }

            if (GetCursorPos(out var point))
            {
                InjectButton(point.X, point.Y, 0, true);
            }
        }
    }

    void InjectKey(ushort mac, bool down, byte modifiers)
    {
        if (mac == MacKeys.Language)
        {
            if (down)
            {
                DesktopInput.NextLanguage();
            }

            return;
        }

        var swapped = MacKeys.SwapCommandAndControl((int)mac);
        if (!MacKeys.TryMacToVirtualKey(swapped, out var virtualKey))
        {
            return;
        }

        DesktopInput.Key(virtualKey, down, MacKeys.SwapCommandAndControl(modifiers));
    }

    void OnRaw(int dx, int dy, ushort buttonFlags, short wheel)
    {
        lock (gate)
        {
            if (!enabled || receiving || applying > 0)
            {
                return;
            }

            var screen = Screen();
            if (buttonFlags != 0)
            {
                NoteRawButton(buttonFlags);
            }

            if (wheel != 0 && away)
            {
                var delta = target is Guid id && naturalScroll.Contains(id) ? PointerWheel.ForMac(wheel) : wheel;
                Send(new PointerPacket(PointerKind.Scroll, identity, spot.X, spot.Y, 0, 0, 0, false, delta), target);
            }

            if (dx == 0 && dy == 0)
            {
                return;
            }

            if (away)
            {
                Drive(dx, dy, screen);
                return;
            }

            if (!GetCursorPos(out var point))
            {
                return;
            }

            var localX = point.X - screen.X;
            var localY = point.Y - screen.Y;
            var onScreen = localY >= 0 && localY < screen.Height;
            var leavingLeft = onScreen && localX <= 1 && dx < 0 && side.Allows(true);
            var leavingRight = onScreen && localX >= screen.Width - 1 && dx > 0 && side.Allows(false);
            if (leavingLeft || leavingRight)
            {
                spot = new PointerSpot(false, leavingLeft ? 0 : Math.Max(screen.Width - 1, 0), Clamp(localY, 0, screen.Height - 1));
                Drive(leavingLeft ? -1 : 1, 0, screen);
            }
            else
            {
                spot = new PointerSpot(false, Clamp(localX, 0, Math.Max(screen.Width - 1, 0)), Clamp(localY, 0, Math.Max(screen.Height - 1, 0)));
            }
        }
    }

    void NoteRawButton(ushort flags)
    {
        if ((flags & 0x0001) != 0)
        {
            NoteButton(0, true);
        }

        if ((flags & 0x0002) != 0)
        {
            NoteButton(0, false);
        }

        if ((flags & 0x0004) != 0)
        {
            NoteButton(1, true);
        }

        if ((flags & 0x0008) != 0)
        {
            NoteButton(1, false);
        }
    }

    void Drive(int dx, int dy, DesktopScreen screen)
    {
        if (target is not Guid chosen || !neighbors.TryGetValue(chosen, out var neighbor) || !trusted.Contains(chosen))
        {
            return;
        }

        var cross = PointerEdge.Step(spot, dx, dy, screen.Width, screen.Height, neighbor.Width, neighbor.Height, exitedLeft);
        switch (cross)
        {
            case PointerCross.Local local:
                spot = local.Spot;
                break;
            case PointerCross.Entered entered:
                string[] carried = Array.Empty<string>();
                if (pulling && dropPeer is Guid back)
                {
                    // Back over the other computer before the drop: end the drag here and take its files along.
                    carried = dropPaths;
                    pulling = false;
                    dropPeer = null;
                    Act(dropPlan.Left(back));
                }

                spot = entered.Spot;
                exitedLeft = dx < 0;
                away = true;
                AwayChanged?.Invoke(true);
                // Down tells the other computer the button is held, so it can start a drag once the files are there.
                dragAtEntry = dragging;
                if (dragging)
                {
                    buttons.Add(0);
                }

                Send(new PointerPacket(PointerKind.Enter, identity, entered.Spot.X, entered.Spot.Y, 0, 0, 0, dragging, 0), chosen);
                if (dragging && carried.Length > 0 && SendFiles is { } carry)
                {
                    dragSent = true;
                    _ = Task.Run(() => carry(chosen, carried));
                }

                OfferFiles(chosen);
                Park(screen);
                break;
            case PointerCross.Remote remote:
                spot = remote.Spot;
                Send(new PointerPacket(PointerKind.Move, identity, remote.Spot.X, remote.Spot.Y, 0, 0, 0, false, 0), chosen);
                break;
            case PointerCross.Returned returned:
                dragSent = false;
                var carrying = buttons.Contains(0) && !dragAtEntry;
                if (dragAtEntry)
                {
                    // The button is still held: the local drag goes on here.
                    dragAtEntry = false;
                    buttons.Remove(0);
                }

                if (carrying)
                {
                    // The button went down over the other computer and is still held: whatever it dragged
                    // there comes home and is dropped here when the button comes up.
                    buttons.Remove(0);
                    pulling = true;
                    dropPeer = chosen;
                    Act(dropPlan.Held(chosen, PointerClock.Now()));
                }

                spot = returned.Spot;
                Send(new PointerPacket(PointerKind.Leave, identity, 0, 0, 0, 0, 0, false, 0), chosen);
                away = false;
                AwayChanged?.Invoke(false);
                ReleaseClip();
                Place(returned.Spot, screen);
                break;
        }
    }

    void NoteButton(byte button, bool down)
    {
        if (button == 0)
        {
            dragging = down;
            if (!down)
            {
                dragSent = false;
            }

            if (!down && !away && pulling && dropPeer is Guid home)
            {
                // The drag carried home ends with this button up, under the real mouse.
                pulling = false;
                dropPeer = null;
                pressed.Remove(0);
                dropPlan.Released(home);
            }

            if (!away && drops is not null)
            {
                if (down)
                {
                    var screen = Screen();
                    drops.Catcher.Arm(screen.X, screen.Y, screen.Width, screen.Height);
                }
                else
                {
                    drops.Catcher.Disarm();
                }
            }
        }

        if (!away)
        {
            return;
        }

        if (down)
        {
            buttons.Add(button);
        }
        else
        {
            buttons.Remove(button);
        }

        var packet = new PointerPacket(PointerKind.Button, identity, spot.X, spot.Y, 0, 0, button, down, 0);
        Send(packet, target);
        if (!down)
        {
            Send(packet, target);
        }
    }

    void ReleaseButtons()
    {
        var held = buttons.ToArray();
        buttons.Clear();
        foreach (var button in held)
        {
            var packet = new PointerPacket(PointerKind.Button, identity, spot.X, spot.Y, 0, 0, button, false, 0);
            Send(packet, target);
            Send(packet, target);
        }
    }

    void ComeHome()
    {
        dragAtEntry = false;
        if (away)
        {
            ReleaseButtons();
            Send(new PointerPacket(PointerKind.Leave, identity, 0, 0, 0, 0, 0, false, 0), target);
            away = false;
            spot = spot with { Remote = false };
            AwayChanged?.Invoke(false);
        }

        RevealCursor();
        receiving = false;
        ReleaseClip();
    }

    void ReleaseLocalButtons()
    {
        var held = pressed.ToArray();
        pressed.Clear();
        if (!GetCursorPos(out var point))
        {
            point = default;
        }

        foreach (var button in held)
        {
            InjectButton(point.X, point.Y, button, false);
        }
    }

    void InjectMove(int x, int y)
    {
        Interlocked.Increment(ref applying);
        try
        {
            SetCursorPos(x, y);
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    void InjectButton(int x, int y, byte button, bool down)
    {
        Interlocked.Increment(ref applying);
        try
        {
            SetCursorPos(x, y);
            var flags = button == 1
                ? (down ? MouseRightDown : MouseRightUp)
                : (down ? MouseLeftDown : MouseLeftUp);
            var input = new Input { Type = Mouse, Mouse = new MouseInput { Flags = flags } };
            SendInput(1, new[] { input }, Marshal.SizeOf<Input>());
            if (down)
            {
                pressed.Add(button);
            }
            else
            {
                pressed.Remove(button);
            }
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    void InjectScroll(int delta)
    {
        if (delta == 0)
        {
            return;
        }

        Interlocked.Increment(ref applying);
        try
        {
            var input = new Input { Type = Mouse, Mouse = new MouseInput { Flags = MouseWheel, Data = unchecked((uint)(short)delta) } };
            SendInput(1, new[] { input }, Marshal.SizeOf<Input>());
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    void Park(DesktopScreen screen)
    {
        var x = exitedLeft ? screen.X : screen.X + Math.Max(screen.Width - 1, 0);
        var y = screen.Y + Math.Max(screen.Height, 1) / 2;
        var rect = new Rect
        {
            Left = x,
            Top = screen.Y,
            Right = x + 1,
            Bottom = screen.Y + Math.Max(screen.Height, 1),
        };
        Interlocked.Increment(ref applying);
        try
        {
            ClipCursor(ref rect);
            SetCursorPos(x, y);
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    void Place(PointerSpot next, DesktopScreen screen)
    {
        Interlocked.Increment(ref applying);
        try
        {
            ReleaseClip();
            SetCursorPos(screen.X + next.X, screen.Y + next.Y);
        }
        finally
        {
            Interlocked.Decrement(ref applying);
        }
    }

    static void ReleaseClip() => ClipCursor(IntPtr.Zero);

    void RevealCursor()
    {
        if (!cursorHidden)
        {
            return;
        }

        for (var step = 0; step < 32 && ShowCursor(true) < 0; step++)
        {
        }

        cursorHidden = false;
    }

    void Publish()
    {
        var found = neighbors.Values.OrderBy(item => item.Host, StringComparer.Ordinal).ToArray();
        NeighborsChanged?.Invoke(found);
    }

    void OpenSocket()
    {
        if (socket is not null)
        {
            return;
        }

        UdpClient client;
        try
        {
            client = new UdpClient();
            client.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            client.Client.Bind(new IPEndPoint(IPAddress.Any, PointerPacket.Port));
            client.EnableBroadcast = true;
        }
        catch (Exception)
        {
            return;
        }

        socket = client;
        receiveCancel = new CancellationTokenSource();
        var token = receiveCancel.Token;
        _ = Task.Run(() => ReceiveLoop(client, token), token);
    }

    void CloseSocket()
    {
        receiveCancel?.Cancel();
        receiveCancel = null;
        socket?.Close();
        socket = null;
    }

    void ReceiveLoop(UdpClient client, CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try
            {
                IPEndPoint remote = new(IPAddress.Any, 0);
                var data = client.Receive(ref remote);
                var host = remote.Address.ToString();
                if (PointerSeal.ReadAnnouncement(data, out var seen, out var width, out var height, out var nonce))
                {
                    var announced = Resolve?.Invoke(seen) ?? seen;
                    if (announced != identity && RememberKeys(announced, nonce) && width > 0 && height > 0)
                    {
                        Receive(new PointerPacket(PointerKind.Hello, announced, 0, 0, width, height, 0, false, 0), host);
                    }

                    continue;
                }

                if (!TryOpen(data, out var packet))
                {
                    continue;
                }

                Receive(packet, host);
            }
            catch (Exception)
            {
                if (token.IsCancellationRequested)
                {
                    return;
                }
            }
        }
    }

    void Announce(int width, int height)
    {
        byte[]? key;
        lock (cipherGate)
        {
            key = localPublic;
        }

        if (key is not { Length: 65 } || socket is null)
        {
            return;
        }

        // A rotating id and this run's nonce, no key: a trusted computer reads the id back through its core.
        if (Presence?.Invoke() is Guid next && next != announcedId)
        {
            announcedId = next;
            if (enabled)
            {
                advertiser.Publish(announcedLabel, announcedId, PointerPacket.Port);
            }
        }

        var bytes = PointerSeal.Announce(announcedId, width, height, ownNonce);
        var sent = new HashSet<string>(StringComparer.Ordinal);
        void Once(string host)
        {
            if (sent.Add(host))
            {
                Send(bytes, host);
            }
        }

        Once("255.255.255.255");
        foreach (var peer in neighbors.Values)
        {
            Once(peer.Host);
        }

        foreach (var host in hosts.Values)
        {
            Once(host);
        }

        foreach (var pair in discovered)
        {
            if (trusted.Contains(pair.Key))
            {
                Once(pair.Value);
            }
        }
    }

    /// Keys for a peer whose announcement carried `nonce`. The core gives them only for a trusted device; a peer that
    /// is not (any more) loses both.
    bool RememberKeys(Guid id, byte[] nonce)
    {
        Func<Guid, byte[], byte[]?>? current;
        lock (cipherGate)
        {
            if (peerNonces.TryGetValue(id, out var known) && known.AsSpan().SequenceEqual(nonce) && sendKeys.ContainsKey(id) && openKeys.ContainsKey(id))
            {
                return true;
            }

            current = agree;
        }

        var send = current?.Invoke(id, PointerSeal.Context(nonce));
        var open = current?.Invoke(id, PointerSeal.Context(ownNonce));
        lock (cipherGate)
        {
            if (send is not { Length: 32 } || open is not { Length: 32 })
            {
                DropKeys(id);
                return false;
            }

            sendKeys[id] = send;
            openKeys[id] = open;
            peerNonces[id] = nonce;
        }

        return true;
    }

    /// Call with cipherGate held.
    void DropKeys(Guid id)
    {
        sendKeys.Remove(id);
        openKeys.Remove(id);
        peerNonces.Remove(id);
    }

    bool TrySecret(Guid id, out byte[] key)
    {
        lock (cipherGate)
        {
            return sendKeys.TryGetValue(id, out key!);
        }
    }

    bool TryOpen(byte[] data, out PointerPacket packet)
    {
        KeyValuePair<Guid, byte[]>[] pairs;
        lock (cipherGate)
        {
            pairs = openKeys.ToArray();
        }

        return PointerSeal.TryOpen(pairs, data, replay, out packet);
    }

    void Send(PointerPacket packet, Guid? id)
    {
        if (socket is null)
        {
            return;
        }

        if (packet.Kind == PointerKind.Hello)
        {
            Announce(packet.Width, packet.Height);
            return;
        }

        if (id is not Guid chosen || !TrySecret(chosen, out var key))
        {
            return;
        }

        var bytes = PointerSeal.Seal(key, counter.Next(), packet.Encode());
        if (neighbors.TryGetValue(chosen, out var neighbor))
        {
            Send(bytes, neighbor.Host);
            return;
        }

        var sent = new HashSet<string>(StringComparer.Ordinal);
        void Once(string host)
        {
            if (sent.Add(host))
            {
                Send(bytes, host);
            }
        }

        Once("255.255.255.255");
        foreach (var peer in neighbors.Values)
        {
            Once(peer.Host);
        }

        foreach (var host in hosts.Values)
        {
            Once(host);
        }

        foreach (var pair in discovered)
        {
            if (trusted.Contains(pair.Key))
            {
                Once(pair.Value);
            }
        }
    }

    void NoteDiscovered(IReadOnlyList<PointerService> found)
    {
        Guid[] announced;
        lock (gate)
        {
            discovered.Clear();
            foreach (var service in found)
            {
                if (service.Id == Guid.Empty || service.Id == identity || string.IsNullOrWhiteSpace(service.Host))
                {
                    continue;
                }

                discovered[service.Id] = service.Host;
            }

            announced = AnnouncedIds();
        }

        AnnouncedChanged?.Invoke(announced);
    }

    Guid[] AnnouncedIds()
    {
        return discovered.Keys.Where(id => trusted.Contains(id) && id != identity).ToArray();
    }

    void Send(byte[] bytes, string host)
    {
        if (socket is null || !IPAddress.TryParse(host, out var address))
        {
            return;
        }

        try
        {
            socket.Send(bytes, bytes.Length, new IPEndPoint(address, PointerPacket.Port));
        }
        catch (Exception)
        {
        }
    }

    void StartInput()
    {
        if (inputThread is { IsAlive: true })
        {
            return;
        }

        inputThread = null;

        lock (gate)
        {
            if (!enabled || inputThread is { IsAlive: true })
            {
                return;
            }

            inputThread = null;
        }

        running = true;
        if (!self.IsAllocated)
        {
            self = GCHandle.Alloc(this);
        }

        var ready = new ManualResetEventSlim(false);
        inputThread = new Thread(() => InputLoop(ready)) { IsBackground = true, Name = "nexus.pointer" };
        inputThread.Start();
        ready.Wait(2000);
    }

    void StopInput()
    {
        running = false;
        var thread = inputThread;
        if (inputThreadId != 0)
        {
            PostThreadMessage(inputThreadId, 0x0012, IntPtr.Zero, IntPtr.Zero);
        }

        if (thread is not null && !thread.Join(2000))
        {
            return;
        }

        inputThread = null;
        inputThreadId = 0;
        if (self.IsAllocated)
        {
            self.Free();
        }
    }

    void InputLoop(ManualResetEventSlim ready)
    {
        var instance = GetModuleHandle(null);
        try
        {
            inputThreadId = GetCurrentThreadId();
            Volatile.Write(ref activeEngine, this);
            var cls = new WndClass
            {
                WindowProc = Marshal.GetFunctionPointerForDelegate(ClassProc),
                Instance = instance,
                ClassName = ClassName,
            };
            if (RegisterClass(ref cls) == 0 && Marshal.GetLastWin32Error() != 1410)
            {
                return;
            }

            window = CreateWindowEx(0, ClassName, "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, instance, IntPtr.Zero);
            if (window == IntPtr.Zero)
            {
                return;
            }

            var device = new RawInputDevice
            {
                UsagePage = 0x01,
                Usage = 0x02,
                Flags = 0x00000100,
                Target = window,
            };
            RegisterRawInputDevices(new[] { device }, 1, Marshal.SizeOf<RawInputDevice>());
            hook = SetWindowsHookEx(14, ClassHook, instance, 0);
            keyHook = SetWindowsHookEx(13, ClassKeyHook, instance, 0);
            ready.Set();
            while (GetMessage(out var message, IntPtr.Zero, 0, 0) > 0 && running)
            {
                TranslateMessage(ref message);
                DispatchMessage(ref message);
            }
        }
        catch (Exception)
        {
        }
        finally
        {
            if (hook != IntPtr.Zero)
            {
                UnhookWindowsHookEx(hook);
                hook = IntPtr.Zero;
            }

            if (keyHook != IntPtr.Zero)
            {
                UnhookWindowsHookEx(keyHook);
                keyHook = IntPtr.Zero;
            }

            if (window != IntPtr.Zero)
            {
                DestroyWindow(window);
                window = IntPtr.Zero;
            }

            UnregisterClass(ClassName, instance);
            ReleaseClip();
            if (ReferenceEquals(Volatile.Read(ref activeEngine), this))
            {
                Volatile.Write(ref activeEngine, null);
            }

            ready.Set();
        }
    }

    static IntPtr DispatchWindow(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        var engine = Volatile.Read(ref activeEngine);
        if (engine is null)
        {
            return DefWindowProc(hwnd, msg, wParam, lParam);
        }

        try
        {
            return engine.WindowProc(hwnd, msg, wParam, lParam);
        }
        catch (Exception)
        {
            return DefWindowProc(hwnd, msg, wParam, lParam);
        }
    }

    static IntPtr DispatchHook(int code, IntPtr wParam, IntPtr lParam)
    {
        var engine = Volatile.Read(ref activeEngine);
        if (engine is null)
        {
            return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        }

        try
        {
            return engine.LowLevelMouse(code, wParam, lParam);
        }
        catch (Exception)
        {
            return CallNextHookEx(engine.hook, code, wParam, lParam);
        }
    }

    IntPtr LowLevelMouse(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && away && applying == 0 && !receiving)
        {
            if (wParam.ToInt32() == 0x0202 && dragAtEntry)
            {
                // The drag that crossed the edge is still running here. Let its button up through over the
                // edge window, which refuses the drop, so the drag ends and nothing moves on this PC.
                dragAtEntry = false;
                drops?.Catcher.Disarm(300);
                return CallNextHookEx(hook, code, wParam, lParam);
            }

            return new IntPtr(1);
        }

        return CallNextHookEx(hook, code, wParam, lParam);
    }

    static IntPtr DispatchKeyHook(int code, IntPtr wParam, IntPtr lParam)
    {
        var engine = Volatile.Read(ref activeEngine);
        if (engine is null)
        {
            return CallNextHookEx(IntPtr.Zero, code, wParam, lParam);
        }

        try
        {
            return engine.LowLevelKey(code, wParam, lParam);
        }
        catch (Exception)
        {
            return CallNextHookEx(engine.keyHook, code, wParam, lParam);
        }
    }

    IntPtr LowLevelKey(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code < 0)
        {
            return CallNextHookEx(keyHook, code, wParam, lParam);
        }

        var message = wParam.ToInt32();
        var down = message is 0x0100 or 0x0104;
        var up = message is 0x0101 or 0x0105;
        if (!down && !up)
        {
            return CallNextHookEx(keyHook, code, wParam, lParam);
        }

        var info = Marshal.PtrToStructure<KeyHook>(lParam);
        if ((info.Flags & 0x10) != 0)
        {
            return CallNextHookEx(keyHook, code, wParam, lParam);
        }

        Guid? chosen;
        Guid mine;
        lock (gate)
        {
            if (!keyboard || !away || applying != 0 || receiving)
            {
                chosen = null;
                mine = Guid.Empty;
            }
            else
            {
                chosen = target;
                mine = identity;
            }
        }

        if (chosen is null && mine == Guid.Empty)
        {
            return CallNextHookEx(keyHook, code, wParam, lParam);
        }

        var virtualKey = (ushort)info.VirtualKey;
        if (down)
        {
            var modifiers = PointerModifiers.Apply(heldModifiers, virtualKey, true);
            if (MacKeys.IsLanguageSwitch(virtualKey, modifiers))
            {
                if (!languageArmed)
                {
                    languageArmed = true;
                    ReleaseChord(mine, chosen, modifiers);
                    heldModifiers = (byte)(heldModifiers & ~(modifiers & 0x0F));
                    RememberChord(modifiers, virtualKey);
                    Send(new PointerPacket(PointerKind.Key, mine, MacKeys.Language, 0, 0, 0, 0, true, 0), chosen);
                    Send(new PointerPacket(PointerKind.Key, mine, MacKeys.Language, 0, 0, 0, 0, false, 0), chosen);
                }

                return new IntPtr(1);
            }
        }
        else if (swallowUp.Remove(virtualKey))
        {
            heldModifiers = PointerModifiers.Apply(heldModifiers, virtualKey, false);
            languageArmed = false;
            return new IntPtr(1);
        }
        else
        {
            languageArmed = false;
        }

        heldModifiers = PointerModifiers.Apply(heldModifiers, virtualKey, down);
        if (!MacKeys.TryVirtualKeyToMac(virtualKey, out var mac))
        {
            return new IntPtr(1);
        }

        var wire = MacKeys.SwapCommandAndControl(mac);
        var wireModifiers = MacKeys.SwapCommandAndControl(heldModifiers);
        Send(new PointerPacket(PointerKind.Key, mine, wire, 0, 0, 0, wireModifiers, down, 0), chosen);
        return new IntPtr(1);
    }

    void ReleaseChord(Guid mine, Guid? chosen, byte modifiers)
    {
        if ((modifiers & MacKeys.Shift) != 0)
        {
            Send(new PointerPacket(PointerKind.Key, mine, 0x38, 0, 0, 0, 0, false, 0), chosen);
        }

        if ((modifiers & MacKeys.Option) != 0)
        {
            Send(new PointerPacket(PointerKind.Key, mine, 0x3A, 0, 0, 0, 0, false, 0), chosen);
        }

        if ((modifiers & MacKeys.Control) != 0)
        {
            Send(new PointerPacket(PointerKind.Key, mine, MacKeys.SwapCommandAndControl(0x3B), 0, 0, 0, 0, false, 0), chosen);
        }

        if ((modifiers & MacKeys.Command) != 0)
        {
            Send(new PointerPacket(PointerKind.Key, mine, MacKeys.SwapCommandAndControl(0x37), 0, 0, 0, 0, false, 0), chosen);
        }
    }

    void RememberChord(byte modifiers, ushort virtualKey)
    {
        swallowUp.Add(virtualKey);
        if ((modifiers & MacKeys.Shift) != 0)
        {
            swallowUp.Add(0x10);
            swallowUp.Add(0xA0);
            swallowUp.Add(0xA1);
        }

        if ((modifiers & MacKeys.Option) != 0)
        {
            swallowUp.Add(0x12);
            swallowUp.Add(0xA4);
            swallowUp.Add(0xA5);
        }

        if ((modifiers & MacKeys.Command) != 0)
        {
            swallowUp.Add(0x5B);
            swallowUp.Add(0x5C);
        }

        if ((modifiers & MacKeys.Control) != 0)
        {
            swallowUp.Add(0x11);
            swallowUp.Add(0xA2);
            swallowUp.Add(0xA3);
        }
    }

    IntPtr WindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == 0x00FF)
        {
            ReadRaw(lParam);
        }

        return DefWindowProc(hwnd, msg, wParam, lParam);
    }

    void ReadRaw(IntPtr handle)
    {
        if (Interlocked.Increment(ref rawDepth) > 1)
        {
            Interlocked.Decrement(ref rawDepth);
            return;
        }

        try
        {
            ReadRawOnce(handle);
        }
        finally
        {
            Interlocked.Decrement(ref rawDepth);
        }
    }

    void ReadRawOnce(IntPtr handle)
    {
        uint size = 0;
        var header = Marshal.SizeOf<RawInputHeader>();
        GetRawInputData(handle, 0x10000003, IntPtr.Zero, ref size, header);
        if (size < header + 24)
        {
            return;
        }

        var buffer = new byte[size];
        var written = size;
        if (GetRawInputData(handle, 0x10000003, buffer, ref written, header) == uint.MaxValue)
        {
            return;
        }

        if (BitConverter.ToUInt32(buffer, 0) != 0)
        {
            return;
        }

        var flags = BitConverter.ToUInt16(buffer, header);
        var buttonFlags = BitConverter.ToUInt16(buffer, header + 4);
        var wheel = BitConverter.ToInt16(buffer, header + 6);
        var x = BitConverter.ToInt32(buffer, header + 12);
        var y = BitConverter.ToInt32(buffer, header + 16);
        var relative = (flags & 0x0001) == 0;
        if (!relative)
        {
            x = 0;
            y = 0;
        }

        var scrolled = (buttonFlags & 0x0400) != 0 ? wheel : (short)0;
        var buttonsOnly = (ushort)(buttonFlags & 0x00FF);
        OnRaw(x, y, buttonsOnly, scrolled);
    }

    static DesktopScreen Screen()
    {
        var width = Math.Max(GetSystemMetrics(0), 1);
        var height = Math.Max(GetSystemMetrics(1), 1);
        return new DesktopScreen(0, 0, width, height);
    }

    static int Clamp(int value, int low, int high) => Math.Min(Math.Max(value, low), Math.Max(low, high));

    readonly record struct DesktopScreen(int X, int Y, int Width, int Height);

    const string ClassName = "NexusPointerInput";
    const uint Mouse = 0;
    const uint MouseLeftDown = 0x0002;
    const uint MouseLeftUp = 0x0004;
    const uint MouseRightDown = 0x0008;
    const uint MouseRightUp = 0x0010;
    const uint MouseWheel = 0x0800;

    [StructLayout(LayoutKind.Sequential)]
    struct Input
    {
        public uint Type;
        public InputUnion Union;
        public MouseInput Mouse
        {
            get => Union.Mouse;
            set => Union.Mouse = value;
        }
    }

    [StructLayout(LayoutKind.Explicit)]
    struct InputUnion
    {
        [FieldOffset(0)] public MouseInput Mouse;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MouseInput
    {
        public int X;
        public int Y;
        public uint Data;
        public uint Flags;
        public uint Time;
        public IntPtr Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Point
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct RawInputDevice
    {
        public ushort UsagePage;
        public ushort Usage;
        public uint Flags;
        public IntPtr Target;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct RawInputHeader
    {
        public uint Type;
        public uint Size;
        public IntPtr Device;
        public IntPtr WParam;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Msg
    {
        public IntPtr Hwnd;
        public uint Message;
        public IntPtr WParam;
        public IntPtr LParam;
        public uint Time;
        public Point Point;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WndClass
    {
        public uint Style;
        public IntPtr WindowProc;
        public int ClassExtra;
        public int WindowExtra;
        public IntPtr Instance;
        public IntPtr Icon;
        public IntPtr Cursor;
        public IntPtr Background;
        public string? MenuName;
        public string ClassName;
    }

    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    delegate IntPtr WndProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool SetCursorPos(int x, int y);

    [DllImport("user32.dll")]
    static extern uint SendInput(uint count, Input[] inputs, int size);

    [DllImport("user32.dll")]
    static extern bool ClipCursor(ref Rect rect);

    [DllImport("user32.dll")]
    static extern bool ClipCursor(IntPtr rect);

    [DllImport("user32.dll")]
    static extern int ShowCursor(bool show);

    [DllImport("user32.dll")]
    static extern bool GetCursorPos(out Point point);

    [DllImport("user32.dll")]
    static extern int GetSystemMetrics(int index);

    [DllImport("user32.dll")]
    static extern bool RegisterRawInputDevices(RawInputDevice[] devices, uint count, int size);

    [DllImport("user32.dll")]
    static extern uint GetRawInputData(IntPtr raw, uint command, IntPtr data, ref uint size, int header);

    [DllImport("user32.dll")]
    static extern uint GetRawInputData(IntPtr raw, uint command, byte[] data, ref uint size, int header);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern ushort RegisterClass(ref WndClass cls);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool UnregisterClass(string className, IntPtr instance);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr CreateWindowEx(uint exStyle, string cls, string name, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [DllImport("user32.dll")]
    static extern bool DestroyWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern IntPtr DefWindowProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern int GetMessage(out Msg message, IntPtr hwnd, uint min, uint max);

    [DllImport("user32.dll")]
    static extern bool TranslateMessage(ref Msg message);

    [DllImport("user32.dll")]
    static extern IntPtr DispatchMessage(ref Msg message);

    [DllImport("user32.dll")]
    static extern bool PostThreadMessage(uint thread, uint msg, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll")]
    static extern uint GetCurrentThreadId();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr GetModuleHandle(string? name);

    [DllImport("user32.dll")]
    static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);

    [DllImport("user32.dll")]
    static extern bool UnhookWindowsHookEx(IntPtr hook);

    [DllImport("user32.dll")]
    static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);

    [DllImport("ole32.dll")]
    static extern int OleInitialize(IntPtr reserved);

    [StructLayout(LayoutKind.Sequential)]
    struct KeyHook
    {
        public uint VirtualKey;
        public uint Scan;
        public uint Flags;
        public uint Time;
        public IntPtr Extra;
    }
}
