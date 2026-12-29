namespace Nexus.RemoteDesktop;

public sealed class DesktopController : IDisposable
{
    readonly DesktopBrowser browser = new();
    readonly DesktopAdvertiser advertiser = new();
    readonly DesktopProbe probe = new();
    Timer? probeTimer;
    List<DesktopPeer> discovered = new();
    List<DesktopPeer> probed = new();
    List<DesktopComputer> computers = new();
    readonly object gate = new();
    readonly Timer viewingWatch;
    DesktopHost? host;
    DesktopViewer? viewer;
    Guid? selfId;
    Guid? viewingId;
    DesktopPeer? viewedPeer;
    long viewingMissingSince;
    int opening;
    byte[]? localPublic;
    Func<Guid, byte[], byte[]?>? agree;
    readonly Guid fallbackPresence = Guid.NewGuid();

    /// The rotating id from the core, announced instead of the device id.
    public Func<Guid?>? Presence { get; set; }

    /// Turns an announced id into the trusted computer that sent it.
    public Func<Guid, Guid>? Resolve
    {
        get => browser.ResolvePresence;
        set
        {
            browser.ResolvePresence = value;
            probe.ResolvePresence = value;
        }
    }

    Guid Announced() => Presence?.Invoke() ?? fallbackPresence;

    public bool Sharing { get; private set; }
    public bool Viewing => viewer != null;
    public int FramesPerSecond { get; private set; } = 60;
    public int MonitorIndex { get; private set; }
    public int ResolutionWidth { get; private set; }
    public int ResolutionHeight { get; private set; }
    public IReadOnlyList<DesktopDisplay> Monitors { get; private set; } = Array.Empty<DesktopDisplay>();
    Guid sharedId;
    string sharedName = "";
    int shareToken;
    public string Status { get; private set; } = "Screen sharing is off.";
    /// The device that shows this PC's virtual monitor now, a phone or a computer.
    public Guid? DisplayViewer { get; private set; }
    public IReadOnlyList<DesktopPeer> Peers { get; private set; } = Array.Empty<DesktopPeer>();
    public event Action? Changed;
    public event Action<string>? Hello;
    /// Called right before this controller starts listening for viewers. Screen sharing and the virtual display share one port.
    public event Action? WillShare;
    /// Display mode only. The viewer left or sharing stopped, so the virtual monitor can go.
    public event Action? DisplayReleased;

    /// True for the virtual display page: it offers a new monitor instead of an existing screen,
    /// and lists only computers that offer one.
    public bool DisplayMode { get; }

    /// Display mode only. Makes the virtual monitor: width and height in pixels, frame rate. Returns where it is on the desktop.
    public Func<int, int, int, DesktopDisplay>? DisplayProvider { get; set; }

    public DesktopController(bool displayMode = false)
    {
        DisplayMode = displayMode;
        if (displayMode)
        {
            FramesPerSecond = 120;
            Status = "Not offered as a display.";
        }

        viewingWatch = new Timer(_ =>
        {
            WatchViewing();
            // The core draws a new id every 15 minutes and on another network. The service follows it.
            if (Sharing)
            {
                advertiser.Rotate(Announced());
            }
        }, null, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(1));
        browser.PeersChanged += found =>
        {
            discovered = found.ToList();
            PublishPeers();
        };
        probe.PeersChanged += found =>
        {
            probed = found.ToList();
            PublishPeers();
        };
    }

    public void SetComputers(IReadOnlyList<DesktopComputer> found)
    {
        computers = found.ToList();
        PublishPeers();
    }

    /// A phone can be a display too. It is never listed as a computer, but the host names it when it asks.
    List<DesktopPeer> Named(IEnumerable<DesktopPeer> listed) =>
        listed.Concat(computers.Where(computer => computer.Phone).Select(phone => new DesktopPeer
        {
            Id = phone.Id,
            Name = phone.Name,
            Host = "",
            Port = 0,
        })).ToList();

    void PublishPeers()
    {
        var wanted = DisplayMode ? "display" : "";
        var found = DesktopProbeMessage.Merge(discovered, probed);
        var merged = DesktopTarget.Visible(found, computers).Where(peer => peer.Mode == wanted).ToList();
        host?.SetPeers(Named(merged));
        host?.SetPhones(computers.Where(computer => computer.Phone).Select(computer => computer.Id), computers.Where(computer => computer.Tablet).Select(computer => computer.Id));
        if (SamePeers(Peers, merged))
        {
            return;
        }

        Peers = merged;
        lock (gate)
        {
            if (viewingId is Guid current && merged.All(peer => peer.Id != current))
            {
                if (viewingMissingSince == 0)
                {
                    viewingMissingSince = Environment.TickCount64;
                }
            }
            else
            {
                viewingMissingSince = 0;
            }
        }

        Changed?.Invoke();
    }

    static bool SamePeers(IReadOnlyList<DesktopPeer> left, IReadOnlyList<DesktopPeer> right)
    {
        if (left.Count != right.Count)
        {
            return false;
        }

        for (var index = 0; index < left.Count; index++)
        {
            if (left[index].Id != right[index].Id || left[index].Name != right[index].Name || left[index].Host != right[index].Host || left[index].Port != right[index].Port || left[index].Mode != right[index].Mode)
            {
                return false;
            }
        }

        return true;
    }

    /// Lets go of a viewer that is no longer trusted. See `DesktopHost.KeepViewers`.
    public void KeepViewers(IReadOnlyCollection<Guid> trusted)
    {
        DesktopHost? session;
        lock (gate)
        {
            session = host;
        }

        session?.KeepViewers(trusted);
    }

    public void SetIdentity(byte[]? publicKey, Func<Guid, byte[], byte[]?>? agreeWith)
    {
        localPublic = publicKey is { Length: 65 } ? publicKey : null;
        agree = agreeWith;
        host?.SetIdentity(localPublic, agree);
        viewer?.SetIdentity(localPublic, agree);
    }

    public void Browse(Guid? id)
    {
        selfId = id;
        browser.SelfId = id;
        browser.Start();
        probeTimer ??= new Timer(_ => SendProbe(), null, TimeSpan.Zero, TimeSpan.FromSeconds(5));
    }

    /// Asks each trusted computer at its file-session address, for networks that carry no mDNS.
    void SendProbe()
    {
        if (selfId is null || localPublic is null)
        {
            return;
        }

        try
        {
            // A rotating id and no key, as in every announcement: the computer asked reads them back through its core.
            probe.Send(DesktopProbeMessage.Targets(computers), Announced(), new byte[65]);
        }
        catch (Exception)
        {
        }
    }

    public void Refresh()
    {
        browser.SelfId = selfId;
        browser.RefreshSeen();
        SendProbe();
    }

    public void Share(Guid id, string name)
    {
        if (!Sharing)
        {
            WillShare?.Invoke();
        }

        if (DisplayMode)
        {
            OfferDisplay(id, name);
            return;
        }

        int token;
        lock (gate)
        {
            if (Sharing)
            {
                return;
            }

            Sharing = true;
            token = ++shareToken;
        }

        Status = "Starting the screen…";
        Changed?.Invoke();
        selfId = id;
        sharedId = id;
        sharedName = name;
        browser.SelfId = id;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            DesktopHost? session = null;
            try
            {
                if (Monitors.Count == 0)
                {
                    Monitors = DesktopCapture.Monitors();
                }

                var display = DesktopDisplay.Choose(Monitors, MonitorIndex);
                var size = DesktopResolution.Choose(DesktopResolution.Choices(display.Width, display.Height), ResolutionWidth, ResolutionHeight);
                session = new DesktopHost { LocalId = id, Presence = Presence, ResolvePresence = Resolve };
                session.SetIdentity(localPublic, agree);
                session.SetPeers(Named(Peers));
                session.SetPhones(computers.Where(computer => computer.Phone).Select(computer => computer.Id), computers.Where(computer => computer.Tablet).Select(computer => computer.Id));
                session.Hello += peerName => Hello?.Invoke(peerName);
                var port = session.Start(FramesPerSecond, display, size.Width, size.Height);
                var current = false;
                lock (gate)
                {
                    current = token == shareToken;
                    if (current)
                    {
                        host = session;
                    }
                }

                if (!current)
                {
                    session.Dispose();
                    return;
                }

                session.SetFrameRate(FramesPerSecond);
                advertiser.Publish(name, Announced(), port);
                lock (gate)
                {
                    if (token != shareToken)
                    {
                        advertiser.Stop();
                        return;
                    }
                }

                Status = $"Sharing {display.Name}.";
            }
            catch (Exception exception)
            {
                session?.Dispose();
                Status = exception is DesktopException desktop ? desktop.Message : "The hardware encoder could not start.";
                lock (gate)
                {
                    if (token != shareToken)
                    {
                        return;
                    }

                    if (ReferenceEquals(host, session))
                    {
                        host = null;
                    }

                    Sharing = false;
                }
            }

            Changed?.Invoke();
        });
    }

    void OfferDisplay(Guid id, string name)
    {
        int token;
        lock (gate)
        {
            if (Sharing)
            {
                return;
            }

            Sharing = true;
            token = ++shareToken;
        }

        Status = "Starting…";
        Changed?.Invoke();
        selfId = id;
        sharedId = id;
        sharedName = name;
        browser.SelfId = id;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            DesktopHost? session = null;
            try
            {
                var provider = DisplayProvider ?? throw new DesktopException("This PC cannot add a virtual display.");
                session = new DesktopHost { DisplayRequested = provider, LocalId = id, Presence = Presence, ResolvePresence = Resolve };
                session.SetIdentity(localPublic, agree);
                session.SetPeers(Named(Peers));
                session.SetPhones(computers.Where(computer => computer.Phone).Select(computer => computer.Id), computers.Where(computer => computer.Tablet).Select(computer => computer.Id));
                var current = session;
                session.Hello += peerName => Hello?.Invoke(peerName);
                session.ViewerAccepted += peerName =>
                {
                    if (!ReferenceEquals(host, current))
                    {
                        return;
                    }

                    Status = peerName + " is this PC's display.";
                    DisplayViewer = current.CurrentViewer;
                    Changed?.Invoke();
                };
                session.ViewerLeft += () =>
                {
                    if (!ReferenceEquals(host, current))
                    {
                        return;
                    }

                    Status = "Waiting for a computer to use as a display.";
                    DisplayViewer = null;
                    DisplayReleased?.Invoke();
                    Changed?.Invoke();
                };
                session.DisplayFailed += text =>
                {
                    if (!ReferenceEquals(host, current))
                    {
                        return;
                    }

                    Status = text;
                    DisplayViewer = null;
                    DisplayReleased?.Invoke();
                    Changed?.Invoke();
                };
                var port = session.Start(FramesPerSecond);
                var live = false;
                lock (gate)
                {
                    live = token == shareToken;
                    if (live)
                    {
                        host = session;
                    }
                }

                if (!live)
                {
                    session.Dispose();
                    return;
                }

                advertiser.Publish(name, Announced(), port, "display");
                Status = "Waiting for a computer to use as a display.";
            }
            catch (Exception exception)
            {
                session?.Dispose();
                Status = exception is DesktopException desktop ? desktop.Message : "The virtual display could not start.";
                lock (gate)
                {
                    if (token != shareToken)
                    {
                        return;
                    }

                    if (ReferenceEquals(host, session))
                    {
                        host = null;
                    }

                    Sharing = false;
                }
            }

            Changed?.Invoke();
        });
    }

    public void StopSharing()
    {
        DesktopHost? session;
        lock (gate)
        {
            shareToken++;
            session = host;
            host = null;
            Sharing = false;
            DisplayViewer = null;
        }

        try
        {
            advertiser.Stop();
        }
        catch (Exception)
        {
        }

        try
        {
            session?.Dispose();
        }
        catch (Exception)
        {
        }

        Status = DisplayMode ? "Not offered as a display." : "Screen sharing is off.";
        if (DisplayMode)
        {
            DisplayReleased?.Invoke();
        }

        Changed?.Invoke();
    }

    public void SetFrameRate(int rate)
    {
        var next = rate >= 120 ? 120 : 60;
        if (DisplayMode)
        {
            if (next == FramesPerSecond)
            {
                return;
            }

            // The monitor itself runs at this rate, so it is made again.
            FramesPerSecond = next;
            RestartSharing();
            return;
        }

        FramesPerSecond = next;
        host?.SetFrameRate(FramesPerSecond);
    }

    public void RefreshMonitors()
    {
        Monitors = DesktopCapture.Monitors();
        if (Monitors.Count == 0)
        {
            return;
        }

        if ((uint)MonitorIndex >= (uint)Monitors.Count)
        {
            MonitorIndex = 0;
            for (var index = 0; index < Monitors.Count; index++)
            {
                if (Monitors[index].Primary)
                {
                    MonitorIndex = index;
                    break;
                }
            }
        }

        ClampResolution();
    }

    public void SetMonitor(int index)
    {
        if (Monitors.Count == 0)
        {
            RefreshMonitors();
        }

        if ((uint)index >= (uint)Monitors.Count || index == MonitorIndex)
        {
            return;
        }

        MonitorIndex = index;
        ClampResolution();
        Changed?.Invoke();
        RestartSharing();
    }

    public void SetResolution(int width, int height)
    {
        var choices = Resolutions;
        var size = DesktopResolution.Choose(choices, width, height);
        if (size.Width < 2 || (size.Width == ResolutionWidth && size.Height == ResolutionHeight))
        {
            return;
        }

        ResolutionWidth = size.Width;
        ResolutionHeight = size.Height;
        Changed?.Invoke();
        RestartSharing();
    }

    public IReadOnlyList<DesktopResolution> Resolutions
    {
        get
        {
            var display = DesktopDisplay.Choose(Monitors, MonitorIndex);
            return DesktopResolution.Choices(display.Width, display.Height);
        }
    }

    void ClampResolution()
    {
        if (ResolutionWidth < 2 || ResolutionHeight < 2)
        {
            return;
        }

        var size = DesktopResolution.Choose(Resolutions, ResolutionWidth, ResolutionHeight);
        if (size.Width != ResolutionWidth || size.Height != ResolutionHeight)
        {
            ResolutionWidth = 0;
            ResolutionHeight = 0;
        }
    }

    void RestartSharing()
    {
        if (!Sharing || sharedId == Guid.Empty)
        {
            return;
        }

        var id = sharedId;
        var name = sharedName;
        StopSharing();
        Share(id, name);
    }

    public void Allow()
    {
        host?.Allow();
        Status = DisplayMode ? "Adding the display…" : "A computer is viewing this screen.";
        Changed?.Invoke();
    }

    public void Reject()
    {
        host?.Reject();
        Changed?.Invoke();
    }

    /// Display mode: shows the other computer's new monitor full screen on `screen`, sized to it.
    public void View(DesktopPeer peer, DesktopDisplay? screen = null)
    {
        if (Interlocked.Exchange(ref opening, 1) == 1)
        {
            return;
        }

        try
        {
            Open(peer, screen);
        }
        finally
        {
            opening = 0;
        }
    }

    void Open(DesktopPeer peer, DesktopDisplay? screen)
    {
        viewer?.Close();
        var opened = new DesktopViewer();
        opened.SetIdentity(localPublic, agree);
        opened.Status += text =>
        {
            Status = text;
            if (text == "The other computer stopped sharing.")
            {
                browser.Forget(peer.Id);
            }

            Changed?.Invoke();
        };
        viewer = opened;
        viewingId = peer.Id;
        viewedPeer = peer;
        viewingMissingSince = 0;
        Status = $"Asking {peer.Name} to share the screen…";
        Changed?.Invoke();
        try
        {
            if (screen is { Width: > 0, Height: > 0 } target)
            {
                var size = DisplaySize.Fit(target.Width, target.Height);
                opened.Open(peer.Host, peer.Port, Announced(), peer.Id, size);
                DesktopWindow.Show(opened, DesktopText.Translate("Display for " + peer.Name), target);
            }
            else
            {
                opened.Open(peer.Host, peer.Port, Announced(), peer.Id);
                DesktopWindow.Show(opened, DesktopText.Translate("Remote desktop"));
            }
        }
        catch (Exception exception)
        {
            Status = exception is DesktopException desktop ? desktop.Message : "This PC has no hardware HEVC decoder.";
            opened.Close();
            viewer = null;
            viewingId = null;
            viewedPeer = null;
            Changed?.Invoke();
        }
    }

    void WatchViewing()
    {
        DesktopViewer? session;
        Guid? id;
        long missingSince;
        lock (gate)
        {
            session = viewer;
            id = viewingId;
            missingSince = viewingMissingSince;
        }

        if (session is null || id is null || session.Interrupted || missingSince == 0)
        {
            return;
        }

        if (session.HasRecentVideo(5000) || Environment.TickCount64 - missingSince < 8000)
        {
            return;
        }

        session.RemoteStopped();
        lock (gate)
        {
            if (viewingId == id)
            {
                viewingId = null;
                viewedPeer = null;
                viewingMissingSince = 0;
            }
        }
    }

    public void Dispose()
    {
        viewingWatch.Dispose();
        probeTimer?.Dispose();
        probe.Dispose();
        StopSharing();
        viewer?.Dispose();
        browser.Dispose();
        advertiser.Dispose();
    }
}
