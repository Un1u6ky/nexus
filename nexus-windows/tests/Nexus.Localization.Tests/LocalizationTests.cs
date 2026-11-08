using System.Globalization;
using Nexus.Localization;
using Xunit;

namespace Nexus.Localization.Tests;

public class LocalizationTests
{
    static readonly L.Table Table = L.Table.Load(new Dictionary<string, string>
    {
        ["Online"] = "В сети",
        ["Send to {0}"] = "Отправить на {0}",
        ["{0} of {1}"] = "{0} из {1}",
        ["Playing the sound of {0}"] = "Играет звук {0}",
    });

    [Fact]
    public void ExactTextIsTranslated() => Assert.Equal("В сети", Table.Translate("Online"));

    [Fact]
    public void ValuesStayInTheirPlace()
    {
        Assert.Equal("Отправить на Anna's iPhone", Table.Translate("Send to Anna's iPhone"));
        Assert.Equal("3 из 10", Table.Translate("3 of 10"));
        Assert.Equal("Играет звук iPhone", Table.Translate("Playing the sound of iPhone"));
    }

    [Fact]
    public void PartsOfALineAreTranslatedOneByOne() => Assert.Equal("Mac · В сети", Table.Translate("Mac · Online"));

    [Fact]
    public void UnknownTextStays() => Assert.Equal("Nexus", Table.Translate("Nexus"));

    [Fact]
    public void SystemFollowsTheWindowsLanguage()
    {
        Assert.Equal(L.Russian, L.Resolve(L.System, new CultureInfo("ru-RU")));
        Assert.Equal(L.English, L.Resolve(L.System, new CultureInfo("nl-NL")));
        Assert.Equal(L.English, L.Resolve(L.English, new CultureInfo("ru-RU")));
    }
}
