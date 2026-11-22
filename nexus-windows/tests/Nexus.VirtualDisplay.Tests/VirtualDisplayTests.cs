using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;
using Nexus.RemoteDesktop;
using Nexus.VirtualDisplay;
using Xunit;

public class VirtualDisplayTests
{
    static string DriverFile(string name, [CallerFilePath] string here = "") =>
        File.ReadAllText(Path.Combine(Path.GetDirectoryName(here)!, "..", "..", "src", "Nexus.VirtualDisplay", "Driver", name));

    static string Header() => DriverFile("NexusDisplayControl.h");

    static uint CtlCode(uint function) => (0x22u << 16) | (function << 2);

    [Fact]
    public void TheIoctlCodesAreTheWindowsCtlCodes()
    {
        Assert.Equal(DisplayDriver.AddCode, CtlCode(0x800));
        Assert.Equal(DisplayDriver.RemoveCode, CtlCode(0x801));
    }

    [Fact]
    public void TheDriverHeaderHasTheSameNumbers()
    {
        var header = Header();
        Assert.Contains($"IOCTL_NEXUS_DISPLAY_ADD 0x{DisplayDriver.AddCode:X8}u", header);
        Assert.Contains($"IOCTL_NEXUS_DISPLAY_REMOVE 0x{DisplayDriver.RemoveCode:X8}u", header);
        Assert.Contains($"NEXUS_DISPLAY_VERSION {DisplayDriver.Version}u", header);
        Assert.Contains("{" + DisplayDriver.Interface.ToString().ToUpperInvariant() + "}", header);

        // DEFINE_GUID spells the same GUID as numbers.
        var bytes = DisplayDriver.Interface.ToByteArray();
        var match = Regex.Match(header, @"DEFINE_GUID\(GUID_NEXUS_DISPLAY_INTERFACE, 0x([0-9a-f]+), 0x([0-9a-f]+), 0x([0-9a-f]+)((?:, 0x[0-9a-f]+){8})\)");
        Assert.True(match.Success);
        Assert.Equal(BitConverter.ToUInt32(bytes, 0), Convert.ToUInt32(match.Groups[1].Value, 16));
        Assert.Equal(BitConverter.ToUInt16(bytes, 4), Convert.ToUInt16(match.Groups[2].Value, 16));
        Assert.Equal(BitConverter.ToUInt16(bytes, 6), Convert.ToUInt16(match.Groups[3].Value, 16));
        var tail = match.Groups[4].Value.Split(", 0x", StringSplitOptions.RemoveEmptyEntries).Select(text => Convert.ToByte(text.Trim(',', ' '), 16));
        Assert.Equal(bytes[8..], tail.ToArray());
    }

    [Fact]
    public void TheModeIsFourLittleEndianNumbers()
    {
        var bytes = DisplayDriver.Encode(2880, 1800, 120);
        Assert.Equal(16, bytes.Length);
        Assert.Equal(1u, BitConverter.ToUInt32(bytes, 0));
        Assert.Equal(2880u, BitConverter.ToUInt32(bytes, 4));
        Assert.Equal(1800u, BitConverter.ToUInt32(bytes, 8));
        Assert.Equal(120u, BitConverter.ToUInt32(bytes, 12));
        Assert.Equal(new byte[] { 0x40, 0x0B, 0, 0 }, bytes[4..8]);
    }

    [Theory]
    [InlineData("DriverVer=11/08/2026,1.0.1.0", "1.0.1.0")]
    [InlineData("DriverVer = 11/08/2026, 2.3.4.5 ; comment", "2.3.4.5")]
    [InlineData("Signature=\"$Windows NT$\"", null)]
    public void TheInfVersionIsRead(string line, string? expected)
    {
        var version = DisplayDriver.InfVersion("[Version]\r\n" + line + "\r\n");
        Assert.Equal(expected, version?.ToString());
    }

    [Fact]
    public void TheShippedInfHasAVersion()
    {
        Assert.True(DisplayDriver.InfVersion(DriverFile("NexusDisplay.inf")) >= new Version(1, 0, 1, 0));
    }

    [Fact]
    public void SetupMakesTheCatalogTheInfNames()
    {
        Assert.Contains("CatalogFile=NexusDisplay.cat", DriverFile("NexusDisplay.inf"));
        var setup = DriverFile("NexusDisplaySetup.cpp");
        Assert.Contains("Name=NexusDisplay.cat", setup);
        Assert.Contains("<hash>NexusDisplay.inf=NexusDisplay.inf", setup);
        Assert.Contains("<hash>NexusDisplay.dll=NexusDisplay.dll", setup);
    }

    [Fact]
    public void TheReleaseCarriesNoCertificateOrCatalog()
    {
        var app = DriverFile(Path.Combine("..", "..", "Nexus.App", "Nexus.App.csproj"));
        var includes = Regex.Matches(app, @"<_NexusDisplay\w+ Include=""([^""]*)""");
        Assert.Equal(2, includes.Count);
        foreach (Match include in includes)
        {
            Assert.DoesNotContain(".cer", include.Groups[1].Value);
            Assert.DoesNotContain(".cat", include.Groups[1].Value);
        }

        var script = DriverFile(Path.Combine("..", "..", "..", "Scripts", "build-display-driver.ps1"));
        Assert.DoesNotContain("New-SelfSignedCertificate", script);
        Assert.DoesNotContain("signtool", script);
    }

    [Fact]
    public void SetupGetsTheQuotedPackageFolder()
    {
        Assert.Equal(@"install ""C:\Program Files\Nexus\NexusDisplay""", DisplayDriver.InstallArguments(@"C:\Program Files\Nexus\NexusDisplay\"));
    }

    [Theory]
    [InlineData("Nexus Display Adapter", @"ROOT\DISPLAY\0000", "", true)]
    [InlineData("Some Adapter", @"Root\NexusDisplay", "", true)]
    [InlineData("Some Adapter", "", @"MONITOR\NXS0001\{4d36e96e}", true)]
    [InlineData("Virtual Display Driver", @"Root\MttVDD", @"MONITOR\MTT1337\{4d36e96e}", false)]
    [InlineData("NVIDIA GeForce RTX 4070", @"PCI\VEN_10DE", @"MONITOR\DEL4321\{4d36e96e}", false)]
    public void TheDriverMonitorIsRecognised(string name, string id, string monitor, bool expected)
    {
        Assert.Equal(expected, DisplayMonitor.Matches(name, id, monitor));
    }

    [Theory]
    [InlineData(120, 120, true)]
    [InlineData(119, 120, true)]
    [InlineData(59, 60, true)]
    [InlineData(60, 120, false)]
    [InlineData(1, 120, true)]
    public void RefreshRateIsChecked(int reported, int wanted, bool expected)
    {
        Assert.Equal(expected, DisplayDriver.RateMatches(reported, wanted));
    }

    [Theory]
    [InlineData(2560, 1440, 2560, 1440)]
    [InlineData(5120, 2880, 3840, 2160)]
    [InlineData(1365, 767, 1364, 766)]
    [InlineData(0, 0, 1920, 1080)]
    public void TheScreenIsFittedForTheEncoder(int width, int height, int fittedWidth, int fittedHeight)
    {
        Assert.Equal((fittedWidth, fittedHeight), DisplaySize.Fit(width, height));
    }

    [Fact]
    public void TheHelloCarriesTheFlagAndTheSize()
    {
        var hello = new DesktopPacket { Kind = DesktopPacketKind.Hello, Flags = DesktopPacket.VirtualDisplayFlag, Width = 2880, Height = 1800, Payload = new byte[101] };
        var parsed = DesktopPacket.Decode(hello.Encode());
        Assert.NotNull(parsed);
        Assert.NotEqual(0, parsed!.Flags & DesktopPacket.VirtualDisplayFlag);
        Assert.Equal(2880, parsed.Width);
        Assert.Equal(1800, parsed.Height);
    }

    [Fact]
    public void OnlyDisplayOffersAreListedWithTheirMode()
    {
        var id = Guid.NewGuid();
        var peers = DesktopTarget.Visible(
            new[] { new DesktopPeer { Id = id, Name = "Mac", Host = "192.168.1.5", Port = 47623, Mode = "display" } },
            new[] { new DesktopComputer { Id = id, Name = "MacBook", Host = "192.168.1.5", Online = true, Phone = false } });
        Assert.Equal("display", Assert.Single(peers).Mode);
    }
}
