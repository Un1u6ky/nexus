using System.Text;
using System.Xml.Linq;
using Nexus.RemoteDesktop;
using Nexus.VirtualDisplay;
using Xunit;

public class VirtualDisplayTests
{
    const string Shipped = """
        <?xml version='1.0' encoding='utf-8'?>
        <vdd_settings>
            <monitors>
                <count>1</count>
            </monitors>
            <gpu>
                <friendlyname>default</friendlyname>
            </gpu>
            <global>
                <g_refresh_rate>60</g_refresh_rate>
                <g_refresh_rate>90</g_refresh_rate>
            </global>
            <resolutions>
                <resolution>
                    <width>1920</width>
                    <height>1080</height>
                    <refresh_rate>60</refresh_rate>
                </resolution>
            </resolutions>
        </vdd_settings>
        """;

    static XElement First(string xml) => XDocument.Parse(xml).Root!.Element("resolutions")!.Elements("resolution").First();

    [Theory]
    [InlineData(60)]
    [InlineData(120)]
    public void SettingsPutTheRequestedModeFirst(int rate)
    {
        var xml = VddSettings.WithResolution(Shipped, 2880, 1800, rate);
        var first = First(xml);
        Assert.Equal("2880", first.Element("width")!.Value);
        Assert.Equal("1800", first.Element("height")!.Value);
        Assert.Equal(rate.ToString(), first.Element("refresh_rate")!.Value);
    }

    [Fact]
    public void SettingsKeepTheOtherModesAndTheGpu()
    {
        var root = XDocument.Parse(VddSettings.WithResolution(Shipped, 2560, 1440, 120)).Root!;
        Assert.Equal(2, root.Element("resolutions")!.Elements("resolution").Count());
        Assert.Equal("default", root.Element("gpu")!.Element("friendlyname")!.Value);
        Assert.Equal("1", root.Element("monitors")!.Element("count")!.Value);
    }

    [Fact]
    public void SettingsListBothRefreshRates()
    {
        var root = XDocument.Parse(VddSettings.WithResolution(Shipped, 2560, 1440, 120)).Root!;
        var rates = root.Element("global")!.Elements("g_refresh_rate").Select(item => item.Value).ToList();
        Assert.Contains("60", rates);
        Assert.Contains("120", rates);
        Assert.Equal(rates.Count, rates.Distinct().Count());
    }

    [Fact]
    public void SettingsDoNotRepeatAMode()
    {
        var once = VddSettings.WithResolution(Shipped, 2560, 1440, 120);
        var twice = VddSettings.WithResolution(once, 2560, 1440, 120);
        var modes = XDocument.Parse(twice).Root!.Element("resolutions")!.Elements("resolution").ToList();
        Assert.Equal(2, modes.Count);
        Assert.Equal("2560", modes[0].Element("width")!.Value);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("not xml")]
    [InlineData("<other />")]
    public void SettingsStartOverWhenTheFileIsMissingOrBroken(string? xml)
    {
        var first = First(VddSettings.WithResolution(xml, 1920, 1200, 60));
        Assert.Equal("1920", first.Element("width")!.Value);
        Assert.Equal("1200", first.Element("height")!.Value);
    }

    [Fact]
    public void PipeCommandsAreUtf16()
    {
        Assert.Equal("SETDISPLAYCOUNT 1", VddPipe.SetDisplayCount(1));
        Assert.Equal("SETDISPLAYCOUNT 0", VddPipe.SetDisplayCount(-3));
        Assert.Equal(Encoding.Unicode.GetBytes("PING"), VddPipe.Encode("PING"));
        Assert.Equal(new byte[] { (byte)'P', 0, (byte)'I', 0, (byte)'N', 0, (byte)'G', 0 }, VddPipe.Encode("PING"));
    }

    [Theory]
    [InlineData("Virtual Display Driver", @"ROOT\DISPLAY\0000", "", true)]
    [InlineData("Some Adapter", @"Root\MttVDD", "", true)]
    [InlineData("Some Adapter", "", @"MONITOR\MTT1337\{4d36e96e}", true)]
    [InlineData("NVIDIA GeForce RTX 4070", @"PCI\VEN_10DE", @"MONITOR\DEL4321\{4d36e96e}", false)]
    public void TheDriverMonitorIsRecognised(string name, string id, string monitor, bool expected)
    {
        Assert.Equal(expected, VddMonitor.Matches(name, id, monitor));
    }

    [Theory]
    [InlineData(120, 120, true)]
    [InlineData(119, 120, true)]
    [InlineData(59, 60, true)]
    [InlineData(60, 120, false)]
    [InlineData(1, 120, true)]
    public void RefreshRateIsChecked(int reported, int wanted, bool expected)
    {
        Assert.Equal(expected, VddDriver.RateMatches(reported, wanted));
    }

    [Fact]
    public void TheInstallCommandUsesWingetAndOpensTheSettingsFolder()
    {
        var command = VddDriver.InstallCommand();
        Assert.Contains("winget install --id VirtualDrivers.Virtual-Display-Driver", command);
        Assert.Contains(@"icacls ""C:\VirtualDisplayDriver""", command);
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
