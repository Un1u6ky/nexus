using Nexus.FindDevice;
using Xunit;

namespace Nexus.FindDevice.Tests;

public class LinuxPresenceTests
{
    [Fact]
    public void OnlyRecognizedShortLinuxRecordsRefreshPresence()
    {
        var seen = Guid.Parse("00112233-4455-6677-8899-aabbccddeeff");
        var peer = Guid.NewGuid();
        var data = Convert.FromHexString("020300112233445566778899AABBCCDDEEFF123400");
        Guid Resolve(Guid id) => id == seen ? peer : id;
        Assert.Equal(peer, LinuxPresence.Resolve(data, Resolve));
        Assert.Null(LinuxPresence.Resolve(data, id => id));
        Assert.Null(LinuxPresence.Resolve(data[..20], Resolve));
        Assert.Null(LinuxPresence.Resolve([.. data, 0], Resolve));
        data[20] = 1;
        Assert.Null(LinuxPresence.Resolve(data, Resolve));
        data[20] = 0;
        data[1] = 4;
        Assert.Null(LinuxPresence.Resolve(data, Resolve));
    }
}
