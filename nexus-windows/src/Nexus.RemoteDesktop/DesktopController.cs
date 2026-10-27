namespace Nexus.RemoteDesktop;

public sealed class DesktopController : IDisposable
{
    readonly DesktopBrowser browser = new();
    readonly DesktopAdvertiser advertiser = new();
    List<DesktopPeer> discovered = new();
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

    public bool Sharing { get; private set; }
    public int FramesPerSecond { get; private set; } = 60;
    public int MonitorIndex { get; private set; }
    public IReadOnlyList<DesktopDisplay> Monitors { get; private set; } = Array.Empty<DesktopDisplay>();
    Guid sharedId;
    string sharedName = "";
    public string Status { get; private set; } = "Screen sharing is off.";
    public IReadOnlyList<DesktopPeer> Peers { get; private set; } = Array.Empty<DesktopPeer>();
    public event Action? Changed;
    public event Action<string>? Hello;

    public DesktopController()
    {
        viewingWatch = new Timer(_ => WatchViewing(), null, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(1));
        browser.PeersChanged += found =>
        {
            discovered = found.ToList();
            PublishPeers();
        };
    }

    public void SetComputers(IReadOnlyList<DesktopComputer> found)
    {
        computers = found.ToList();
        PublishPeers();
    }

    void PublishPeers()
    {
        var merged = DesktopTarget.Visible(discovered, computers);
        if (SamePeers(Peers, merged))
        {
            return;
        }

        Peers = merged;
        host?.SetPeers(merged);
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
            if (left[index].Id != right[index].Id || left[index].Name != right[index].Name || left[index].Host != right[index].Host || left[index].Port != right[index].Port)
            {
                return false;
            }
        }

        return true;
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
    }

    public void Refresh()
    {
        browser.SelfId = selfId;
        browser.RefreshSeen();
    }

    public void Share(Guid id, string name)
    {
        lock (gate)
        {
            if (Sharing)
            {
                return;
            }

            Sharing = true;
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
                session = new DesktopHost();
                session.SetIdentity(localPublic, agree);
                session.SetPeers(Peers);
                session.Hello += peerName => Hello?.Invoke(peerName);
                var port = session.Start(FramesPerSecond, display);
                lock (gate)
                {
                    host = session;
                }

                session.SetFrameRate(FramesPerSecond);

                advertiser.Publish(name, id, port);
                Status = "Sharing " + display.Name + ".";
            }
            catch (Exception exception)
            {
                session?.Dispose();
                Status = exception is DesktopException desktop ? desktop.Message : "The hardware encoder could not start.";
                lock (gate)
                {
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
        try
        {
            advertiser.Stop();
        }
        catch (Exception)
        {
        }

        DesktopHost? session;
        lock (gate)
        {
            session = host;
            host = null;
            Sharing = false;
        }

        try
        {
            session?.Dispose();
        }
        catch (Exception)
        {
        }

        Status = "Screen sharing is off.";
        Changed?.Invoke();
    }

    public void SetFrameRate(int rate)
    {
        FramesPerSecond = rate >= 120 ? 120 : 60;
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
        Changed?.Invoke();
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
        Status = "A computer is viewing this screen.";
        Changed?.Invoke();
    }

    public void Reject()
    {
        host?.Reject();
        Changed?.Invoke();
    }

    public void Preview()
    {
        try
        {
            var session = new ScreenMirror();
            if (Monitors.Count == 0)
            {
                Monitors = DesktopCapture.Monitors();
            }

            session.Open(DesktopDisplay.Choose(Monitors, MonitorIndex));
            DesktopWindow.ShowLocal(session, "This screen");
            Status = "Showing this screen.";
        }
        catch (Exception exception)
        {
            Status = exception is DesktopException desktopException ? desktopException.Message : "This PC has no main display to share.";
        }

        Changed?.Invoke();
    }

    public void View(DesktopPeer peer)
    {
        if (Interlocked.Exchange(ref opening, 1) == 1)
        {
            return;
        }

        try
        {
            Open(peer);
        }
        finally
        {
            opening = 0;
        }
    }

    void Open(DesktopPeer peer)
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
            opened.Open(peer.Host, peer.Port, selfId, peer.Id);
            DesktopWindow.Show(opened, "Remote Desktop");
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
        StopSharing();
        viewer?.Dispose();
        browser.Dispose();
        advertiser.Dispose();
    }
}
