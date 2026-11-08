using System.Runtime.InteropServices;

namespace Nexus.DeviceControl;

/// The volume of the default speakers, through the Core Audio endpoint volume.
public static class SystemVolume
{
    const int Render = 0;
    const int Multimedia = 1;
    static readonly Guid EnumeratorClass = new("BCDE0395-E52F-467C-8E3D-C4579291692E");
    static readonly Guid EndpointVolumeId = new("5CDF2C82-841E-4546-9722-0CF74078229A");
    static Guid context = Guid.Empty;

    /// From 0 to 1, or null when there are no speakers.
    public static double? Volume
    {
        get
        {
            using var endpoint = Open();
            if (endpoint is null || endpoint.Volume.GetMasterVolumeLevelScalar(out var level) < 0)
            {
                return null;
            }

            return level;
        }
    }

    public static bool? Muted
    {
        get
        {
            using var endpoint = Open();
            if (endpoint is null || endpoint.Volume.GetMute(out var muted) < 0)
            {
                return null;
            }

            return muted;
        }
    }

    public static bool SetVolume(double level)
    {
        using var endpoint = Open();
        if (endpoint is null)
        {
            return false;
        }

        var ok = endpoint.Volume.SetMasterVolumeLevelScalar((float)Math.Clamp(level, 0, 1), ref context) >= 0;
        if (ok && level > 0 && endpoint.Volume.GetMute(out var muted) >= 0 && muted)
        {
            endpoint.Volume.SetMute(false, ref context);
        }

        return ok;
    }

    public static bool SetMuted(bool on)
    {
        using var endpoint = Open();
        return endpoint is not null && endpoint.Volume.SetMute(on, ref context) >= 0;
    }

    static Endpoint? Open()
    {
        try
        {
            var type = Type.GetTypeFromCLSID(EnumeratorClass);
            if (type is null || Activator.CreateInstance(type) is not IMMDeviceEnumerator enumerator)
            {
                return null;
            }

            if (enumerator.GetDefaultAudioEndpoint(Render, Multimedia, out var device) < 0 || device is null)
            {
                Marshal.ReleaseComObject(enumerator);
                return null;
            }

            var id = EndpointVolumeId;
            if (device.Activate(ref id, 23, IntPtr.Zero, out var instance) < 0 || instance is not IAudioEndpointVolume volume)
            {
                Marshal.ReleaseComObject(device);
                Marshal.ReleaseComObject(enumerator);
                return null;
            }

            return new Endpoint(enumerator, device, volume);
        }
        catch (Exception)
        {
            return null;
        }
    }

    sealed class Endpoint(IMMDeviceEnumerator enumerator, IMMDevice device, IAudioEndpointVolume volume) : IDisposable
    {
        public IAudioEndpointVolume Volume => volume;

        public void Dispose()
        {
            Marshal.ReleaseComObject(volume);
            Marshal.ReleaseComObject(device);
            Marshal.ReleaseComObject(enumerator);
        }
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }

    [ComImport]
    [Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
    }

    [ComImport]
    [Guid("5CDF2C82-841E-4546-9722-0CF74078229A")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid context);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(uint channel, float level, ref Guid context);
        [PreserveSig] int SetChannelVolumeLevelScalar(uint channel, float level, ref Guid context);
        [PreserveSig] int GetChannelVolumeLevel(uint channel, out float level);
        [PreserveSig] int GetChannelVolumeLevelScalar(uint channel, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid context);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
    }
}
