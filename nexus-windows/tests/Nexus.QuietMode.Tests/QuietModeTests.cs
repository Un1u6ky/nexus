using Nexus.Protocol;
using Xunit;

namespace Nexus.QuietMode.Tests;

public sealed class QuietModeTests
{
    [Fact]
    public void TakesNewerOrEqualChangedState()
    {
        var local = new QuietState(false, 20);
        Assert.False(local.Takes(new QuietState(true, 19)));
        Assert.True(local.Takes(new QuietState(true, 20)));
        Assert.False(new QuietState(true, 20).Takes(local));
        Assert.True(local.Takes(new QuietState(false, 21)));
        Assert.False(local.Takes(new QuietState(false, 20)));
        Assert.Equal(local, FeatureWire.Decode<QuietState>(FeatureWire.Encode(local)));
    }
}
