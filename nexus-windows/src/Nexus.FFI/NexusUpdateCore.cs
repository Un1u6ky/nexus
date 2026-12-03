using System.Runtime.InteropServices;

namespace Nexus;

/// Update from Settings › About through the Rust core: the signed latest.json, the version, and the downloaded
/// file's SHA-256. The core does not touch the network; Nexus.AppUpdate downloads.
public static class NexusUpdateCore
{
    static NexusUpdateCore() => NexusNative.EnsureResolver();

    public static string ManifestUrl => NexusNative.Read(UpdateNative.ManifestUrl());
    public static string SignatureUrl => NexusNative.Read(UpdateNative.SignatureUrl());

    /// The offer as JSON (see ffi.md). Throws NexusException with the core's sentence when the list is not signed.
    public static string Check(byte[] manifest, byte[] signature, string currentVersion, string kind)
    {
        var result = UpdateNative.Check(manifest, (nuint)manifest.Length, signature, (nuint)signature.Length, currentVersion, kind, out var json);
        return Take(result, json);
    }

    public static void VerifyFile(byte[] manifest, byte[] signature, string name, string path)
    {
        var result = UpdateNative.VerifyFile(manifest, (nuint)manifest.Length, signature, (nuint)signature.Length, name, path);
        Take(result, IntPtr.Zero);
    }

    static string Take(NexusNative.Result result, IntPtr text)
    {
        var message = NexusNative.Read(result.message);
        var value = NexusNative.Read(text);
        if (result.message != IntPtr.Zero)
        {
            NexusNative.FreeString(result.message);
        }

        if (text != IntPtr.Zero)
        {
            NexusNative.FreeString(text);
        }

        if (result.status != 0)
        {
            throw NexusException.From(result.status, message);
        }

        return value;
    }

    static class UpdateNative
    {
        const string Lib = "nexus_ffi";

        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_update_manifest_url")]
        public static extern IntPtr ManifestUrl();

        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_update_signature_url")]
        public static extern IntPtr SignatureUrl();

        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_update_check")]
        public static extern NexusNative.Result Check(byte[] manifest, nuint manifestLen, byte[] signature, nuint signatureLen, [MarshalAs(UnmanagedType.LPUTF8Str)] string current, [MarshalAs(UnmanagedType.LPUTF8Str)] string kind, out IntPtr json);

        [DllImport(Lib, CallingConvention = CallingConvention.Cdecl, EntryPoint = "nexus_update_verify_file")]
        public static extern NexusNative.Result VerifyFile(byte[] manifest, nuint manifestLen, byte[] signature, nuint signatureLen, [MarshalAs(UnmanagedType.LPUTF8Str)] string name, [MarshalAs(UnmanagedType.LPUTF8Str)] string path);
    }
}
