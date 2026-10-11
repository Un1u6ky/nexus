using System.Runtime.InteropServices;

namespace Nexus.SharedPointer;

static class PointerNative
{
    const string Lib = "nexus_ffi";

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_pointer_step")]
    public static extern int Step(
        int remote,
        int x,
        int y,
        int dx,
        int dy,
        int localWidth,
        int localHeight,
        int remoteWidth,
        int remoteHeight,
        int homeRight,
        ref int outKind,
        ref int outRemote,
        ref int outX,
        ref int outY);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_pointer_encode")]
    public static extern int Encode(
        int kind,
        byte[] id,
        int x,
        int y,
        int width,
        int height,
        byte button,
        int down,
        int scroll,
        [In, Out] byte[] output);

    [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_pointer_decode")]
    public static extern int Decode(
        byte[] bytes,
        nuint length,
        out int kind,
        [In, Out] byte[] id,
        out int x,
        out int y,
        out int width,
        out int height,
        out byte button,
        out int down,
        out int scroll);
}
