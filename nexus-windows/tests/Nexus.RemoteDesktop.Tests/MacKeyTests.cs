using Xunit;

namespace Nexus.RemoteDesktop.Tests;

public class MacKeyTests
{
    [Fact]
    public void ShiftedDigitAndArrowsHaveWindowsKeys()
    {
        Assert.True(MacKeys.TryMacToVirtualKey(0x12, out var one));
        Assert.Equal(0x31, one);
        Assert.True(MacKeys.TryMacToVirtualKey(0x38, out var shift));
        Assert.Equal(0x10, shift);
        Assert.True(MacKeys.TryMacToVirtualKey(0x36, out var rightCommand));
        Assert.Equal(0x5C, rightCommand);
        Assert.True(MacKeys.TryVirtualKeyToMac(0xA0, out var leftShift));
        Assert.Equal(0x38, leftShift);
        Assert.True(MacKeys.TryVirtualKeyToMac(0x5C, out var fromRightWindows));
        Assert.Equal(0x36, fromRightWindows);
    }

    [Fact]
    public void CommandAndControlTradePlaces()
    {
        Assert.Equal(0x3B, MacKeys.SwapCommandAndControl(0x37));
        Assert.Equal(0x37, MacKeys.SwapCommandAndControl(0x3B));
        Assert.Equal(0x3E, MacKeys.SwapCommandAndControl(0x36));
        Assert.Equal(0x36, MacKeys.SwapCommandAndControl(0x3E));
        Assert.Equal(0x08, MacKeys.SwapCommandAndControl(0x08));
        Assert.Equal(0x37, MacKeys.SwapCommandAndControl(MacKeys.SwapCommandAndControl(0x37)));
        Assert.Equal(MacKeys.Command, MacKeys.SwapCommandAndControl(MacKeys.Control));
        Assert.Equal(MacKeys.Control, MacKeys.SwapCommandAndControl(MacKeys.Command));
        Assert.Equal(
            (byte)(MacKeys.Shift | MacKeys.Control | MacKeys.Caps),
            MacKeys.SwapCommandAndControl((byte)(MacKeys.Shift | MacKeys.Command | MacKeys.Caps)));
    }

    [Fact]
    public void LanguageSwitchIsWinSpaceOrAltShift()
    {
        Assert.True(MacKeys.IsLanguageSwitch(0x20, MacKeys.Command));
        Assert.True(MacKeys.IsLanguageSwitch(0xA0, (byte)(MacKeys.Shift | MacKeys.Option)));
        Assert.True(MacKeys.IsLanguageSwitch(0x12, (byte)(MacKeys.Shift | MacKeys.Option | MacKeys.Caps)));
        Assert.False(MacKeys.IsLanguageSwitch(0x31, MacKeys.Shift));
        Assert.False(MacKeys.IsLanguageSwitch(0x20, (byte)(MacKeys.Command | MacKeys.Shift)));
        Assert.False(MacKeys.IsLanguageSwitch(0x10, MacKeys.Shift));
    }
}
