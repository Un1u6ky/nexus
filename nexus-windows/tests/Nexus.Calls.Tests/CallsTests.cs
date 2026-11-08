using Nexus.Calls;
using Nexus.Protocol;
using Xunit;

namespace Nexus.Calls.Tests;

public class CallsTests
{
    [Fact]
    public void TelLinkKeepsItsNumber() => Assert.Equal("+31 20 555", CallDial.Clean("tel:+31%2020%20555"));

    [Fact]
    public void WrittenNumberStaysAsWritten() => Assert.Equal("+1 (555) 010-0199", CallDial.Clean("+1 (555) 010-0199"));

    [Fact]
    public void WordsAreNotANumber() => Assert.Null(CallDial.Clean("call me"));

    [Fact]
    public void QueryIsDropped() => Assert.Equal("112", CallDial.Clean("tel:112?x=1"));

    [Fact]
    public void DialRoundTrips()
    {
        var json = FeatureWire.Encode(new CallDial { Number = "112", Name = "Emergency" });
        var back = FeatureWire.Decode<CallDial>(json);
        Assert.Equal("112", back?.Number);
        Assert.Equal("Emergency", back?.Name);
        Assert.Contains("\"kind\":\"dial\"", json);
    }

    [Fact]
    public void IncomingDialBecomesTelLink() => Assert.Equal("tel:+3120555", CallsModel.TelLink(new CallDial { Number = "+31 20 555" }));

    [Fact]
    public void RecentKeepsThirty()
    {
        var model = new CallsModel();
        for (var index = 0; index < 40; index++)
        {
            model.Dialed(new CallDial { Number = index.ToString() }, "iPhone");
        }

        Assert.Equal(30, model.Recent.Count);
        Assert.Equal("39", model.Recent[0].Number);
    }
}
