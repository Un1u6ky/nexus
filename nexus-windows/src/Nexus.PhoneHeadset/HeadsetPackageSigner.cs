using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace Nexus.PhoneHeadset;

// Use the Windows AppX signing provider. Generic Authenticode signing does not supply the AppX SIP data.
static unsafe class HeadsetPackageSigner
{
    public static byte[] Sign(string package, string publisher)
    {
        using var key = CngKey.Create(CngAlgorithm.Rsa, $"NexusPhoneHeadset-{Guid.NewGuid():N}",
            new CngKeyCreationParameters
            {
                KeyUsage = CngKeyUsages.Signing,
                Parameters = { new CngProperty("Length", BitConverter.GetBytes(3072), CngPropertyOptions.None) },
            });
        try
        {
            using var rsa = new RSACng(key);
            var request = new CertificateRequest(publisher, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
            request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
            request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection { new("1.3.6.1.5.5.7.3.3") }, false));
            using var certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddYears(10));
            SignPackage(package, certificate);
            return certificate.RawData;
        }
        finally
        {
            key.Delete();
        }
    }

    static void SignPackage(string path, X509Certificate2 certificate)
    {
        const uint signerSubjectFile = 1;
        const uint signerCertStore = 2;
        const uint sha256 = 0x800C;
        const uint excludePePageHashes = 0x10;

        fixed (char* fileName = path)
        {
            uint index = 0;
            IntPtr context = IntPtr.Zero;
            var file = new FileInfo { Size = (uint)sizeof(FileInfo), Name = fileName };
            var subject = new SubjectInfo { Size = (uint)sizeof(SubjectInfo), Index = &index, Choice = signerSubjectFile, File = &file };
            // Policy zero includes the signing certificate without requiring a trusted chain during signing.
            var store = new StoreInfo { Size = (uint)sizeof(StoreInfo), Certificate = certificate.Handle };
            var signer = new SignerCert { Size = (uint)sizeof(SignerCert), Choice = signerCertStore, Store = &store };
            var signature = new SignatureInfo { Size = (uint)sizeof(SignatureInfo), Hash = sha256 };
            var parameters = new SignParameters
            {
                Flags = excludePePageHashes,
                Subject = &subject,
                Certificate = &signer,
                Signature = &signature,
                Context = &context,
            };
            var sip = new AppxSipData { Parameters = &parameters };
            try
            {
                Marshal.ThrowExceptionForHR(SignerSignEx3(excludePePageHashes, &subject, &signer, &signature, 0,
                    0, 0, 0, 0, &sip, &context, 0, 0, 0));
            }
            finally
            {
                if (context != IntPtr.Zero)
                    SignerFreeSignerContext(context);
                if (sip.State != IntPtr.Zero)
                    Marshal.Release(sip.State);
                GC.KeepAlive(certificate);
            }
        }
    }

    [DllImport("mssign32.dll", ExactSpelling = true)]
    static extern int SignerSignEx3(uint flags, SubjectInfo* subject, SignerCert* certificate, SignatureInfo* signature,
        nint provider, uint timestampFlags, nint timestampAlgorithm, nint timestampUrl, nint request, AppxSipData* sip,
        IntPtr* context, nint policy, nint callback, nint reserved);

    [DllImport("mssign32.dll", ExactSpelling = true)]
    static extern int SignerFreeSignerContext(IntPtr context);

    [StructLayout(LayoutKind.Sequential)]
    struct FileInfo
    {
        public uint Size;
        public char* Name;
        public IntPtr Handle;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SubjectInfo
    {
        public uint Size;
        public uint* Index;
        public uint Choice;
        public FileInfo* File;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct StoreInfo
    {
        public uint Size;
        public IntPtr Certificate;
        public uint Policy;
        public IntPtr Store;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SignerCert
    {
        public uint Size;
        public uint Choice;
        public StoreInfo* Store;
        public IntPtr Window;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SignatureInfo
    {
        public uint Size;
        public uint Hash;
        public uint AttributeChoice;
        public IntPtr AuthenticodeAttributes;
        public IntPtr Authenticated;
        public IntPtr Unauthenticated;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct SignParameters
    {
        public uint Flags;
        public SubjectInfo* Subject;
        public SignerCert* Certificate;
        public SignatureInfo* Signature;
        public IntPtr Provider;
        public uint TimestampFlags;
        public IntPtr TimestampAlgorithm;
        public IntPtr TimestampUrl;
        public IntPtr Request;
        public IntPtr Callback;
        public IntPtr* Context;
        public IntPtr Policy;
        public IntPtr Reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct AppxSipData
    {
        public SignParameters* Parameters;
        public IntPtr State;
    }
}
