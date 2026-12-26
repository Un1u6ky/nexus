using Nexus.Pairing;
using Xunit;

namespace Nexus.FileTransfer.Tests;

public class DevicePermissionsTests
{
    [Fact]
    public void EverythingIsOnUntilTurnedOff()
    {
        var permissions = new DevicePermissions();
        var id = Guid.NewGuid();
        foreach (var kind in Enum.GetValues<DevicePermissions.Kind>())
        {
            Assert.True(permissions.Allows(kind, id));
        }

        permissions.Set(DevicePermissions.Kind.Clipboard, id, false);
        Assert.False(permissions.Allows(DevicePermissions.Kind.Clipboard, id));
        Assert.True(permissions.Allows(DevicePermissions.Kind.Remote, id));
        Assert.True(permissions.Allows(DevicePermissions.Kind.Clipboard, Guid.NewGuid()));
        permissions.Set(DevicePermissions.Kind.Clipboard, id, true);
        Assert.True(permissions.Allows(DevicePermissions.Kind.Clipboard, id));
    }

    [Fact]
    public void ForgettingADeviceTurnsEverythingBackOn()
    {
        var permissions = new DevicePermissions();
        var id = Guid.NewGuid();
        permissions.Set(DevicePermissions.Kind.Pointer, id, false);
        permissions.Set(DevicePermissions.Kind.Links, id, false);
        permissions.Forget(id);
        Assert.True(permissions.Allows(DevicePermissions.Kind.Pointer, id));
        Assert.True(permissions.Allows(DevicePermissions.Kind.Links, id));
    }

    [Fact]
    public void OnlyTheTurnedOffDevicesAreStored()
    {
        var permissions = new DevicePermissions();
        var phone = Guid.NewGuid();
        var mac = Guid.NewGuid();
        permissions.Set(DevicePermissions.Kind.Notifications, phone, false);
        permissions.Set(DevicePermissions.Kind.Pointer, mac, false);
        permissions.Set(DevicePermissions.Kind.Remote, phone, false);
        permissions.Set(DevicePermissions.Kind.Remote, phone, true);
        var stored = permissions.Serialize();
        Assert.DoesNotContain("remote", stored);
        var back = DevicePermissions.Parse(stored);
        Assert.False(back.Allows(DevicePermissions.Kind.Notifications, phone));
        Assert.False(back.Allows(DevicePermissions.Kind.Pointer, mac));
        Assert.True(back.Allows(DevicePermissions.Kind.Pointer, phone));
        Assert.True(back.Allows(DevicePermissions.Kind.Remote, phone));
    }

    [Fact]
    public void ABrokenFileLeavesEverythingOn()
    {
        var id = Guid.NewGuid();
        Assert.True(DevicePermissions.Parse("{not json").Allows(DevicePermissions.Kind.Clipboard, id));
        Assert.True(DevicePermissions.Parse("{\"unknown\":[\"x\"]}").Allows(DevicePermissions.Kind.Clipboard, id));
    }

    [Fact]
    public void CallsAndMessagesAreSeparateAndStayOff()
    {
        var phone = Guid.NewGuid();
        var permissions = new DevicePermissions();
        permissions.Set(DevicePermissions.Kind.Calls, phone, false);
        var stored = permissions.Serialize();
        Assert.Contains("\"calls\"", stored);
        Assert.DoesNotContain("\"messages\"", stored);
        var back = DevicePermissions.Parse(stored);
        Assert.False(back.Allows(DevicePermissions.Kind.Calls, phone));
        Assert.True(back.Allows(DevicePermissions.Kind.Messages, phone));

        back.Set(DevicePermissions.Kind.Messages, phone, false);
        var reloaded = DevicePermissions.Parse(back.Serialize());
        Assert.False(reloaded.Allows(DevicePermissions.Kind.Calls, phone));
        Assert.False(reloaded.Allows(DevicePermissions.Kind.Messages, phone));
        Assert.True(reloaded.Allows(DevicePermissions.Kind.Calls, Guid.NewGuid()));

        reloaded.Forget(phone);
        Assert.True(reloaded.Allows(DevicePermissions.Kind.Calls, phone));
        Assert.True(reloaded.Allows(DevicePermissions.Kind.Messages, phone));
    }
}
