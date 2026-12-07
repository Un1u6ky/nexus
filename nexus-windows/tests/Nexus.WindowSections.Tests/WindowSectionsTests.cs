using System.Text.Json;
using Xunit;

namespace Nexus.App.Tests;

public sealed class WindowSectionsTests
{
    [Fact]
    public void LoadsExistingPreferencesWithAllPagesVisible()
    {
        const string oldSettings = """
            {
              "Tabs": { "share": "clipboard", "phone": "data" },
              "Devices": { "phone": "dea0549f-1e35-47d7-92f5-eaa2fc67ec6d" },
              "Data": "contacts"
            }
            """;
        var settings = JsonSerializer.Deserialize<WindowSections>(oldSettings)!;

        Assert.Empty(settings.Hidden);
        Assert.Equal("clipboard", settings.SelectedTab("share"));
        Assert.Equal("data", settings.SelectedTab("phone"));
        Assert.Equal("contacts", settings.SelectedData());
        Assert.Equal(Guid.Parse("dea0549f-1e35-47d7-92f5-eaa2fc67ec6d"), settings.Devices["phone"]);
    }

    [Fact]
    public void FallsBackWhenRememberedTabsAreHidden()
    {
        var settings = new WindowSections { Tabs = { ["screen"] = "pointer" }, Data = "calendar" };
        settings.SetPage("pointer", false);
        settings.SetPage("calendar", false);
        settings.SetPage("photos", false);

        Assert.Null(settings.Destination("pointer"));
        Assert.Equal("desktop", settings.SelectedTab("screen"));
        Assert.Equal("contacts", settings.SelectedData());
        Assert.Equal("data", settings.Destination("contacts")?.Tab.Key);

        settings.SetPage("contacts", false);
        Assert.Null(settings.Destination("data"));
        Assert.Null(settings.SelectedData());
    }

    [Fact]
    public void KeepsIndividualChoicesWhenTogglingAnEntireSection()
    {
        var settings = new WindowSections();
        settings.SetPage("camera", false);
        settings.SetSection("phone", false);
        Assert.Null(settings.Destination("microphone"));

        settings = JsonSerializer.Deserialize<WindowSections>(JsonSerializer.Serialize(settings))!;
        Assert.False(settings.ShowsSection("phone"));
        settings.SetSection("phone", true);

        Assert.True(settings.ShowsSection("phone"));
        Assert.Null(settings.Destination("camera"));
        Assert.Equal("media", settings.Destination("microphone")?.Tab.Key);
    }

    [Fact]
    public void RestoresAnEmptySectionAndKeepsDevicesAndSettingsAvailable()
    {
        var settings = new WindowSections();
        foreach (var page in new[] { "files", "clipboard", "handoff", "devices", "settings" })
        {
            settings.SetPage(page, false);
        }

        settings.SetSection("devices", false);
        settings.SetSection("settings", false);

        Assert.False(settings.ShowsSection("share"));
        Assert.True(settings.ShowsSection("devices"));
        Assert.True(settings.ShowsSection("settings"));
        Assert.Null(settings.SelectedTab("share"));

        settings.SetSection("share", true);

        Assert.Equal(new[] { "files", "clipboard", "handoff" }, settings.VisibleTabs("share").Select(tab => tab.Key));
    }
}
