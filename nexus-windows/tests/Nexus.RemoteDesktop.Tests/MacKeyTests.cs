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
