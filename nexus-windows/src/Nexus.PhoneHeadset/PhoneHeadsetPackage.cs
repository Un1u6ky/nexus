using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Xml;
using System.Xml.Linq;
using Windows.Management.Deployment;

namespace Nexus.PhoneHeadset;

sealed class PhoneHeadsetPackage
{
    const string Name = "Nexus.PhoneHeadset";
    const string Publisher = "CN=Nexus Phone Headset (this PC)";
    const string Executable = "NexusPhoneHeadset.exe";
    static readonly string InstallFolder = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "phone-headset");

    readonly string bundledFolder;
    readonly Version? version;
    readonly string bundledMsix;

    public PhoneHeadsetPackage(string bundledFolder)
    {
        this.bundledFolder = bundledFolder;
        bundledMsix = Path.Combine(bundledFolder, Name + ".msix");
        try
        {
            XNamespace ns = "http://schemas.microsoft.com/appx/manifest/foundation/windows10";
            var identity = XDocument.Load(Path.Combine(bundledFolder, "AppxManifest.xml")).Root?.Element(ns + "Identity");
            if ((string?)identity?.Attribute("Name") == Name && (string?)identity?.Attribute("Publisher") == Publisher)
            {
                Version.TryParse((string?)identity.Attribute("Version"), out version);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or XmlException)
        {
            Trace.WriteLine(error);
        }
    }

    public string HelperPath => Path.Combine(InstallFolder, Executable);
    public bool CanInstall => version is not null && File.Exists(bundledMsix)
        && File.Exists(Path.Combine(bundledFolder, Executable));

    public bool IsInstalled()
    {
        if (version is null || !File.Exists(HelperPath))
            return false;

        try
        {
            return new PackageManager().FindPackagesForUser("", Name, Publisher).Any(package =>
                string.Equals(package.EffectiveExternalPath, InstallFolder, StringComparison.OrdinalIgnoreCase)
                && new Version(package.Id.Version.Major, package.Id.Version.Minor,
                    package.Id.Version.Build, package.Id.Version.Revision) >= version
                && package.Status.VerifyIsOK());
        }
        catch (Exception error) when (error is COMException or UnauthorizedAccessException)
        {
            Trace.WriteLine(error);
            return false;
        }
    }

    public async Task InstallAsync()
    {
        if (!CanInstall)
            throw new InvalidOperationException("The bundled phone headset package is missing.");

        var signingFolder = Path.Combine(InstallFolder, "packages", version!.ToString());
        var signedMsix = Path.Combine(signingFolder, Name + ".msix");
        var publicCertificate = Path.Combine(signingFolder, Name + ".cer");
        if (!File.Exists(signedMsix) || !File.Exists(publicCertificate) || !CertificateIsTrusted(publicCertificate))
        {
            Directory.CreateDirectory(signingFolder);
            var staging = Directory.CreateTempSubdirectory("nexus-headset-");
            try
            {
                var unsigned = Path.Combine(staging.FullName, Name + ".msix");
                var certificate = Path.Combine(staging.FullName, Name + ".cer");
                File.Copy(bundledMsix, unsigned);
                var publicBytes = HeadsetPackageSigner.Sign(unsigned, Publisher);
                File.WriteAllBytes(certificate, publicBytes);
                File.Move(certificate, publicCertificate, overwrite: true);
                File.Move(unsigned, signedMsix, overwrite: true);
                await TrustCertificateAsync(publicBytes);
            }
            finally
            {
                staging.Delete(recursive: true);
            }
        }

        UpdateHelper();
        var manager = new PackageManager();
        // A new manifest version uses a new signing certificate; remove the old registration first so
        // Windows does not reject the update because the signer changed.
        foreach (var installed in manager.FindPackagesForUser("", Name, Publisher).ToArray())
        {
            var removal = await manager.RemovePackageAsync(installed.Id.FullName);
            if (removal.ExtendedErrorCode is not null)
                throw new InvalidOperationException(removal.ErrorText, removal.ExtendedErrorCode);
        }

        var result = await manager.AddPackageByUriAsync(new Uri(signedMsix), new AddPackageOptions
        {
            ExternalLocationUri = new Uri(InstallFolder),
        });
        if (result.ExtendedErrorCode is not null)
            throw new InvalidOperationException(result.ErrorText, result.ExtendedErrorCode);
    }

    public void UpdateHelper()
    {
        var source = Path.Combine(bundledFolder, Executable);
        var current = new FileInfo(HelperPath);
        var bundled = new FileInfo(source);
        if (current.Exists && (current.Length == bundled.Length && current.LastWriteTimeUtc == bundled.LastWriteTimeUtc))
            return;

        Directory.CreateDirectory(InstallFolder);
        var staged = Path.Combine(InstallFolder, $"{Guid.NewGuid():N}.exe.tmp");
        try
        {
            File.Copy(source, staged);
            File.SetLastWriteTimeUtc(staged, bundled.LastWriteTimeUtc);
            File.Move(staged, HelperPath, overwrite: true);
        }
        finally
        {
            File.Delete(staged);
        }
    }

    static bool CertificateIsTrusted(string path)
    {
        using var certificate = X509CertificateLoader.LoadCertificateFromFile(path);
        if (certificate.Subject != Publisher || certificate.HasPrivateKey)
            return false;

        using var store = new X509Store(StoreName.TrustedPeople, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly);
        return store.Certificates.Find(X509FindType.FindByThumbprint, certificate.Thumbprint, validOnly: false).Count != 0;
    }

    static async Task TrustCertificateAsync(byte[] publicCertificate)
    {
        // Only trust the certificate just created in this process, never one read from a writable path.
        var encoded = Convert.ToBase64String(publicCertificate);
        var script = $$"""
            $ErrorActionPreference = 'Stop'
            $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String('{{encoded}}'))
            $store = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople', 'LocalMachine')
            try {
                $store.Open('ReadWrite')
                $store.Add($cert)
            } finally {
                $store.Dispose()
                $cert.Dispose()
            }
            """;
        var powershell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        using var process = Process.Start(new ProcessStartInfo(powershell)
        {
            Arguments = "-NoProfile -NonInteractive -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(script)), // not UI
            UseShellExecute = true,
            Verb = "runas",
            WindowStyle = ProcessWindowStyle.Hidden,
        }) ?? throw new InvalidOperationException("Could not start the certificate installation.");
        await process.WaitForExitAsync();
        if (process.ExitCode != 0)
            throw new InvalidOperationException($"Certificate installation exited with {process.ExitCode}.");
    }
}
