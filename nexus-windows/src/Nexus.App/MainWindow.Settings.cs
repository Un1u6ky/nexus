using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Nexus.Localization;

namespace Nexus.App;

public sealed partial class MainWindow
{
    private enum SettingsPage { WindowSections, Remote, Away, Drivers, Debug, About }

    private static readonly Dictionary<SettingsPage, (string Title, string Glyph)> SettingsPages = new()
    {
        [SettingsPage.WindowSections] = ("Sections in the Nexus window", "\uE8A9"),
        [SettingsPage.Remote] = ("Phone remote", "\uE8EA"),
        [SettingsPage.Away] = ("Lock when away", "\uE72E"),
        [SettingsPage.Drivers] = ("Drivers and plug-ins", "\uE950"),
        [SettingsPage.Debug] = ("Debug settings", "\uE90F"),
        [SettingsPage.About] = ("About", "\uE946"),
    };

    private SettingsPage? settingsPage;
    private readonly TextBlock remoteSummary = new();
    private readonly TextBlock awaySummary = new();
    private readonly Dictionary<string, ToggleSwitch> sectionSwitches = new();
    private readonly Dictionary<string, ToggleSwitch> pageSwitches = new();
    private bool syncingWindowSections;
    private static string DirectOnlyFlag => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "direct-only");

    private void DirectOnlyChanged(object sender, RoutedEventArgs e)
    {
        try
        {
            if (DirectOnlySwitch.IsOn)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(DirectOnlyFlag)!);
                File.WriteAllBytes(DirectOnlyFlag, Array.Empty<byte>());
            }
            else
            {
                File.Delete(DirectOnlyFlag);
            }
            DirectOnlyError.Visibility = Visibility.Collapsed;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            DirectOnlySwitch.Toggled -= DirectOnlyChanged;
            DirectOnlySwitch.IsOn = File.Exists(DirectOnlyFlag);
            DirectOnlySwitch.Toggled += DirectOnlyChanged;
            DirectOnlyError.Visibility = Visibility.Visible;
        }
    }

    private void BuildSettingsLinks()
    {
        foreach (var (page, (title, glyph)) in SettingsPages)
        {
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new FontIcon { Glyph = glyph, FontSize = 16, VerticalAlignment = VerticalAlignment.Center });

            var label = new TextBlock { Text = L.T(title), TextWrapping = TextWrapping.WrapWholeWords, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(label, 1);
            row.Children.Add(label);
            var summary = page switch
            {
                SettingsPage.Remote => remoteSummary,
                SettingsPage.Away => awaySummary,
                _ => null,
            };
            if (summary is not null)
            {
                summary.Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush");
                summary.MaxWidth = 120;
                summary.TextTrimming = TextTrimming.CharacterEllipsis;
                summary.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(summary, 2);
                row.Children.Add(summary);
            }

            var chevron = new FontIcon { Glyph = "\uE76C", FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(chevron, 3);
            row.Children.Add(chevron);
            var link = new Button
            {
                Content = row,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                MinHeight = 44,
                Padding = new Thickness(12, 5, 12, 5),
            };
            AutomationProperties.SetName(link, L.T(title));
            link.Click += (_, _) => ShowSettingsPage(page);
            var links = page switch
            {
                SettingsPage.About => SettingsAboutLink,
                SettingsPage.Debug => SettingsDebugLink,
                _ => SettingsLinks,
            };
            links.Children.Add(link);
        }
    }

    private void BuildWindowSectionsSettings()
    {
        SettingsWindowSections.Children.Add(Small(L.T("Devices and Settings are always visible.")));
        foreach (var (sectionKey, tabs) in WindowSections.Layout)
        {
            var title = L.T(SectionNames[sectionKey]);
            var sectionToggle = RowSwitch(title, false);
            sectionSwitches.Add(sectionKey, sectionToggle);
            sectionToggle.Toggled += (_, _) =>
            {
                if (!syncingWindowSections)
                {
                    shell.SetSection(sectionKey, sectionToggle.IsOn);
                    SaveWindowSections();
                }
            };

            var sectionRow = SettingRow(title, "", sectionToggle);
            sectionRow.Margin = new Thickness(0, 8, 0, 0);
            SettingsWindowSections.Children.Add(sectionRow);
            foreach (var tab in tabs)
            {
                if (tab.Pages.Length > 1)
                {
                    var heading = GroupTitle(L.T(tab.Title));
                    heading.Margin = new Thickness(16, 8, 0, 2);
                    SettingsWindowSections.Children.Add(heading);
                }

                foreach (var page in tab.Pages)
                {
                    var label = L.T(page.Title);
                    var pageToggle = RowSwitch(label, false);
                    pageSwitches.Add(page.Key, pageToggle);
                    pageToggle.Toggled += (_, _) =>
                    {
                        if (!syncingWindowSections)
                        {
                            shell.SetPage(page.Key, pageToggle.IsOn);
                            SaveWindowSections();
                        }
                    };
                    var pageRow = SettingRow(label, "", pageToggle);
                    pageRow.Style = (Style)Root.Resources["CompactSettingsRow"];
                    pageRow.Margin = new Thickness(16, 0, 0, 0);
                    SettingsWindowSections.Children.Add(pageRow);
                }
            }
        }

        SyncWindowSectionSwitches();
    }

    private void SaveWindowSections()
    {
        SaveShell();
        devicePageShown = "";
        SyncWindowSectionSwitches();
        Render();
    }

    private void SyncWindowSectionSwitches()
    {
        syncingWindowSections = true;
        try
        {
            foreach (var (sectionKey, tabs) in WindowSections.Layout)
            {
                sectionSwitches[sectionKey].IsOn = shell.ShowsSection(sectionKey);
                var enabled = shell.SectionEnabled(sectionKey);
                foreach (var page in tabs.SelectMany(tab => tab.Pages))
                {
                    var toggle = pageSwitches[page.Key];
                    toggle.IsEnabled = enabled;
                    toggle.IsOn = shell.PageEnabled(page.Key);
                }
            }
        }
        finally
        {
            syncingWindowSections = false;
        }
    }

    private void BackToSettings(object sender, RoutedEventArgs e) =>
        ShowSettingsPage(settingsPage == SettingsPage.Debug ? SettingsPage.About : null);

    private void ShowSettingsPage(SettingsPage? page)
    {
        settingsPage = page;
        SettingsDetail.ChangeView(null, 0, null, true);
        Render();
    }

    private void RenderSettingsPage()
    {
        SettingsBackLinkText.Text = settingsPage == SettingsPage.Debug ? L.T("About") : L.T("Settings");
        AutomationProperties.SetName(SettingsBackLink,
            settingsPage == SettingsPage.Debug ? L.T("About") : L.T("Back to Settings"));
        SettingsOverview.Visibility = Show(null);
        SettingsWindowSections.Visibility = Show(SettingsPage.WindowSections);
        SettingsRemote.Visibility = Show(SettingsPage.Remote);
        SettingsAway.Visibility = Show(SettingsPage.Away);
        SettingsDrivers.Visibility = Show(SettingsPage.Drivers);
        SettingsDebug.Visibility = Show(SettingsPage.Debug);
        SettingsAbout.Visibility = Show(SettingsPage.About);

        Visibility Show(SettingsPage? page) => settingsPage == page ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void EditName(object sender, RoutedEventArgs e)
    {
        var current = model.DeviceName;
        var name = new TextBox { Text = current, Header = L.T("Name of this PC") };
        var dialog = new ContentDialog
        {
            Title = L.T("Edit…"),
            Content = name,
            PrimaryButtonText = L.T("Save name"),
            CloseButtonText = L.T("Cancel"),
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = false,
            XamlRoot = Content.XamlRoot,
        };
        name.TextChanged += (_, _) =>
            dialog.IsPrimaryButtonEnabled = name.Text.Trim() is { Length: > 0 } trimmed && trimmed != current;
        dialog.Opened += (_, _) =>
        {
            name.Focus(FocusState.Programmatic);
            name.SelectAll();
        };
        if (await ShowOneAsync(dialog) == ContentDialogResult.Primary)
        {
            model.Rename(name.Text);
        }
    }
}
