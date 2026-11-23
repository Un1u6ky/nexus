using Xunit;

namespace Nexus.FileTransfer.Tests;

public class OfferLineTests
{
    [Fact]
    public void AnAnsweredOfferGoesToTheCoreOnce()
    {
        var line = new OfferLine();
        var id = Guid.NewGuid();
        line.Add(id);
        Assert.True(line.Showing(id, () => { }));
        Assert.True(line.Answer(id));
        Assert.False(line.Answer(id));
        Assert.False(line.Holds(id));
    }

    [Fact]
    public void AWithdrawnOfferClosesItsDialogAndIsNotAnswered()
    {
        var line = new OfferLine();
        var id = Guid.NewGuid();
        var closed = 0;
        line.Add(id);
        Assert.True(line.Showing(id, () => closed++));
        Assert.True(line.Withdraw(id));
        Assert.Equal(1, closed);
        Assert.False(line.Answer(id));
        Assert.False(line.Withdraw(id));
    }

    [Fact]
    public void AnOfferWithdrawnWhileItWaitsIsNeverShown()
    {
        var line = new OfferLine();
        var first = Guid.NewGuid();
        var second = Guid.NewGuid();
        line.Add(first);
        line.Add(second);
        Assert.True(line.Showing(first, () => { }));
        Assert.True(line.Withdraw(second));
        Assert.False(line.Showing(second, () => { }));
        Assert.True(line.Answer(first));
    }
}
