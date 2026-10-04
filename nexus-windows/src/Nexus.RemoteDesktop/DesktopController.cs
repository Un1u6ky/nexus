namespace Nexus.RemoteDesktop;

public sealed class DesktopController : IDisposable
{
    readonly DesktopBrowser browser = new();
    readonly DesktopAdvertiser advertiser = new();
    readonly object gate = new();
    DesktopHost? host;
    DesktopViewer? viewer;
    Guid? selfId;

    public bool Sharing { get; private set; }
    public string Status { get; private set; } = "Screen sharing is off.";
    public IReadOnlyList<DesktopPeer> Peers { get; private set; } = Array.Empty<DesktopPeer>();
    public event Action? Changed;
    public event Action<string>? Hello;

    public DesktopController()
    {
        browser.PeersChanged += found =>
        {
            Peers = found;
            host?.SetPeers(found);
            Changed?.Invoke();
        };
    }

    public void Browse(Guid? id)
    {
        selfId = id;
        browser.SelfId = id;
        browser.Start();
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
        browser.SelfId = id;
        ThreadPool.QueueUserWorkItem(_ =>
        {
            DesktopHost? session = null;
            try
            {
                session = new DesktopHost();
                session.SetPeers(Peers);
                session.Hello += peerName => Hello?.Invoke(peerName);
                var port = session.Start();
                lock (gate)
                {
                    host = session;
                }

                advertiser.Publish(name, id, port);
                Status = "Sharing the main screen.";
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
        advertiser.Stop();
        DesktopHost? session;
        lock (gate)
        {
            session = host;
            host = null;
            Sharing = false;
        }

        session?.Dispose();
        Status = "Screen sharing is off.";
        Changed?.Invoke();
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
            session.Open();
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
        viewer?.Close();
        var opened = new DesktopViewer();
        opened.Status += text =>
        {
            Status = text;
            Changed?.Invoke();
        };
        viewer = opened;
        Status = $"Asking {peer.Name} to share the screen…";
        Changed?.Invoke();
        try
        {
            opened.Open(peer.Host, peer.Port);
            DesktopWindow.Show(opened, peer.Name);
        }
        catch (Exception exception)
        {
            Status = exception is DesktopException desktop ? desktop.Message : "This PC has no hardware HEVC decoder.";
            opened.Close();
            viewer = null;
            Changed?.Invoke();
        }
    }

    public void Dispose()
    {
        StopSharing();
        viewer?.Dispose();
        browser.Dispose();
        advertiser.Dispose();
    }
}
