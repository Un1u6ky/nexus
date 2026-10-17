using Nexus.RemoteCamera;
using Xunit;

namespace Nexus.RemoteCamera.Tests;

public class AnnexBTests
{
    [Fact]
    public void KeyframeSplitsIntoParameterSetsAndOneSlice()
    {
        var accessUnit = new byte[]
        {
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x01,
            0x00, 0x00, 0x01, 0x68, 0xCE,
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84,
        };
        var nals = AnnexB.Units(accessUnit);
        Assert.Equal(3, nals.Count);
        Assert.Equal(7, AnnexB.Kind(nals[0]));
        Assert.Equal(8, AnnexB.Kind(nals[1]));
        Assert.Equal(5, AnnexB.Kind(nals[2]));
        Assert.Equal(new byte[] { 0x67, 0x42, 0x01 }, nals[0]);
    }

    [Fact]
    public void ZeroAtTheEndOfAUnitStaysInThatUnit()
    {
        var trailingZero = new byte[] { 0x00, 0x00, 0x00, 0x01, 0x67, 0x00, 0x00, 0x00, 0x00, 0x01, 0x68 };
        var kept = AnnexB.Units(trailingZero);
        Assert.Equal(2, kept.Count);
        Assert.Equal(new byte[] { 0x67, 0x00 }, kept[0]);
    }

    [Fact]
    public void ThreeByteStartCodesSeparateTwoSlices()
    {
        var shortCode = new byte[] { 0x00, 0x00, 0x01, 0x41, 0x9A, 0x00, 0x00, 0x01, 0x41, 0x11 };
        var slices = AnnexB.Units(shortCode);
        Assert.Equal(2, slices.Count);
        Assert.Equal(1, AnnexB.Kind(slices[0]));
        Assert.Equal(1, AnnexB.Kind(slices[1]));
    }
}
