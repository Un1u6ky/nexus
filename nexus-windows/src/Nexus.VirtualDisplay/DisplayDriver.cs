using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using Nexus.RemoteDesktop;

namespace Nexus.VirtualDisplay;

/// The Nexus Display driver (Driver/NexusDisplay.cpp): an IddCx adapter with no monitor until Nexus asks for one.
/// Nexus opens the driver's device interface, plugs one monitor in with an IOCTL and keeps that handle open
/// while the monitor is in use. Closing the handle, or Nexus quitting, unplugs it.
public static class DisplayDriver
{
    /// GUID_NEXUS_DISPLAY_INTERFACE in Driver/NexusDisplayControl.h.
    public static readonly Guid Interface = new("1B3B55ED-7C5C-4C7E-80B0-4EA82C92626E");
    public const uint AddCode = 0x00222000;
    public const uint RemoveCode = 0x00222004;
    public const uint Version = 1;

    static readonly object Gate = new();
    static SafeFileHandle? owner;

    /// The unsigned driver package that ships next to Nexus.App.exe. NexusDisplaySetup signs it on this PC.
    public static string PackageFolder => Path.Combine(AppContext.BaseDirectory, "NexusDisplay");

    public static bool PackagePresent =>
        File.Exists(Path.Combine(PackageFolder, "NexusDisplay.inf")) && File.Exists(Path.Combine(PackageFolder, "NexusDisplaySetup.exe"));

    public static bool IsInstalled()
    {
        try
        {
            return InterfacePath() is not null;
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// DriverVer of the package's NexusDisplay.inf, or null when there is no package.
    public static System.Version? PackageVersion()
    {
        try
        {
            var inf = Path.Combine(PackageFolder, "NexusDisplay.inf");
            return File.Exists(inf) ? InfVersion(File.ReadAllText(inf)) : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// The version in a "DriverVer=11/08/2026,1.0.1.0" line.
    public static System.Version? InfVersion(string inf)
    {
        foreach (var raw in inf.Split('\n'))
        {
            var line = raw.Trim();
            if (!line.StartsWith("DriverVer", StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            var comma = line.IndexOf(',');
            var end = line.IndexOf(';');
            var text = comma < 0 ? "" : line[(comma + 1)..(end > comma ? end : line.Length)].Trim();
            return System.Version.TryParse(text, out var version) ? version : null;
        }

        return null;
    }

    /// The driver version Windows runs for the device, or null when it is not installed or not started.
    public static System.Version? InstalledVersion()
    {
        try
        {
            var path = InterfacePath();
            if (path is null)
            {
                return null;
            }

            var instance = InterfaceString(path, InstanceIdKey);
            if (instance is null || CM_Locate_DevNode(out var node, instance, 0) != 0)
            {
                return null;
            }

            var key = DriverVersionKey;
            var buffer = new byte[256];
            var size = buffer.Length;
            if (CM_Get_DevNode_Property(node, ref key, out _, buffer, ref size, 0) != 0)
            {
                return null;
            }

            var text = System.Text.Encoding.Unicode.GetString(buffer, 0, size).TrimEnd('\0');
            return System.Version.TryParse(text, out var version) ? version : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// True when this copy of Nexus carries a newer driver than the one Windows runs.
    public static bool UpdateAvailable() =>
        PackageVersion() is { } package && InstalledVersion() is { } installed && package > installed;

    /// The elevated command: sign the package on this PC, create the device, install the driver.
    public static string InstallArguments(string folder) => $"install \"{folder.TrimEnd('\\')}\""; // not UI

    /// Runs NexusDisplaySetup.exe after the Windows admin prompt. Null on success, otherwise what went wrong.
    public static Task<string?> InstallAsync() => Task.Run<string?>(() =>
    {
        if (!PackagePresent)
        {
            return "This copy of Nexus has no display driver package.";
        }

        try
        {
            using var process = Process.Start(new ProcessStartInfo(Path.Combine(PackageFolder, "NexusDisplaySetup.exe"), InstallArguments(PackageFolder))
            {
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            });
            if (process is null)
            {
                return "The driver setup did not start.";
            }

            process.WaitForExit();
            if (process.ExitCode != 0)
            {
                return $"The driver setup failed: {new Win32Exception(process.ExitCode).Message}";
            }
        }
        catch (Win32Exception)
        {
            return "Windows did not allow the driver setup.";
        }

        for (var attempt = 0; attempt < 20 && !IsInstalled(); attempt++)
        {
            Thread.Sleep(500);
        }

        return IsInstalled() ? null : "Windows installed the driver, but its adapter did not start.";
    });

    /// The IOCTL input: NEXUS_DISPLAY_MODE, four little-endian 32-bit numbers.
    public static byte[] Encode(int width, int height, int rate)
    {
        var bytes = new byte[16];
        BitConverter.TryWriteBytes(bytes.AsSpan(0), Version);
        BitConverter.TryWriteBytes(bytes.AsSpan(4), (uint)width);
        BitConverter.TryWriteBytes(bytes.AsSpan(8), (uint)height);
        BitConverter.TryWriteBytes(bytes.AsSpan(12), (uint)rate);
        return bytes;
    }

    /// Plugs in one monitor of `width` × `height` pixels at `rate` Hz and returns where it is on the desktop.
    public static DesktopDisplay AddMonitor(int width, int height, int rate)
    {
        lock (Gate)
        {
            if (owner is null || owner.IsInvalid || owner.IsClosed)
            {
                var path = InterfacePath() ?? throw new DesktopException("Install the Nexus display driver first.");
                var handle = CreateFile(path, GenericRead | GenericWrite, FileShareRead | FileShareWrite, IntPtr.Zero, OpenExisting, 0, IntPtr.Zero);
                if (handle.IsInvalid)
                {
                    var error = Marshal.GetLastWin32Error();
                    handle.Dispose();
                    throw new DesktopException($"Nexus cannot open the display driver: {new Win32Exception(error).Message}");
                }

                owner = handle;
            }

            var input = Encode(width, height, rate);
            if (!DeviceIoControl(owner, AddCode, input, input.Length, null, 0, out _, IntPtr.Zero))
            {
                var error = Marshal.GetLastWin32Error();
                ReleaseHandle();
                throw new DesktopException($"The display driver did not add the monitor: {new Win32Exception(error).Message}");
            }
        }

        (DesktopDisplay Display, int Rate, string Device)? found = null;
        for (var attempt = 0; attempt < 50 && found is null; attempt++)
        {
            Thread.Sleep(100);
            found = DisplayMonitor.Find();
        }

        if (found is not { } monitor)
        {
            RemoveMonitor();
            throw new DesktopException("Windows did not add the virtual display.");
        }

        // Windows may bring back the mode it saved for this monitor last time.
        if (monitor.Display.Width != width || monitor.Display.Height != height || !RateMatches(monitor.Rate, rate))
        {
            DisplayMonitor.SetMode(monitor.Device, width, height, rate);
            Thread.Sleep(300);
            monitor = DisplayMonitor.Find() ?? monitor;
        }

        if (!RateMatches(monitor.Rate, rate))
        {
            RemoveMonitor();
            throw new DesktopException($"The virtual display runs at {monitor.Rate} Hz instead of {rate} Hz.");
        }

        return monitor.Display;
    }

    /// Unplugs the monitor. Nothing to do when Nexus has none plugged in.
    public static void RemoveMonitor()
    {
        lock (Gate)
        {
            if (owner is null)
            {
                return;
            }

            try
            {
                DeviceIoControl(owner, RemoveCode, null, 0, null, 0, out _, IntPtr.Zero);
            }
            catch (Exception)
            {
            }

            ReleaseHandle();
        }
    }

    /// Windows reports 59 for 59.94 Hz. 0 and 1 mean the default rate and count as unknown.
    public static bool RateMatches(int reported, int wanted) => reported <= 1 || Math.Abs(reported - wanted) <= 1;

    static void ReleaseHandle()
    {
        owner?.Dispose();
        owner = null;
    }

    /// The first present device interface of the driver, or null when it is not installed or not started.
    static string? InterfacePath()
    {
        var guid = Interface;
        if (CM_Get_Device_Interface_List_Size(out var length, ref guid, null, 0) != 0 || length <= 1)
        {
            return null;
        }

        var buffer = new char[length];
        if (CM_Get_Device_Interface_List(ref guid, null, buffer, length, 0) != 0)
        {
            return null;
        }

        var first = new string(buffer).Split('\0', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
        return string.IsNullOrEmpty(first) ? null : first;
    }

    static string? InterfaceString(string path, DevPropKey key)
    {
        var buffer = new byte[1024];
        var size = buffer.Length;
        if (CM_Get_Device_Interface_Property(path, ref key, out _, buffer, ref size, 0) != 0)
        {
            return null;
        }

        return System.Text.Encoding.Unicode.GetString(buffer, 0, size).TrimEnd('\0');
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DevPropKey
    {
        public Guid fmtid;
        public uint pid;
    }

    static readonly DevPropKey InstanceIdKey = new() { fmtid = new Guid("78c34fc8-104a-4aca-9ea4-524d52996e57"), pid = 256 };
    static readonly DevPropKey DriverVersionKey = new() { fmtid = new Guid("a8b865dd-2e3d-4094-ad97-e593a70c75d6"), pid = 3 };

    [DllImport("cfgmgr32.dll", EntryPoint = "CM_Get_Device_Interface_PropertyW", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_Property(string path, ref DevPropKey key, out uint type, byte[] buffer, ref int size, uint flags);

    [DllImport("cfgmgr32.dll", EntryPoint = "CM_Locate_DevNodeW", CharSet = CharSet.Unicode)]
    static extern int CM_Locate_DevNode(out uint node, string instance, uint flags);

    [DllImport("cfgmgr32.dll", EntryPoint = "CM_Get_DevNode_PropertyW", CharSet = CharSet.Unicode)]
    static extern int CM_Get_DevNode_Property(uint node, ref DevPropKey key, out uint type, byte[] buffer, ref int size, uint flags);

    const uint GenericRead = 0x80000000;
    const uint GenericWrite = 0x40000000;
    const uint FileShareRead = 0x1;
    const uint FileShareWrite = 0x2;
    const uint OpenExisting = 3;

    [DllImport("cfgmgr32.dll", EntryPoint = "CM_Get_Device_Interface_List_SizeW", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List_Size(out int length, ref Guid interfaceClass, string? deviceId, uint flags);

    [DllImport("cfgmgr32.dll", EntryPoint = "CM_Get_Device_Interface_ListW", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List(ref Guid interfaceClass, string? deviceId, [Out] char[] buffer, int length, uint flags);

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle device, uint code, byte[]? input, int inputLength, byte[]? output, int outputLength, out int returned, IntPtr overlapped);
}
