using System.Runtime.InteropServices;

namespace Nexus.RemoteCamera;

/// Keeps Wi-Fi steady while a phone streams its camera or microphone, as game streaming clients do on Windows.
/// Windows scans for other networks in the background and the radio leaves the channel for each scan, which held
/// phone frames back by 100–900 ms. Media streaming mode also asks the driver to keep the radio awake.
/// Both settings belong to the open WLAN handle: Windows puts them back when it is closed, or when Nexus exits.
public sealed class WifiStreaming : IDisposable
{
    const int BackgroundScan = 2;
    const int MediaStreaming = 3;

    readonly object gate = new();
    IntPtr handle;

    public void Start()
    {
        lock (gate)
        {
            if (handle != IntPtr.Zero)
            {
                return;
            }

            try
            {
                if (WlanOpenHandle(2, IntPtr.Zero, out _, out var opened) != 0)
                {
                    return;
                }

                handle = opened;
                if (WlanEnumInterfaces(handle, IntPtr.Zero, out var list) != 0 || list == IntPtr.Zero)
                {
                    return;
                }

                try
                {
                    var count = Marshal.ReadInt32(list);
                    for (var index = 0; index < count; index++)
                    {
                        // WLAN_INTERFACE_INFO: the GUID, a 256-character description, and the state.
                        var id = Marshal.PtrToStructure<Guid>(list + 8 + index * 532);
                        var off = 0;
                        var on = 1;
                        WlanSetInterface(handle, ref id, BackgroundScan, 4, ref off, IntPtr.Zero);
                        WlanSetInterface(handle, ref id, MediaStreaming, 4, ref on, IntPtr.Zero);
                    }
                }
                finally
                {
                    WlanFreeMemory(list);
                }
            }
            catch (Exception)
            {
                // No WLAN service, for example on a PC with only Ethernet.
            }
        }
    }

    public void Stop()
    {
        lock (gate)
        {
            if (handle == IntPtr.Zero)
            {
                return;
            }

            try
            {
                WlanCloseHandle(handle, IntPtr.Zero);
            }
            catch (Exception)
            {
            }

            handle = IntPtr.Zero;
        }
    }

    public void Dispose() => Stop();

    [DllImport("wlanapi.dll")]
    static extern int WlanOpenHandle(uint clientVersion, IntPtr reserved, out uint negotiatedVersion, out IntPtr clientHandle);

    [DllImport("wlanapi.dll")]
    static extern int WlanCloseHandle(IntPtr clientHandle, IntPtr reserved);

    [DllImport("wlanapi.dll")]
    static extern int WlanEnumInterfaces(IntPtr clientHandle, IntPtr reserved, out IntPtr interfaceList);

    [DllImport("wlanapi.dll")]
    static extern int WlanSetInterface(IntPtr clientHandle, ref Guid interfaceGuid, int opCode, int dataSize, ref int data, IntPtr reserved);

    [DllImport("wlanapi.dll")]
    static extern void WlanFreeMemory(IntPtr memory);
}
