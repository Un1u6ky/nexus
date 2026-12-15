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
        // The camera, microphone, and sound left Phone for Media: hiding Phone no longer hides them.
        Assert.Equal("microphone", settings.Destination("microphone")?.Tab.Key);
        Assert.Equal("media", settings.Destination("microphone")?.Section);

        settings = JsonSerializer.Deserialize<WindowSections>(JsonSerializer.Serialize(settings))!;
        Assert.False(settings.ShowsSection("phone"));
        settings.SetSection("phone", true);
        settings.SetSection("media", false);

        Assert.False(settings.ShowsSection("media"));
        Assert.Null(settings.Destination("microphone"));
        Assert.Null(settings.Destination("camera"));

        settings.SetSection("media", true);

        Assert.True(settings.ShowsSection("media"));
        Assert.True(settings.ShowsSection("phone"));
        Assert.Null(settings.Destination("camera"));
        Assert.Equal("microphone", settings.Destination("microphone")?.Tab.Key);
    }

    [Fact]
    public void MediaTabsAreSoundCameraMicrophone()
    {
        var settings = new WindowSections();

        Assert.Equal(new[] { "sound", "camera", "microphone" }, settings.VisibleTabs("media").Select(tab => tab.Key));
        Assert.Equal(new[] { "Sound", "Camera", "Microphone" }, settings.VisibleTabs("media").Select(tab => tab.Title));
        Assert.Equal(new[] { "notifications", "calls", "data" }, settings.VisibleTabs("phone").Select(tab => tab.Key));

        settings.SetPage("camera", false);
        Assert.Equal(new[] { "sound", "microphone" }, settings.VisibleTabs("media").Select(tab => tab.Key));
        Assert.Null(settings.Destination("camera"));
        Assert.NotNull(settings.Destination("microphone"));

        settings.SetPage("sound", false);
        settings.SetPage("microphone", false);
        Assert.False(settings.ShowsSection("media"));

        settings.SetSection("media", true);
        Assert.Equal(new[] { "sound", "camera", "microphone" }, settings.VisibleTabs("media").Select(tab => tab.Key));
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
