using System.Runtime.InteropServices;
using Nexus.RemoteDesktop;

namespace Nexus.VirtualDisplay;

/// Finds the monitor that Virtual Display Driver added and sets its mode.
public static class VddMonitor
{
    const uint AttachedToDesktop = 0x1;
    const int CurrentSettings = -1;
    const uint FieldsWidth = 0x80000;
    const uint FieldsHeight = 0x100000;
    const uint FieldsFrequency = 0x400000;
    const uint UpdateRegistry = 0x1;

    /// The driver's adapter is named "Virtual Display Driver" and its EDID maker is MTT.
    public static bool Matches(string adapterName, string adapterId, string monitorId)
    {
        return adapterName.Contains("Virtual Display", StringComparison.OrdinalIgnoreCase)
            || adapterId.Contains("MttVDD", StringComparison.OrdinalIgnoreCase)
            || monitorId.Contains(@"MONITOR\MTT", StringComparison.OrdinalIgnoreCase);
    }

    /// The driver is installed when Windows lists its adapter, with or without a monitor.
    public static bool AdapterPresent() => Outputs().Any(output => output.Matches);

    /// Where the virtual monitor is on the desktop, with its current mode, or null while it is not there yet.
    public static (DesktopDisplay Display, int Rate, string Device)? Find()
    {
        foreach (var output in Outputs())
        {
            if (!output.Matches || !output.Attached)
            {
                continue;
            }

            var mode = NewMode();
            if (!EnumDisplaySettings(output.Device, CurrentSettings, ref mode) || mode.dmPelsWidth == 0)
            {
                continue;
            }

            var display = new DesktopDisplay(mode.dmPositionX, mode.dmPositionY, (int)mode.dmPelsWidth, (int)mode.dmPelsHeight, false, "Nexus display");
            return (display, (int)mode.dmDisplayFrequency, output.Device);
        }

        return null;
    }

    /// Asks Windows to run the monitor at `width` × `height` and `rate` Hz. False when Windows refused.
    public static bool SetMode(string device, int width, int height, int rate)
    {
        var mode = NewMode();
        if (!EnumDisplaySettings(device, CurrentSettings, ref mode))
        {
            return false;
        }

        mode.dmPelsWidth = (uint)width;
        mode.dmPelsHeight = (uint)height;
        mode.dmDisplayFrequency = (uint)rate;
        mode.dmFields = FieldsWidth | FieldsHeight | FieldsFrequency;
        return ChangeDisplaySettingsEx(device, ref mode, IntPtr.Zero, UpdateRegistry, IntPtr.Zero) == 0;
    }

    static IEnumerable<(string Device, bool Attached, bool Matches)> Outputs()
    {
        var list = new List<(string, bool, bool)>();
        for (uint index = 0; index < 32; index++)
        {
            var adapter = NewDevice();
            if (!EnumDisplayDevices(null, index, ref adapter, 0))
            {
                break;
            }

            var monitor = NewDevice();
            var monitorId = EnumDisplayDevices(adapter.DeviceName, 0, ref monitor, 0) ? monitor.DeviceID : "";
            var matches = Matches(adapter.DeviceString, adapter.DeviceID, monitorId);
            list.Add((adapter.DeviceName, (adapter.StateFlags & AttachedToDesktop) != 0, matches));
        }

        return list;
    }

    static DisplayDevice NewDevice() => new() { cb = Marshal.SizeOf<DisplayDevice>() };

    static DevMode NewMode() => new() { dmSize = (ushort)Marshal.SizeOf<DevMode>() };

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DisplayDevice
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public uint StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DevMode
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public ushort dmSpecVersion;
        public ushort dmDriverVersion;
        public ushort dmSize;
        public ushort dmDriverExtra;
        public uint dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public uint dmDisplayOrientation;
        public uint dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public ushort dmLogPixels;
        public uint dmBitsPerPel;
        public uint dmPelsWidth;
        public uint dmPelsHeight;
        public uint dmDisplayFlags;
        public uint dmDisplayFrequency;
        public uint dmICMMethod;
        public uint dmICMIntent;
        public uint dmMediaType;
        public uint dmDitherType;
        public uint dmReserved1;
        public uint dmReserved2;
        public uint dmPanningWidth;
        public uint dmPanningHeight;
    }

    [DllImport("user32.dll", EntryPoint = "EnumDisplayDevicesW", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string? device, uint index, ref DisplayDevice info, uint flags);

    [DllImport("user32.dll", EntryPoint = "EnumDisplaySettingsW", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string device, int mode, ref DevMode info);

    [DllImport("user32.dll", EntryPoint = "ChangeDisplaySettingsExW", CharSet = CharSet.Unicode)]
    static extern int ChangeDisplaySettingsEx(string device, ref DevMode info, IntPtr window, uint flags, IntPtr parameter);
}
