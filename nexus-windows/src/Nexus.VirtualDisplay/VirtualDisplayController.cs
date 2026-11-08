using System.Globalization;
using Nexus.RemoteDesktop;

namespace Nexus.VirtualDisplay;

/// Virtual display: this PC gets a new monitor that another computer shows full screen,
/// or this PC's screen becomes the monitor of another computer. The picture and input go over NXRD.
public sealed class VirtualDisplayController : IDisposable
{
    readonly string ratePath;

    public VirtualDisplayController()
    {
        var directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
        ratePath = Path.Combine(directory, "virtual-display-rate.txt");
        Desktop = new DesktopController(displayMode: true);
        Desktop.SetFrameRate(LoadRate());
        // The driver has no monitor until a viewer asks for one, and unplugs it when the viewer leaves or Nexus quits.
        Desktop.DisplayProvider = (width, height, rate) => DisplayDriver.AddMonitor(width, height, rate);
        Desktop.DisplayReleased += DisplayDriver.RemoveMonitor;
    }

    public DesktopController Desktop { get; }

    public int FramesPerSecond => Desktop.FramesPerSecond;

    public bool DriverInstalled { get; private set; }

    public bool Installing { get; private set; }

    /// This copy of Nexus carries a newer driver than the one installed. Install driver then reads Update driver.
    public bool DriverOutdated { get; private set; }

    /// What the page says above Install driver: why a driver is needed, or why the last install failed.
    public string DriverHint { get; private set; } = DefaultHint;

    const string DefaultHint = "A virtual display needs the Nexus display driver. Windows asks for an administrator once.";
    const string UpdateHint = "This copy of Nexus has a newer display driver. Windows asks for an administrator once.";

    void ReadDriverState()
    {
        DriverInstalled = DisplayDriver.IsInstalled();
        DriverOutdated = DriverInstalled && DisplayDriver.UpdateAvailable();
    }

    public event Action? Changed;

    public void CheckDriver()
    {
        ReadDriverState();
        if (!Installing && DriverHint is DefaultHint or UpdateHint)
        {
            DriverHint = DriverOutdated ? UpdateHint : DefaultHint;
        }

        Changed?.Invoke();
    }

    public async Task InstallDriverAsync()
    {
        if (Installing)
        {
            return;
        }

        Installing = true;
        Changed?.Invoke();
        try
        {
            var error = await DisplayDriver.InstallAsync();
            ReadDriverState();
            DriverHint = error ?? (DriverOutdated ? UpdateHint : DefaultHint);
        }
        finally
        {
            Installing = false;
            Changed?.Invoke();
        }
    }

    public void Offer(Guid id, string name) => Desktop.Share(id, name);

    public void Stop() => Desktop.StopSharing();

    public void SetFrameRate(int rate)
    {
        Desktop.SetFrameRate(rate);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(ratePath)!);
            File.WriteAllText(ratePath, Desktop.FramesPerSecond.ToString(CultureInfo.InvariantCulture));
        }
        catch (Exception)
        {
        }

        Changed?.Invoke();
    }

    /// Shows the other computer's new monitor full screen on `screen` (the monitor the Nexus window is on).
    public void Use(DesktopPeer peer, DesktopDisplay screen) => Desktop.View(peer, screen);

    int LoadRate()
    {
        try
        {
            if (File.Exists(ratePath) && int.TryParse(File.ReadAllText(ratePath).Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var saved))
            {
                return saved >= 120 ? 120 : 60;
            }
        }
        catch (Exception)
        {
        }

        return 120;
    }

    public void Dispose()
    {
        Desktop.Dispose();
        DisplayDriver.RemoveMonitor();
    }
}
