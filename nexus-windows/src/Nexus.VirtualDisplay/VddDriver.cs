using System.ComponentModel;
using System.Diagnostics;
using Nexus.RemoteDesktop;

namespace Nexus.VirtualDisplay;

/// Virtual Display Driver (github.com/VirtualDrivers/Virtual-Display-Driver, MIT, signed through SignPath).
/// Windows has no built-in way to add a monitor, so this signed IddCx driver adds one.
public static class VddDriver
{
    public const string PackageId = "VirtualDrivers.Virtual-Display-Driver";
    public const string ReleasesPage = "https://github.com/VirtualDrivers/Virtual-Display-Driver/releases";

    public static bool IsInstalled()
    {
        try
        {
            return VddMonitor.AdapterPresent() || VddPipe.Send("PING", 1) is not null;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// The elevated command: install the package, then let this user edit the driver's settings file.
    public static string InstallCommand() =>
        $"/c winget install --id {PackageId} -e --silent --accept-source-agreements --accept-package-agreements"
        + $" & if not exist \"{VddSettings.Folder}\" mkdir \"{VddSettings.Folder}\""
        + $" & icacls \"{VddSettings.Folder}\" /grant *S-1-5-32-545:(OI)(CI)M /T /Q";

    /// Installs the driver with winget after the Windows admin prompt. Opens the releases page when winget is missing.
    public static Task<bool> InstallAsync() => Task.Run(() =>
    {
        if (!HasWinget())
        {
            OpenReleases();
            return false;
        }

        try
        {
            using var process = Process.Start(new ProcessStartInfo("cmd.exe", InstallCommand())
            {
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            });
            process?.WaitForExit();
        }
        catch (Win32Exception)
        {
            // The admin prompt was declined.
            return false;
        }

        for (var attempt = 0; attempt < 20 && !IsInstalled(); attempt++)
        {
            Thread.Sleep(500);
        }

        return IsInstalled();
    });

    public static void OpenReleases()
    {
        try
        {
            Process.Start(new ProcessStartInfo(ReleasesPage) { UseShellExecute = true });
        }
        catch (Exception)
        {
        }
    }

    /// Adds one monitor of `width` × `height` pixels at `rate` Hz and returns where it is on the desktop.
    public static DesktopDisplay AddMonitor(int width, int height, int rate)
    {
        if (!IsInstalled())
        {
            throw new DesktopException("Install the virtual display driver first.");
        }

        try
        {
            string? current = File.Exists(VddSettings.FilePath) ? File.ReadAllText(VddSettings.FilePath) : null;
            Directory.CreateDirectory(VddSettings.Folder);
            File.WriteAllText(VddSettings.FilePath, VddSettings.WithResolution(current, width, height, rate));
        }
        catch (Exception exception) when (exception is UnauthorizedAccessException or IOException)
        {
            throw new DesktopException("Nexus cannot change the virtual display settings. Press Install driver once more to allow it.");
        }

        // Removing and adding the monitor makes the driver read the new resolution.
        VddPipe.Send(VddPipe.SetDisplayCount(0), 2);
        Thread.Sleep(300);
        if (VddPipe.Send(VddPipe.SetDisplayCount(1)) is null)
        {
            throw new DesktopException("The virtual display driver did not answer.");
        }

        (DesktopDisplay Display, int Rate, string Device)? found = null;
        for (var attempt = 0; attempt < 50 && found is null; attempt++)
        {
            Thread.Sleep(100);
            found = VddMonitor.Find();
        }

        if (found is not { } monitor)
        {
            throw new DesktopException("Windows did not add the virtual display.");
        }

        if (monitor.Display.Width != width || monitor.Display.Height != height || !RateMatches(monitor.Rate, rate))
        {
            VddMonitor.SetMode(monitor.Device, width, height, rate);
            Thread.Sleep(300);
            monitor = VddMonitor.Find() ?? monitor;
        }

        if (!RateMatches(monitor.Rate, rate))
        {
            RemoveMonitor();
            throw new DesktopException($"The virtual display runs at {monitor.Rate} Hz instead of {rate} Hz.");
        }

        return monitor.Display;
    }

    public static void RemoveMonitor()
    {
        try
        {
            VddPipe.Send(VddPipe.SetDisplayCount(0), 2);
        }
        catch (Exception)
        {
        }
    }

    /// Windows reports 59 for 59.94 Hz. 0 and 1 mean the default rate and count as unknown.
    public static bool RateMatches(int reported, int wanted) => reported <= 1 || Math.Abs(reported - wanted) <= 1;

    static bool HasWinget()
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo("where.exe", "winget")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
            });
            process?.WaitForExit(3000);
            return process?.ExitCode == 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}
