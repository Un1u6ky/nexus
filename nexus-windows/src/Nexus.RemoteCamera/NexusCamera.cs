using System.Runtime.InteropServices;

namespace Nexus.RemoteCamera;

static class NexusCamera
{
    const string Lib = "NexusCamera.dll";

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "NexusCamera_Open")]
    public static extern int Open();

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "NexusCamera_Close")]
    public static extern void Close();

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "NexusCamera_Frame")]
    public static extern int Frame(IntPtr data, int rowPitch, int width, int height);
}
