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
        Desktop.DisplayProvider = (width, height, rate) => VddDriver.AddMonitor(width, height, rate);
        Desktop.DisplayReleased += VddDriver.RemoveMonitor;
    }

    public DesktopController Desktop { get; }

    public int FramesPerSecond => Desktop.FramesPerSecond;

    public bool DriverInstalled { get; private set; }

    public bool Installing { get; private set; }

    public event Action? Changed;

    public void CheckDriver()
    {
        DriverInstalled = VddDriver.IsInstalled();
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
            DriverInstalled = await VddDriver.InstallAsync();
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
        VddDriver.RemoveMonitor();
    }
}
