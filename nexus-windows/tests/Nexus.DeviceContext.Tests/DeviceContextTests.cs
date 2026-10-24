using Nexus.DeviceContext;
using Xunit;

namespace Nexus.DeviceContext.Tests;

public class DeviceContextTests
{
    [Fact]
    public void DeviceDetailsAreSharedWithAnEmptyOrFileOnlyList()
    {
        Assert.True(DeviceFacts.Shares(new[] { "device-context" }));
        Assert.True(DeviceFacts.Shares(Array.Empty<string>()));
        Assert.True(DeviceFacts.Shares(new[] { "file-transfer" }));
        Assert.False(DeviceFacts.Shares(new[] { "file-transfer", "clipboard" }));
        Assert.False(DeviceFacts.Shares(new[] { "clipboard" }));
    }

    [Fact]
    public void SavedDetailsComeBackForTheSameDevice()
    {
        var directory = Path.Combine(Path.GetTempPath(), "nexus-device-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            var id = Guid.NewGuid();
            var saved = new DeviceDetail
            {
                Model = "Windows PC",
                SystemName = "Windows 11",
                Percent = 70,
                State = "unplugged",
                Updated = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000),
            };
            var store = new DeviceDetailStore(directory);
            store.Put(id, saved);
            var loaded = new DeviceDetailStore(directory).Get(id);
            Assert.NotNull(loaded);
            Assert.Equal(saved.Model, loaded!.Model);
            Assert.Equal(saved.SystemName, loaded.SystemName);
            Assert.Equal(saved.Percent, loaded.Percent);
            Assert.Equal(saved.State, loaded.State);
            Assert.Equal(saved.Updated, loaded.Updated);
            Assert.Null(new DeviceDetailStore(directory).Get(Guid.NewGuid()));

            File.WriteAllText(Path.Combine(directory, "device-details.json"), "not json");
            Assert.Null(new DeviceDetailStore(directory).Get(id));
            var missing = Path.Combine(Path.GetTempPath(), "nexus-device-missing-" + Guid.NewGuid().ToString("N"));
            Assert.Null(new DeviceDetailStore(missing).Get(id));
        }
        finally
        {
            Directory.Delete(directory, true);
        }
    }

    [Fact]
    public void ThisPcHasAModelAndASystemName()
    {
        var facts = DeviceFacts.Read();
        Assert.False(string.IsNullOrWhiteSpace(facts.Model));
        Assert.False(string.IsNullOrWhiteSpace(facts.SystemName));
        Assert.Contains(facts.State, new[] { "charging", "full", "unplugged", "none" });
        if (facts.Percent is int level)
        {
            Assert.InRange(level, 0, 100);
        }
    }
}
