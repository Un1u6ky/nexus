using Nexus.Protocol;
using Xunit;

namespace Nexus.QuietMode.Tests;

public sealed class QuietModeTests
{
    [Fact]
    public void BluetoothMatchesAppleAndLinux()
    {
        var key = Enumerable.Range(0, 32).Select(i => (byte)i).ToArray();
        var packet = QuietBluetooth.Seal(Guid.Parse("00010203-0405-0607-0809-0a0b0c0d0e0f"),
            new QuietState(true, 1699999999), 1700000000, key, key.AsSpan(0, 12));
        Assert.Equal(new QuietState(true, 1699999999), QuietBluetooth.Open(packet, 1700000060, key));
        Assert.Null(QuietBluetooth.Open(packet, 1700000061, key));
        var modified = packet.ToArray();
        modified[4] ^= 1;
        Assert.Null(QuietBluetooth.Open(modified, 1700000000, key));
        Assert.Equal("4e585131000102030405060708090a0b0c0d0e0f000102030405060708090a0b4702d61ba0b6331b8c41978bb18c2b9d7cd68734f07b5f7c3867e5851d6900b20110aefcafc1129874a47fed88872838ee59608d5ad6a3da3f972a1918e3f5eef03cc67ad3d126611c54aa6eef8f0ee8388ac96276635368fdfd9ecc78f0b98dcbf859e6a441c81a9e1c3e651207b2073538475299a7fbd6f2d6d3", Convert.ToHexStringLower(packet));
    }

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
