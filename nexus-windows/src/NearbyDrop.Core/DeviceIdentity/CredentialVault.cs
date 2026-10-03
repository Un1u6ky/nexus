using System.Runtime.InteropServices;

namespace NearbyDrop.Identity;

internal static class CredentialVault
{
    private const uint Generic = 1;
    private const uint PersistLocalMachine = 2;
    private const uint CryptProtectUiForbidden = 0x1;

    public static void Write(string target, byte[] secret)
    {
        var blob = Marshal.AllocHGlobal(secret.Length);
        try
        {
            Marshal.Copy(secret, 0, blob, secret.Length);
            var credential = new NativeCredential
            {
                Type = Generic,
                TargetName = target,
                CredentialBlobSize = (uint)secret.Length,
                CredentialBlob = blob,
                Persist = PersistLocalMachine,
                UserName = "NearbyDrop",
                Comment = "Nearby Drop device key",
            };
            if (!CredWrite(ref credential, 0))
            {
                throw new InvalidOperationException($"Credential Manager rejected the device key ({Marshal.GetLastWin32Error()})");
            }
        }
        finally
        {
            Marshal.FreeHGlobal(blob);
        }
    }

    public static byte[]? Read(string target)
    {
        if (!CredRead(target, Generic, 0, out var pointer))
        {
            return Marshal.GetLastWin32Error() == 1168 ? null : throw new InvalidOperationException($"Credential Manager could not be read ({Marshal.GetLastWin32Error()})");
        }

        try
        {
            var credential = Marshal.PtrToStructure<NativeCredential>(pointer);
            if (credential.CredentialBlob == IntPtr.Zero || credential.CredentialBlobSize == 0)
            {
                return null;
            }

            var data = new byte[credential.CredentialBlobSize];
            Marshal.Copy(credential.CredentialBlob, data, 0, data.Length);
            return data;
        }
        finally
        {
            CredFree(pointer);
        }
    }

    public static void Delete(string target) => CredDelete(target, Generic, 0);

    public static byte[] Protect(byte[] plaintext)
    {
        var input = default(DataBlob);
        var output = default(DataBlob);
        input.Size = plaintext.Length;
        input.Data = Marshal.AllocHGlobal(plaintext.Length);
        try
        {
            Marshal.Copy(plaintext, 0, input.Data, plaintext.Length);
            if (!CryptProtectData(ref input, "NearbyDrop", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, CryptProtectUiForbidden, ref output))
            {
                throw new InvalidOperationException($"DPAPI could not protect the device key ({Marshal.GetLastWin32Error()})");
            }

            var protectedBytes = new byte[output.Size];
            Marshal.Copy(output.Data, protectedBytes, 0, output.Size);
            return protectedBytes;
        }
        finally
        {
            if (input.Data != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(input.Data);
            }

            if (output.Data != IntPtr.Zero)
            {
                LocalFree(output.Data);
            }
        }
    }

    public static byte[] Unprotect(byte[] ciphertext)
    {
        var input = default(DataBlob);
        var output = default(DataBlob);
        input.Size = ciphertext.Length;
        input.Data = Marshal.AllocHGlobal(ciphertext.Length);
        try
        {
            Marshal.Copy(ciphertext, 0, input.Data, ciphertext.Length);
            if (!CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, CryptProtectUiForbidden, ref output))
            {
                throw new InvalidOperationException($"DPAPI could not read the device key ({Marshal.GetLastWin32Error()})");
            }

            var plain = new byte[output.Size];
            Marshal.Copy(output.Data, plain, 0, output.Size);
            return plain;
        }
        finally
        {
            if (input.Data != IntPtr.Zero)
            {
                Marshal.FreeHGlobal(input.Data);
            }

            if (output.Data != IntPtr.Zero)
            {
                var zeros = new byte[output.Size];
                Marshal.Copy(zeros, 0, output.Data, Math.Min(zeros.Length, output.Size));
                LocalFree(output.Data);
            }
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct NativeCredential
    {
        public uint Flags;
        public uint Type;
        public string? TargetName;
        public string? Comment;
        public long LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string? TargetAlias;
        public string? UserName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DataBlob
    {
        public int Size;
        public IntPtr Data;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredWrite(ref NativeCredential credential, uint flags);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredRead(string target, uint type, uint flags, out IntPtr credential);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredDelete(string target, uint type, uint flags);

    [DllImport("advapi32.dll")]
    private static extern void CredFree(IntPtr credential);

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CryptProtectData(
        ref DataBlob dataIn,
        string description,
        IntPtr optionalEntropy,
        IntPtr reserved,
        IntPtr promptStruct,
        uint flags,
        ref DataBlob dataOut);

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CryptUnprotectData(
        ref DataBlob dataIn,
        IntPtr description,
        IntPtr optionalEntropy,
        IntPtr reserved,
        IntPtr promptStruct,
        uint flags,
        ref DataBlob dataOut);

    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr handle);
}
