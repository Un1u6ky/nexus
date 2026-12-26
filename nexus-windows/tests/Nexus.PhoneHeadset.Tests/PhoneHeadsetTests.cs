using Nexus.PhoneHeadset;
using Xunit;

namespace Nexus.PhoneHeadset.Tests;

public class PhoneHeadsetTests
{
    static string TempDir()
    {
        var path = Path.Combine(Path.GetTempPath(), "nexus-headset-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        return path;
    }

    [Fact]
    public void SettingsDefaultOffAndRoundTrip()
    {
        var dir = TempDir();
        try
        {
            var file = Path.Combine(dir, "phone-headset.json");
            var first = PhoneHeadsetSettings.Load(file);
            Assert.False(first.Enabled);
            first.Enabled = true;
            first.PhoneId = "bluetooth#dev";
            first.PhoneName = "Phone";
            first.Save(file);

            var second = PhoneHeadsetSettings.Load(file);
            Assert.True(second.Enabled);
            Assert.Equal("bluetooth#dev", second.PhoneId);
            Assert.Equal("Phone", second.PhoneName);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void StateAndErrorLinesRoundTrip()
    {
        var state = new HeadsetState
        {
            Phones = [new HeadsetPhone("id", "Phone")],
            Link = "connected",
            Call = "incoming",
            Caller = "+1 555 0100",
            Audio = true,
            CanHold = true,
        };
        var wire = HeadsetWireFormat.Parse(HeadsetWireFormat.Serialize(HeadsetWire.From(state)));
        Assert.NotNull(wire);
        Assert.Equal("state", wire!.Type);
        Assert.Equal("connected", wire.Link);
        Assert.Equal("incoming", wire.Call);
        Assert.Equal("Phone", wire.Phones[0].Name);
        Assert.True(wire.CanHold);

        var error = HeadsetWireFormat.Parse(HeadsetWireFormat.Serialize(HeadsetWire.From(state, HeadsetErrors.Package)));
        Assert.Equal("error", error!.Type);
        Assert.Equal(HeadsetErrors.Package, error.ErrorCode);
        Assert.Contains("\"type\":\"refresh\"", HeadsetWireFormat.Command("refresh"));
        Assert.Contains("\"muted\":true", HeadsetWireFormat.Command("mute", muted: true));
    }

    [Fact]
    public void ErrorsHaveUserText()
    {
        Assert.Contains("registered", HeadsetErrors.Text(HeadsetErrors.Package));
        Assert.Contains("PhoneLineTransportDevice", HeadsetErrors.Text(HeadsetErrors.Unsupported));
        Assert.Contains("helper", HeadsetErrors.Text(HeadsetErrors.Missing));
    }

    [Fact]
    public void DisabledSettingDoesNotLaunchHelper()
    {
        var dir = TempDir();
        try
        {
            var model = new PhoneHeadsetModel(Path.Combine(dir, "missing.exe"), Path.Combine(dir, "settings.json"));
            model.Start();
            Assert.False(model.Running);
            Assert.Null(model.ErrorCode);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void EnabledSettingReportsMissingHelperHonestly()
    {
        var dir = TempDir();
        try
        {
            var model = new PhoneHeadsetModel(Path.Combine(dir, "missing.exe"), Path.Combine(dir, "settings.json"));
            model.SetEnabled(true);
            Assert.True(model.Enabled);
            Assert.False(model.Running);
            Assert.Equal(HeadsetErrors.Missing, model.ErrorCode);
            Assert.Contains("missing", model.Error);
            model.SetEnabled(false);
            Assert.False(model.Enabled);
            Assert.False(model.Running);
            model.Dispose();
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }
}
