using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Nexus.DeviceDiscovery;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.Protocol;

namespace Nexus.App;

/// The frame of the window, as on the Mac: six sections in the pane (Devices, Share, Screen, Phone, Media,
/// and Settings at the bottom), My devices under them, the big page title with the section's one device menu at
/// its right, and the section's tabs in a SelectorBar under the title. A section opens on the tab it was left
/// on, and each section keeps its own device between runs.
public sealed partial class MainWindow
{
    static readonly Dictionary<string, string> SectionNames = new()
    {
        ["devices"] = "Devices",
        ["share"] = "Share",
        ["screen"] = "Screen",
        ["phone"] = "Phone",
        ["media"] = "Media",
        ["settings"] = "Settings",
        ["web"] = "Nexus Web",
    };

    private string section = "devices";
    /// The device whose page is open under Devices, or null for the Devices page itself.
    private Guid? openDevice;
    private WindowSections shell = new();
    private string tabsShownFor = "";
    private string dataTabsShown = "";
    private string menuShown = "";
    private string myDevicesShown = "";
    /// Menu items are added and removed after the click that asked for it. Doing it inside the
    /// click, which is what Remove does when a phone leaves the confirmed list, makes WinUI fail fast.
    private bool myDevicesApplyQueued;

    private bool settingsOpen => section == "settings";

    /// What the window shows now: devices, device, settings, or the key of a tab.
    private string mode
    {
        get
        {
            switch (section)
            {
                case "devices":
                    return openDevice is null ? "devices" : "device";
                case "settings":
                    return "settings";
                case "web":
                    return "web";
            }

            return shell.SelectedTab(section) switch
            {
                "data" => shell.SelectedData() ?? "devices",
                { } tab => tab,
                _ => "devices",
            };
        }
    }

    private static string ShellFile => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "window-sections.json");

    private void LoadShell()
    {
        try
        {
            if (File.Exists(ShellFile))
            {
                shell = JsonSerializer.Deserialize<WindowSections>(File.ReadAllText(ShellFile)) ?? new();
            }
        }
        catch (Exception)
        {
            shell = new();
        }

        shell.Tabs ??= new();
        shell.Devices ??= new();
        shell.Hidden ??= new();

        Nav.ItemInvoked += NavInvoked;
        Nav.Expanding += (_, _) => DispatcherQueue.TryEnqueue(SyncNav);
        Nav.Collapsed += (_, _) => DispatcherQueue.TryEnqueue(SyncNav);
        Nav.SelectedItem = DevicesNavItem;
        BuildWindowSectionsSettings();

        BuildPointerSideBox();
        DressRowSwitches();
        // A placeholder is drawn by the box itself; the window walk does not reach it.
        ClipboardSearch.PlaceholderText = L.T("Search history");
    }

    private void SaveShell()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(ShellFile)!);
            File.WriteAllText(ShellFile, JsonSerializer.Serialize(shell));
        }
        catch (Exception)
        {
        }
    }

    /// Opens a visible page, optionally with the device chosen from its card.
    private void Go(string page, Guid? device = null)
    {
        if (page is "devices" or "settings")
        {
            section = page;
        }
        else if (shell.Destination(page) is { } destination)
        {
            section = destination.Section;
            shell.Tabs[section] = destination.Tab.Key;
            if (destination.Tab.Key == "data" && page != "data")
            {
                shell.Data = page;
            }

            if (device is Guid id)
            {
                shell.Devices[section] = id;
            }
        }
        else
        {
            return;
        }

        openDevice = null;
        SaveShell();
        Render();
    }

    private void NavSelected(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (syncingNav || !windowReady || args.SelectedItem is not NavigationViewItem { Tag: string tag })
        {
            return;
        }

        if (tag.StartsWith("dev:", StringComparison.Ordinal) && Guid.TryParse(tag[4..], out var id))
        {
            section = "devices";
            openDevice = id;
        }
        else if (SectionNames.ContainsKey(tag) && shell.ShowsSection(tag))
        {
            section = tag;
            openDevice = null;
        }
        else
        {
            SyncNav();
            return;
        }

        Render();
        if (section == "devices")
        {
            model.Refresh();
        }
    }

    /// A click on the section that is already selected leaves a device's page and goes back to Devices.
    private void NavInvoked(NavigationView sender, NavigationViewItemInvokedEventArgs args)
    {
        if (args.InvokedItemContainer is NavigationViewItem { Tag: "devices" } && openDevice is not null)
        {
            openDevice = null;
            Render();
        }
        else if (args.InvokedItemContainer is NavigationViewItem { Tag: "settings" } && settingsOpen && settingsPage is not null)
        {
            ShowSettingsPage(null);
        }
    }

    private void BackToDevices(object sender, RoutedEventArgs e)
    {
        openDevice = null;
        Render();
    }

    private void SectionTabChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (syncingTabs || !windowReady || sender.SelectedItem is not SelectorBarItem { Tag: string tab }
            || !WindowSections.Layout.ContainsKey(section) || !shell.VisibleTabs(section).Any(item => item.Key == tab))
        {
            return;
        }

        shell.Tabs[section] = tab;
        SaveShell();
        Render();
    }

    private void DataTabChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (syncingTabs || !windowReady || sender.SelectedItem is not SelectorBarItem { Tag: string tab }
            || !shell.VisiblePages("phone", "data").Any(page => page.Key == tab))
        {
            return;
        }

        shell.Data = tab;
        SaveShell();
        Render();
    }

    /// The title, the back link, the tabs, the device menu, the pane's highlight, and My devices.
    private void RenderShell()
    {
        var device = openDevice is Guid open ? model.Devices.FirstOrDefault(item => item.DeviceId == open && item.Trust == TrustState.Trusted) : null;
        if (openDevice is not null && device is null)
        {
            // The device was removed or blocked while its page was open.
            openDevice = null;
        }

        if (!shell.ShowsSection(section))
        {
            section = "devices";
        }

        if (!settingsOpen && settingsPage is not null)
        {
            settingsPage = null;
            SettingsDetail.ChangeView(null, 0, null, true);
        }

        PageTitleText.Text = device?.DeviceName ?? L.T(settingsPage is { } page ? SettingsPages[page].Title : SectionNames[section]);
        BackLink.Visibility = device is null ? Visibility.Collapsed : Visibility.Visible;
        SettingsBackLink.Visibility = settingsOpen && settingsPage is not null ? Visibility.Visible : Visibility.Collapsed;
        ShareNavItem.Visibility = shell.ShowsSection("share") ? Visibility.Visible : Visibility.Collapsed;
        ScreenNavItem.Visibility = shell.ShowsSection("screen") ? Visibility.Visible : Visibility.Collapsed;
        PhoneNavItem.Visibility = shell.ShowsSection("phone") ? Visibility.Visible : Visibility.Collapsed;
        MediaNavItem.Visibility = shell.ShowsSection("media") ? Visibility.Visible : Visibility.Collapsed;
        SyncTabs();
        SyncDeviceMenu();
        SyncMyDevices();
        SyncNav();
    }

    private void SyncTabs()
    {
        var tabs = WindowSections.Layout.ContainsKey(section) ? shell.VisibleTabs(section).ToArray() : [];
        var dataPages = mode is "photos" or "contacts" or "calendar" ? shell.VisiblePages("phone", "data").ToArray() : [];
        syncingTabs = true;
        try
        {
            var tabsKey = string.Join("|", tabs.Select(tab => tab.Key));
            if (tabsKey != tabsShownFor)
            {
                tabsShownFor = tabsKey;
                SectionTabs.Items.Clear();
                foreach (var tab in tabs)
                {
                    SectionTabs.Items.Add(new SelectorBarItem { Text = L.T(tab.Title), Tag = tab.Key });
                }
            }

            var dataKey = string.Join("|", dataPages.Select(page => page.Key));
            if (dataKey != dataTabsShown)
            {
                dataTabsShown = dataKey;
                DataTabs.Items.Clear();
                foreach (var page in dataPages)
                {
                    DataTabs.Items.Add(new SelectorBarItem { Text = L.T(page.Title), Tag = page.Key });
                }
            }

            SyncSelector(SectionTabs, tabs.Length == 0 ? null : shell.SelectedTab(section));
            SyncSelector(DataTabs, dataPages.Length == 0 ? null : shell.SelectedData());
        }
        finally
        {
            syncingTabs = false;
        }
    }

    private static void SyncSelector(SelectorBar selector, string? selected)
    {
        selector.Visibility = selector.Items.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        var item = selector.Items.FirstOrDefault(entry => entry.Tag as string == selected);
        if (item is not null && !ReferenceEquals(selector.SelectedItem, item))
        {
            selector.SelectedItem = item;
        }
    }

    /// The confirmed devices a section works with: every one for Share, the computers for Screen (and the phones on
    /// Display, since a phone can be this PC's display), the phones for Phone, and for Media the phones plus the
    /// computers that announced they can send their own camera, microphone, or sound.
    private IReadOnlyList<NearbyDevice> Candidates(string name) => model.Devices
        .Where(device => device.Trust == TrustState.Trusted && device.DeviceId != model.LocalId)
        .Where(device => name switch
        {
            "screen" => !IsPhone(device.Platform) || mode == "display",
            "phone" => IsPhone(device.Platform),
            "media" => IsPhone(device.Platform)
                || device.Capabilities.Contains(new Capability("camera"))
                || device.Capabilities.Contains(new Capability("microphone"))
                || device.Capabilities.Contains(new Capability(FeatureName.MediaStreaming)),
            _ => true,
        })
        .OrderBy(device => device.DeviceName, StringComparer.CurrentCultureIgnoreCase)
        .ToList();

    private static bool IsPhone(DevicePlatform platform) => platform is DevicePlatform.Ios or DevicePlatform.Android;

    /// The devices a section's menu offers: its confirmed devices that are online right now, and on the Files tab
    /// also the unconfirmed ones nearby that can take files. A device that goes offline leaves the menu.
    private IReadOnlyList<NearbyDevice> Choices(string name)
    {
        var list = Candidates(name).Where(device => device.Online).ToList();
        if (name == "share" && mode == "files")
        {
            list.AddRange(model.Devices
                .Where(device => device.Trust == TrustState.Unknown && device.CanSendFiles && device.DeviceId != model.LocalId)
                .OrderBy(device => device.DeviceName, StringComparer.CurrentCultureIgnoreCase));
        }

        return list;
    }

    /// The device of a section: the one picked in its menu, or, when none was picked or it went offline, the first
    /// one online. The pick is kept, so it comes back when the device is online again.
    private NearbyDevice? Chosen(string name)
    {
        var list = Choices(name);
        if (shell.Devices.TryGetValue(name, out var saved) && list.FirstOrDefault(device => device.DeviceId == saved) is { } kept)
        {
            return kept;
        }

        return list.FirstOrDefault();
    }

    private void SyncDeviceMenu()
    {
        // With nobody online the menu goes away, as on the Mac.
        var list = WindowSections.Layout.ContainsKey(section) && mode is not ("clipboard" or "notifications") ? Choices(section) : Array.Empty<NearbyDevice>();
        DeviceMenu.Visibility = list.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (list.Count == 0)
        {
            return;
        }

        var chosen = Chosen(section);
        DeviceMenuGlyph.Glyph = chosen is null ? "" : PlatformLook.Glyph(chosen.Platform, IsTablet(chosen));
        if (chosen is not null)
        {
            DeviceMenuGlyph.Foreground = GlyphBrush(chosen.Platform);
        }
        DeviceMenuText.Text = chosen?.DeviceName ?? "";
        var key = section + "|" + string.Join("|", list.Select(device => $"{device.DeviceId}{device.DeviceName}{IsTablet(device)}")) + chosen?.DeviceId;
        if (key == menuShown)
        {
            return;
        }

        menuShown = key;
        DeviceMenuFlyout.Items.Clear();
        foreach (var device in list)
        {
            var id = device.DeviceId;
            var item = new ToggleMenuFlyoutItem
            {
                Text = device.DeviceName,
                Icon = new FontIcon { Glyph = PlatformLook.Glyph(device.Platform, IsTablet(device)), Foreground = GlyphBrush(device.Platform) },
                IsChecked = id == chosen?.DeviceId,
            };
            var owner = section;
            item.Click += (_, _) =>
            {
                shell.Devices[owner] = id;
                SaveShell();
                Render();
            };
            DeviceMenuFlyout.Items.Add(item);
        }
    }

    /// My devices under the sections: each confirmed device with its platform, a green dot while it is
    /// online, and its battery at the right. A click opens its page.
    private void SyncMyDevices()
    {
        if (myDevicesApplyQueued || MyDevicesKey(Candidates("share")) == myDevicesShown)
        {
            return;
        }

        myDevicesApplyQueued = true;
        DispatcherQueue.TryEnqueue(ApplyMyDevices);
    }

    private string MyDevicesKey(IReadOnlyList<NearbyDevice> list) =>
        string.Join("|", list.Select(device => $"{device.DeviceId}{device.DeviceName}{IsTablet(device)}{device.Online}{BatteryPercent(device.DeviceId)}"));

    private void ApplyMyDevices()
    {
        myDevicesApplyQueued = false;
        var list = Candidates("share");
        myDevicesShown = MyDevicesKey(list);
        syncingNav = true;
        try
        {
            var items = MyDevicesHeader.MenuItems;
            bool expanded = MyDevicesHeader.IsExpanded;
            if (Nav.SelectedItem is NavigationViewItem selected && items.Contains(selected))
            {
                Nav.SelectedItem = DevicesNavItem;
            }

            items.Clear();
            MyDevicesHeader.Visibility = list.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var device in list)
            {
                items.Add(MyDeviceItem(device));
            }
            MyDevicesHeader.IsExpanded = expanded;
        }
        finally
        {
            syncingNav = false;
        }

        SyncNav();
    }

    private NavigationViewItem MyDeviceItem(NearbyDevice device)
    {
        var name = new TextBlock { Text = device.DeviceName, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(name);
        if (BatteryPercent(device.DeviceId) is int percent)
        {
            var battery = new TextBlock
            {
                Text = $"{percent}%",
                Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(battery, 1);
            row.Children.Add(battery);
        }

        var item = new NavigationViewItem
        {
            Content = row,
            Tag = "dev:" + device.DeviceId,
            Icon = new FontIcon { Glyph = PlatformLook.Glyph(device.Platform, IsTablet(device)), Foreground = GlyphBrush(device.Platform) },
            InfoBadge = device.Online
                ? new InfoBadge { Width = 8, Height = 8, MinWidth = 8, Background = OnlineBrush, Opacity = 1 }
                : null,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, device.Online ? device.DeviceName : L.F("{0} · Offline", device.DeviceName));
        return item;
    }

    /// A platform glyph on the window's own background: in the platform's colour, but a Mac's grey would
    /// disappear on the dark pane, so a Mac keeps the text colour.
    private static Brush GlyphBrush(DevicePlatform platform) => platform == DevicePlatform.Macos
        ? ThemeBrush.Get("TextFillColorPrimaryBrush")
        : PlatformLook.BrushFor(platform);

    static SolidColorBrush? onlineBrush;

    /// The green of the "online" dot, the Mac's and the phones' too.
    static SolidColorBrush OnlineBrush => onlineBrush ??= new SolidColorBrush(Windows.UI.Color.FromArgb(255, 52, 199, 89));

    /// The battery a device last told this PC, or null when it has none or has not told.
    private int? BatteryPercent(Guid id) => model.DetailOf(id) is { Percent: >= 0, State: "charging" or "full" or "unplugged" } detail ? detail.Percent : null;

    /// Keeps the highlighted page in step when the code switches pages, for example on an incoming file.
    private void SyncNav()
    {
        // The highlight follows the items ApplyMyDevices is about to put in the pane.
        if (myDevicesApplyQueued)
        {
            return;
        }

        object? want = section switch
        {
            "devices" when openDevice is Guid id && MyDevicesHeader.IsExpanded =>
                MyDevicesHeader.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(item => item.Tag as string == "dev:" + id) ?? (object)DevicesNavItem,
            "settings" => SettingsNavItem,
            "web" => WebNavItem,
            _ => Nav.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(item => item.Tag as string == section),
        };
        if (want is null || ReferenceEquals(Nav.SelectedItem, want))
        {
            return;
        }

        syncingNav = true;
        Nav.SelectedItem = want;
        syncingNav = false;
    }

    /// One row of a group, as a Windows Settings card.
    private static Border RowCard(UIElement child) => new()
    {
        Child = child,
        Style = RowStyle(),
    };

    static Style? rowStyle;

    private static Style RowStyle()
    {
        if (rowStyle is not null)
        {
            return rowStyle;
        }

        rowStyle = new Style(typeof(Border));
        rowStyle.Setters.Add(new Setter(Border.BackgroundProperty, ThemeBrush.Get("CardBackgroundFillColorDefaultBrush")));
        rowStyle.Setters.Add(new Setter(Border.BorderBrushProperty, ThemeBrush.Get("CardStrokeColorDefaultBrush")));
        rowStyle.Setters.Add(new Setter(Border.BorderThicknessProperty, new Thickness(1)));
        rowStyle.Setters.Add(new Setter(Border.CornerRadiusProperty, new CornerRadius(6)));
        rowStyle.Setters.Add(new Setter(Border.PaddingProperty, new Thickness(16, 12, 16, 12)));
        rowStyle.Setters.Add(new Setter(FrameworkElement.MinHeightProperty, 64d));
        return rowStyle;
    }

    /// A row with a title and a caption on the left and a control on the right.
    private static Border SettingRow(string title, string caption, UIElement? control, string? glyph = null)
    {
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.WrapWholeWords });
        if (caption.Length > 0)
        {
            text.Children.Add(Small(caption));
        }

        var row = new Grid { ColumnSpacing = 16 };
        var column = 0;
        if (glyph is not null)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new FontIcon { Glyph = glyph, FontSize = 20, VerticalAlignment = VerticalAlignment.Center });
            column = 1;
        }

        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(text, column);
        row.Children.Add(text);
        if (control is ToggleSwitch toggle)
        {
            control = Labeled(toggle);
        }

        if (control is FrameworkElement element)
        {
            element.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(element, column + 1);
            row.Children.Add(element);
        }

        return RowCard(row);
    }

    /// A group title over a run of rows.
    private static TextBlock GroupTitle(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
        Margin = new Thickness(2, 18, 0, 6),
    };

    /// A switch for the right of a row. SettingRow puts its On or Off on its left.
    private static ToggleSwitch RowSwitch(string name, bool on)
    {
        var toggle = new ToggleSwitch { IsOn = on, MinWidth = 0 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(toggle, name);
        return toggle;
    }

    /// A row switch flush with the right edge of its card, with On or Off on its left as in Windows Settings.
    /// The switch's own text is cleared: its template keeps room for the longer word on the right.
    private static StackPanel Labeled(ToggleSwitch toggle)
    {
        var state = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        void Show() => state.Text = L.T(toggle.IsOn ? "On" : "Off");
        toggle.OnContent = "";
        toggle.OffContent = "";
        toggle.MinWidth = 0;
        toggle.Margin = new Thickness(0, 0, -8, 0);
        toggle.VerticalAlignment = VerticalAlignment.Center;
        toggle.Toggled += (_, _) => Show();
        toggle.RegisterPropertyChangedCallback(ToggleSwitch.IsEnabledProperty, (_, _) => state.Opacity = toggle.IsEnabled ? 1 : 0.5);
        Show();
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center };
        panel.Children.Add(state);
        panel.Children.Add(toggle);
        return panel;
    }

    /// The switches of the XAML rows keep their On or Off in the TextBlock on their left.
    private void DressRowSwitches()
    {
        foreach (var (toggle, state) in new[]
        {
            (ClipboardEnabled, ClipboardEnabledState), (PointerEnabled, PointerEnabledState), (KeyboardEnabled, KeyboardEnabledState),
            (PhoneNotificationsEnabled, PhoneNotificationsEnabledState), (PhoneToastsEnabled, PhoneToastsEnabledState),
            (PhoneCopyCodes, PhoneCopyCodesState), (StreamMute, StreamMuteState), (AutostartEnabled, AutostartEnabledState),
        })
        {
            // Set here, not in the style: the style's empty texts still left the switch its room on the right.
            toggle.OnContent = "";
            toggle.OffContent = "";
            toggle.MinWidth = 0;
            toggle.Margin = new Thickness(0, 0, -8, 0);
            void Show() => state.Text = L.T(toggle.IsOn ? "On" : "Off");
            toggle.Toggled += (_, _) => Show();
            Show();
        }
    }
}
