namespace Nexus.App;

/// The navigation choices and visibility preferences stored in window-sections.json.
internal sealed class WindowSections
{
    internal sealed record Page(string Key, string Title);
    internal sealed record Tab(string Key, string Title, Page[] Pages);

    internal static readonly IReadOnlyDictionary<string, Tab[]> Layout = new Dictionary<string, Tab[]>
    {
        ["share"] = [Single("files", "Files"), Single("clipboard", "Clipboard"), Single("handoff", "Handoff")],
        ["screen"] = [Single("desktop", "Remote desktop"), Single("display", "Display"), Single("pointer", "Pointer")],
        ["phone"] =
        [
            Single("notifications", "Notifications"),
            Single("calls", "Calls & Messages"),
            new("data", "Phone data", [new("photos", "Photos"), new("contacts", "Contacts"), new("calendar", "Calendar")]),
        ],
        ["media"] =
        [
            Single("sound", "Sound"),
            Single("camera", "Camera"),
            Single("microphone", "Microphone"),
        ],
    };

    public Dictionary<string, string> Tabs { get; set; } = new();
    public Dictionary<string, Guid> Devices { get; set; } = new();
    public string Data { get; set; } = "photos";
    public HashSet<string> Hidden { get; set; } = new();

    private static Tab Single(string key, string title) => new(key, title, [new(key, title)]);

    internal bool SectionEnabled(string section) => !Hidden.Contains("section." + section);

    internal bool PageEnabled(string page) => !Hidden.Contains("page." + page);

    internal bool ShowsSection(string section) =>
        !Layout.ContainsKey(section) || VisibleTabs(section).Any();

    internal IEnumerable<Tab> VisibleTabs(string section) =>
        !Layout.TryGetValue(section, out var tabs) || !SectionEnabled(section)
            ? []
            : tabs.Where(tab => tab.Pages.Any(page => PageEnabled(page.Key)));

    internal IEnumerable<Page> VisiblePages(string section, string tab) =>
        VisibleTabs(section).Where(item => item.Key == tab).SelectMany(item => item.Pages).Where(page => PageEnabled(page.Key));

    internal string? SelectedTab(string section)
    {
        var tabs = VisibleTabs(section).ToArray();
        return Tabs.TryGetValue(section, out var kept) && tabs.Any(tab => tab.Key == kept) ? kept : tabs.FirstOrDefault()?.Key;
    }

    internal string? SelectedData()
    {
        var pages = VisiblePages("phone", "data").ToArray();
        return pages.Any(page => page.Key == Data) ? Data : pages.FirstOrDefault()?.Key;
    }

    internal (string Section, Tab Tab)? Destination(string page)
    {
        foreach (var section in Layout.Keys)
        {
            foreach (var tab in VisibleTabs(section))
            {
                if (tab.Key == page || tab.Pages.Any(item => item.Key == page && PageEnabled(page)))
                {
                    return (section, tab);
                }
            }
        }

        return null;
    }

    internal void SetSection(string section, bool visible)
    {
        if (!Layout.TryGetValue(section, out var tabs))
        {
            return;
        }

        SetHidden("section." + section, !visible);
        if (visible && !ShowsSection(section))
        {
            foreach (var page in tabs.SelectMany(tab => tab.Pages))
            {
                SetPage(page.Key, true);
            }
        }
    }

    internal void SetPage(string page, bool visible)
    {
        if (Layout.Values.SelectMany(tabs => tabs).SelectMany(tab => tab.Pages).Any(item => item.Key == page))
        {
            SetHidden("page." + page, !visible);
        }
    }

    private void SetHidden(string key, bool hidden)
    {
        if (hidden)
        {
            Hidden.Add(key);
        }
        else
        {
            Hidden.Remove(key);
        }
    }
}
