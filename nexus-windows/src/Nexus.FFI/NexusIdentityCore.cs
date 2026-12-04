using System.Runtime.InteropServices;

namespace Nexus;

/// Settings › Uninstall Nexus: forgets this PC's device key (DPAPI, inside identity.json) and the trust list through
/// the Rust core, the same way on every system.
public static class NexusIdentityCore
{
    static NexusIdentityCore() => NexusNative.EnsureResolver();

    /// Dispose every NexusClient on `dataDirectory` first. Null on success, otherwise the core's English sentence.
    public static string? Forget(string dataDirectory)
    {
        var result = IdentityNative.Forget(dataDirectory);
        var message = NexusNative.Read(result.message);
        if (result.message != IntPtr.Zero)
        {
            NexusNative.FreeString(result.message);
        }

        return result.status == 0 ? null : (string.IsNullOrEmpty(message) ? "The device key could not be removed." : message);
    }

    static class IdentityNative
    {
        const string Lib = "nexus_ffi";

        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_forget_identity")]
        public static extern NexusNative.Result Forget([MarshalAs(UnmanagedType.LPUTF8Str)] string dataDir);
    }
}
