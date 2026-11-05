using Nexus.RemoteDesktop;
using Nexus.SharedPointer;
using Xunit;

namespace Nexus.SharedPointer.Tests;

public class PointerTests
{
    [Fact]
    public void CrossingLandsAtTheMiddleOfTheOtherScreen()
    {
        var entered = PointerEdge.Step(new PointerSpot(false, 99, 10), 1, 0, 100, 50, 80, 40);
        var spot = Assert.IsType<PointerCross.Entered>(entered).Spot;
        Assert.Equal(new PointerSpot(true, 0, 20), spot);
    }

    [Fact]
    public void AFastMoveKeepsTheDistancePastTheEdge()
    {
        var entered = PointerEdge.Step(new PointerSpot(false, 99, 10), 5, 0, 100, 50, 80, 40);
        var spot = Assert.IsType<PointerCross.Entered>(entered).Spot;
        Assert.Equal(new PointerSpot(true, 4, 20), spot);
    }

    [Fact]
    public void LeavingTheLeftEdgeAppearsOnTheRightOfTheOtherScreen()
    {
        var entered = PointerEdge.Step(new PointerSpot(false, 0, 10), -1, 0, 100, 50, 80, 40);
        var spot = Assert.IsType<PointerCross.Entered>(entered).Spot;
        Assert.Equal(new PointerSpot(true, 79, 20), spot);
    }

    [Fact]
    public void ComingHomeLandsAtTheMiddleOfTheMainScreen()
    {
        var returned = PointerEdge.Step(new PointerSpot(true, 0, 10), -1, 0, 100, 50, 80, 40);
        var spot = Assert.IsType<PointerCross.Returned>(returned).Spot;
        Assert.Equal(new PointerSpot(false, 99, 25), spot);
    }

    [Fact]
    public void TheFarEdgeHoldsThePointer()
    {
        var heldRight = PointerEdge.Step(new PointerSpot(true, 79, 10), 1, 0, 100, 50, 80, 40);
        var right = Assert.IsType<PointerCross.Remote>(heldRight).Spot;
        Assert.Equal(new PointerSpot(true, 79, 10), right);

        var heldLeft = PointerEdge.Step(new PointerSpot(true, 0, 10), -1, 0, 100, 50, 80, 40, true);
        var left = Assert.IsType<PointerCross.Remote>(heldLeft).Spot;
        Assert.Equal(new PointerSpot(true, 0, 10), left);

        var returned = PointerEdge.Step(new PointerSpot(true, 79, 10), 1, 0, 100, 50, 80, 40, true);
        var home = Assert.IsType<PointerCross.Returned>(returned).Spot;
        Assert.Equal(new PointerSpot(false, 0, 25), home);
    }

    [Fact]
    public void ThePointerStaysOnTheOtherScreenUntilItCrossesBack()
    {
        var held = PointerEdge.Step(new PointerSpot(true, 10, 10), 3, -100, 100, 50, 80, 40);
        var spot = Assert.IsType<PointerCross.Remote>(held).Spot;
        Assert.Equal(new PointerSpot(true, 13, 0), spot);
    }

    [Fact]
    public void CrossingUsesTheMainScreenHeightRatherThanATallerDesktop()
    {
        const int mainHeight = 1440;
        var entered = PointerEdge.Step(new PointerSpot(false, 2559, 1260), 1, 0, 2560, mainHeight, 1920, mainHeight);
        var spot = Assert.IsType<PointerCross.Entered>(entered).Spot;
        Assert.Equal(0, spot.X);
        Assert.Equal(mainHeight / 2, spot.Y);
        Assert.NotEqual(2520 / 2, spot.Y);
    }

    [Fact]
    public void APointerPacketSurvivesTheWire()
    {
        var id = Guid.Parse("00112233-4455-6677-8899-aabbccddeeff");
        var packet = new PointerPacket(PointerKind.Button, id, 4, 9, 80, 40, 1, false, -3);
        Assert.True(PointerPacket.TryDecode(packet.Encode(), out var decoded));
        Assert.Equal(packet, decoded);
    }

    [Fact]
    public void AFoundNeighborWaitsForTheScreenUntilTheHelloArrives()
    {
        Assert.Equal("Mac has shared pointer turned off.", PointerStatus.Text("Mac", false, false));
        Assert.Equal("Mac is on. Waiting for its screen size.", PointerStatus.Text("Mac", true, false));
        Assert.Contains("opposite side of Mac", PointerStatus.Text("Mac", false, true));
    }

    [Fact]
    public void APacketSealedUnderAnotherDeviceIsDropped()
    {
        var owner = Guid.Parse("11111111-1111-1111-1111-111111111111");
        var other = Guid.Parse("22222222-2222-2222-2222-222222222222");
        var ownerKey = new byte[32];
        var otherKey = new byte[32];
        otherKey[0] = 1;
        var move = new PointerPacket(PointerKind.Move, owner, 3, 4, 0, 0, 0, false, 0);
        var secrets = new Dictionary<Guid, byte[]>
        {
            [owner] = ownerKey,
            [other] = otherKey,
        };

        Assert.False(PointerSeal.TryOpen(secrets, PointerSeal.Seal(otherKey, move.Encode()), out _));
        Assert.True(PointerSeal.TryOpen(secrets, PointerSeal.Seal(ownerKey, move.Encode()), out var opened));
        Assert.Equal(move, opened);
    }

    [Fact]
    public void AShortOrForeignPacketIsIgnored()
    {
        Assert.False(PointerPacket.TryDecode(new byte[8], out _));
        var bytes = new PointerPacket(PointerKind.Hello, Guid.NewGuid(), 0, 0, 100, 100, 0, false, 0).Encode();
        bytes[0] = (byte)'X';
        Assert.False(PointerPacket.TryDecode(bytes, out _));
    }

    [Fact]
    public void ACrossingWithAFileSendsOnce()
    {
        var neighbor = Guid.NewGuid();
        Assert.True(PointerDrag.Offer(true, true, new[] { @"C:\note.txt" }, neighbor, out var id));
        Assert.Equal(neighbor, id);
        Assert.False(PointerDrag.Offer(true, true, Array.Empty<string>(), neighbor, out _));
        Assert.False(PointerDrag.Offer(false, true, new[] { @"C:\note.txt" }, neighbor, out _));
    }

    [Fact]
    public void HeldModifiersReachTheOtherComputer()
    {
        var shift = PointerModifiers.Apply(0, 0xA0, true);
        Assert.Equal(1, shift);
        var chord = PointerModifiers.Apply(shift, 0x12, true);
        Assert.Equal(5, chord);
        Assert.True(MacKeys.IsLanguageSwitch(0x12, chord));
        var control = PointerModifiers.Apply(0, 0xA2, true);
        Assert.Equal(2, control);
        Assert.Equal(8, MacKeys.SwapCommandAndControl(control));
        Assert.Equal(1, PointerModifiers.Apply(chord, 0x12, false));
    }

    [Fact]
    public void AMacListFollowsTheWindowsWheel()
    {
        Assert.Equal(-120, PointerWheel.ForMac(120));
        Assert.Equal(120, PointerWheel.ForMac(-120));
        Assert.Equal(short.MinValue, PointerWheel.ForMac(short.MinValue));
    }

    [Fact]
    public void AKeyPacketKeepsTheMacCode()
    {
        var packet = new PointerPacket(PointerKind.Key, Guid.NewGuid(), 0x3F, 0, 0, 0, 0, true, 0);
        Assert.True(PointerPacket.TryDecode(packet.Encode(), out var opened));
        Assert.Equal(packet, opened);
        var unknown = packet.Encode();
        unknown[5] = 8;
        Assert.False(PointerPacket.TryDecode(unknown, out _));
    }

    [Fact]
    public void HeldFilesStartADragAndTheButtonDropsThem()
    {
        var mac = Guid.NewGuid();
        var plan = new PointerDropPlan();
        Assert.Null(plan.Held(mac, 0));
        Assert.Equal(new[] { "/s/a.txt" }, Assert.IsType<PointerDropPlan.Action.Start>(plan.Ready(mac, new[] { "/s/a.txt" }, 10)).Paths);
        Assert.IsType<PointerDropPlan.Action.Drop>(plan.Released(mac));
        Assert.Null(plan.Released(mac));
    }

    [Fact]
    public void GoingBackCancelsTheDrag()
    {
        var mac = Guid.NewGuid();
        var plan = new PointerDropPlan();
        plan.Held(mac, 0);
        plan.Ready(mac, new[] { "/s/a.txt" }, 10);
        Assert.IsType<PointerDropPlan.Action.Cancel>(plan.Left(mac));
    }

    [Fact]
    public void FilesAfterAnEarlyReleaseAreKept()
    {
        var mac = Guid.NewGuid();
        var plan = new PointerDropPlan();
        plan.Held(mac, 0);
        Assert.Null(plan.Released(mac));
        Assert.Equal(new[] { "/s/big.mov" }, Assert.IsType<PointerDropPlan.Action.Save>(plan.Ready(mac, new[] { "/s/big.mov" }, 9000)).Paths);
    }

    [Fact]
    public void AnAbandonedDragDropsNothing()
    {
        var mac = Guid.NewGuid();
        var plan = new PointerDropPlan();
        plan.Held(mac, 0);
        Assert.Null(plan.Left(mac));
        Assert.Null(plan.Ready(mac, new[] { "/s/a.txt" }, 10));
        Assert.Null(plan.Held(mac, 10 + PointerDropPlan.EarlyLimitMs + 1));
    }

    [Fact]
    public void FilesBeforeThePointerWaitForIt()
    {
        var mac = Guid.NewGuid();
        var plan = new PointerDropPlan();
        Assert.Null(plan.Ready(mac, new[] { "/s/a.txt" }, 0));
        Assert.Null(plan.Held(Guid.NewGuid(), 10));
        plan = new PointerDropPlan();
        plan.Ready(mac, new[] { "/s/a.txt" }, 0);
        Assert.IsType<PointerDropPlan.Action.Start>(plan.Held(mac, 100));
    }
}
