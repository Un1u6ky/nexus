namespace Nexus.Web;

/// The core calls the Nexus Web panel makes. The real app passes `SessionModel`; tests pass a fake.
public interface IWebBackend
{
    /// The server state as the JSON the core returns.
    string Status();
    void Start(ushort httpsPort, ushort bootstrapPort, bool advertise);
    void Autostart();
    void Stop();
    string RotateCode();
    void SetPermission(Guid deviceId, string name, bool allowed);
    void Disconnect(Guid deviceId);
    void Revoke(Guid deviceId);
    void StopBrowserMedia();
}

/// A failure with text meant for the window.
public sealed class WebOperationException : Exception
{
    public WebOperationException(string message) : base(message)
    {
    }
}

/// The Settings › Nexus Web panel: switches the local server on and off, shows the addresses, the one-time
/// pairing code and QR, and lists the paired browsers with their permissions.
public sealed class WebModel
{
    IWebBackend? backend;
    string lastRaw = "";

    public WebStatus Status { get; private set; } = WebStatus.Disabled;
    public string Error { get; private set; } = "";
    public bool Busy { get; private set; }

    public event Action? Changed;

    public WebModel(IWebBackend? backend = null)
    {
        this.backend = backend;
        Refresh(true);
    }

    public bool IsOn => Status.Enabled;
    public WebActivity? Activity => Status.Activity;

    public void Attach(IWebBackend? backend)
    {
        this.backend = backend;
        Error = "";
        lastRaw = "";
        Refresh(true);
        Changed?.Invoke();
    }

    /// Starts the server again after launch when the person left it on.
    public void Autostart()
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            backend.Autostart();
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Refresh(true);
        Changed?.Invoke();
    }

    public void Refresh() => Refresh(false);

    void Refresh(bool force)
    {
        if (backend is null)
        {
            if (force || Status.Enabled)
            {
                lastRaw = "";
                Status = WebStatus.Disabled;
                Changed?.Invoke();
            }
            return;
        }

        string raw;
        try
        {
            raw = backend.Status() ?? "";
        }
        catch (Exception error)
        {
            Error = Message(error);
            return;
        }

        if (!force && raw == lastRaw)
        {
            return;
        }

        lastRaw = raw;
        Status = WebStatus.Parse(raw);
        Changed?.Invoke();
    }

    public void SetEnabled(bool enabled)
    {
        if (backend is null || Busy)
        {
            return;
        }

        Busy = true;
        Error = "";
        Changed?.Invoke();
        try
        {
            if (enabled)
            {
                backend.Start(0, 0, true);
            }
            else
            {
                backend.Stop();
            }
        }
        catch (Exception error)
        {
            Error = Message(error);
        }
        finally
        {
            Busy = false;
        }

        Refresh(true);
        Changed?.Invoke();
    }

    public void RotateCode()
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            var raw = backend.RotateCode() ?? "";
            if (raw.Length > 0)
            {
                lastRaw = raw;
                Status = WebStatus.Parse(raw);
            }
            else
            {
                Refresh(true);
            }
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Changed?.Invoke();
    }

    public void SetPermission(WebPermission permission, Guid browser, bool allowed)
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            backend.SetPermission(browser, permission.Key(), allowed);
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Refresh(true);
        Changed?.Invoke();
    }

    public void Disconnect(Guid browser)
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            backend.Disconnect(browser);
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Refresh(true);
        Changed?.Invoke();
    }

    public void Revoke(Guid browser)
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            backend.Revoke(browser);
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Refresh(true);
        Changed?.Invoke();
    }

    /// Stops the browser camera, microphone, and sound from the native Nexus Web panel.
    public void StopBrowserMedia()
    {
        if (backend is null)
        {
            return;
        }

        Error = "";
        try
        {
            backend.StopBrowserMedia();
        }
        catch (Exception error)
        {
            Error = Message(error);
        }

        Refresh(true);
        Changed?.Invoke();
    }

    static string Message(Exception error) => error.Message;
}
