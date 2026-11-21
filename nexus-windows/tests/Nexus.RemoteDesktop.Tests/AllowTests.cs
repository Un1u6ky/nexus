using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

/// The viewers this PC let in once (NX-004): only by device id, and never a device that is no longer trusted.
public class AllowTests
{
    [Fact]
    public void ARemovedOrBlockedViewerIsForgotten()
    {
        var file = Path.Combine(Path.GetTempPath(), "nexus-allow-" + Guid.NewGuid().ToString("N") + ".txt");
        try
        {
            var kept = Guid.NewGuid();
            var gone = Guid.NewGuid();
            var allow = new DesktopAllow(file);
            allow.Remember(kept);
            allow.Remember(gone);
            Assert.True(allow.Known(gone));
            allow.KeepOnly(new[] { kept });
            Assert.True(allow.Known(kept));
            Assert.False(allow.Known(gone));
            Assert.False(new DesktopAllow(file).Known(gone), "the file no longer holds it");
            Assert.False(allow.Known(null), "an address alone is not a viewer");
        }
        finally
        {
            File.Delete(file);
        }
    }

    [Fact]
    public void AnOldFileWithAddressesLetsNoAddressIn()
    {
        var file = Path.Combine(Path.GetTempPath(), "nexus-allow-" + Guid.NewGuid().ToString("N") + ".txt");
        try
        {
            var id = Guid.NewGuid();
            File.WriteAllLines(file, new[] { $"id {id:D}", "ip 192.168.1.20" });
            var allow = new DesktopAllow(file);
            Assert.True(allow.Known(id));
            Assert.False(allow.Known(Guid.NewGuid()));
        }
        finally
        {
            File.Delete(file);
        }
    }
}
