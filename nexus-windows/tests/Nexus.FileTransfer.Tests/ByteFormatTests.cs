using System.Globalization;
using Nexus.Protocol;
using Xunit;

namespace Nexus.FileTransfer.Tests;

public class ByteFormatTests
{
    [Fact]
    public void SizesReadTheSameAsTheOtherAppsInAnyLanguage()
    {
        var before = CultureInfo.CurrentCulture;
        CultureInfo.CurrentCulture = new CultureInfo("ru-RU");
        try
        {
            Assert.Equal("999 B", ByteFormat.Format(999));
            Assert.Equal("1.5 KB", ByteFormat.Format(1_500));
            Assert.Equal("129.0 MB", ByteFormat.Format(129_000_000));
            Assert.Equal("2.50 GB", ByteFormat.Format(2_500_000_000));
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
        }
    }
}
