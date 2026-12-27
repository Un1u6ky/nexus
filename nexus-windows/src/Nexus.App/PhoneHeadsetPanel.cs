using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Nexus.Localization;
using Nexus.PhoneHeadset;

namespace Nexus.App;

/// <summary>
/// Builds the Phone headset settings panel. The helper is an external exe launched only while the switch is
/// on; its locally installed sparse package supplies the package
/// identity PhoneLineTransportDevice needs. If Windows cannot provide that identity or the APIs, the panel
/// shows the helper's stable error code rather than pretending audio works.
/// </summary>
public static class PhoneHeadsetPanel
{
    public static FrameworkElement Create(PhoneHeadsetModel model, Action openDrivers)
    {
        var root = new StackPanel { Spacing = 8 };
        var enabled = new ToggleSwitch { MinWidth = 0 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(enabled, L.T("Use this computer as phone headset"));
        root.Children.Add(ToggleCard("Use this computer as phone headset",
            "When on, Nexus connects to the chosen paired phone as a Bluetooth hands-free headset through Windows. When off, the helper does not run and calls stay on the phone.",
            enabled));

        var statusDot = new Ellipse { Width = 10, Height = 10, VerticalAlignment = VerticalAlignment.Center };
        var status = new TextBlock
        {
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            TextWrapping = TextWrapping.WrapWholeWords,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var refresh = new Button { Content = L.T("Refresh"), VerticalAlignment = VerticalAlignment.Center };
        refresh.Click += (_, _) => model.Refresh();
        var statusLine = new Grid { ColumnSpacing = 12 };
        statusLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        statusLine.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        statusLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        statusLine.Children.Add(statusDot);
        Grid.SetColumn(status, 1);
        statusLine.Children.Add(status);
        Grid.SetColumn(refresh, 2);
        statusLine.Children.Add(refresh);
        var statusCard = Card(statusLine);
        root.Children.Add(statusCard);

        var pairingNote = Note("Pair your phone with this PC in Bluetooth settings first.");
        root.Children.Add(pairingNote);
        var install = new Button { Content = L.T("Open Drivers and plug-ins"), HorizontalAlignment = HorizontalAlignment.Left };
        install.Click += (_, _) => openDrivers();
        root.Children.Add(install);

        var picker = new ComboBox
        {
            PlaceholderText = L.T("Choose a phone"),
            MinWidth = 260,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(picker, L.T("Phone"));
        var phoneLabel = new TextBlock { Text = L.T("Phone"), VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.WrapWholeWords };
        var phoneLine = new Grid { ColumnSpacing = 16 };
        phoneLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        phoneLine.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        phoneLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        phoneLine.Children.Add(phoneLabel);
        Grid.SetColumn(picker, 2);
        phoneLine.Children.Add(picker);
        var phoneCard = Card(phoneLine);
        root.Children.Add(phoneCard);

        var callCard = new StackPanel { Spacing = 8 };
        var callBorder = Card(callCard);
        callBorder.Visibility = Visibility.Collapsed;
        root.Children.Add(callBorder);

        var errorText = new TextBlock
        {
            Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush"),
            TextWrapping = TextWrapping.WrapWholeWords,
            Visibility = Visibility.Collapsed,
        };
        root.Children.Add(errorText);
        var callPermissions = new Button { Content = L.T("Open Windows phone call permissions"), HorizontalAlignment = HorizontalAlignment.Left };
        callPermissions.Click += async (_, _) =>
            await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-phonecalls"));
        root.Children.Add(callPermissions);

        var showWindow = new ToggleSwitch { MinWidth = 0 };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(showWindow, L.T("Show call window when a call arrives"));
        root.Children.Add(ToggleCard("Show call window when a call arrives", "", showWindow));

        var note = Note("Sound stays on the phone unless call audio is routed to this computer. Closing Nexus returns an active call to the phone.");
        root.Children.Add(note);

        var built = false;
        var shownPhones = "";
        var shownCall = "";
        var syncing = false;

        void Render()
        {
            if (!built)
            {
                built = true;
                enabled.IsOn = model.Enabled;
                showWindow.IsOn = model.ShowCallWindow;
            }

            syncing = true;
            if (enabled.IsOn != model.Enabled)
            {
                enabled.IsOn = model.Enabled;
            }

            if (showWindow.IsOn != model.ShowCallWindow)
            {
                showWindow.IsOn = model.ShowCallWindow;
            }

            status.Text = model.Enabled
                ? L.T(model.State.Link switch
                {
                    "connecting" => "Connecting…",
                    "connected" => "Connected",
                    "failed" => "Connection failed",
                    _ => "Not connected",
                })
                : L.T("Not connected");
            var tone = model.Enabled ? model.State.Link : "idle";
            statusDot.Fill = ThemeBrush.Get(tone switch
            {
                "connected" => "SystemFillColorSuccessBrush",
                "connecting" => "SystemFillColorCautionBrush",
                "failed" => "SystemFillColorCriticalBrush",
                _ => "TextFillColorSecondaryBrush",
            });
            var phones = model.State.Phones;
            statusCard.Visibility = model.Enabled ? Visibility.Visible : Visibility.Collapsed;
            pairingNote.Visibility = model.Enabled && phones.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            install.Visibility = model.Enabled && !model.PackageInstalled ? Visibility.Visible : Visibility.Collapsed;
            phoneCard.Visibility = model.Enabled && phones.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            refresh.Visibility = model.Enabled && model.PackageInstalled ? Visibility.Visible : Visibility.Collapsed;
            picker.IsEnabled = model.Enabled && model.PackageInstalled && model.State.Call == "idle";
            var phoneKey = string.Join("|", phones.Select(phone => $"{phone.Id}\u001f{phone.Name}"));
            if (phoneKey != shownPhones)
            {
                shownPhones = phoneKey;
                picker.Items.Clear();
                foreach (var phone in phones)
                {
                    picker.Items.Add(new ComboBoxItem { Content = phone.Name, Tag = phone.Id });
                }

                selectPhone();
            }
            else
            {
                selectPhone();
            }

            var error = model.Error;
            errorText.Text = error is null ? "" : L.T(error);
            errorText.Visibility = error is null ? Visibility.Collapsed : Visibility.Visible;
            callPermissions.Visibility = model.ErrorCode == HeadsetErrors.Access ? Visibility.Visible : Visibility.Collapsed;

            var state = model.State;
            var callKey = $"{state.Call}|{state.Audio}|{state.Muted}|{state.CanHold}|{state.Caller}|{state.AudioFailed}";
            if (callKey != shownCall)
            {
                shownCall = callKey;
                callBorder.Visibility = state.Call == "idle" && !state.Audio && !state.AudioFailed ? Visibility.Collapsed : Visibility.Visible;
                callCard.Children.Clear();
                if (state.Call != "idle" || state.Audio || state.AudioFailed)
                {
                    var title = new TextBlock
                    {
                        Text = string.IsNullOrEmpty(state.Caller) ? L.T("Unknown caller") : state.Caller,
                        Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
                        TextWrapping = TextWrapping.WrapWholeWords,
                    };
                    callCard.Children.Add(title);
                    var stateText = L.T(state.Call switch
                    {
                        "incoming" => "Incoming call",
                        "outgoing" => "Calling…",
                        "active" => "Call active",
                        "held" => "Call on hold",
                        _ => "No call",
                    });
                    callCard.Children.Add(Small(stateText));
                    callCard.Children.Add(Small(L.T(state.Audio ? "Sound on this computer" : "Sound on the phone")));
                    if (state.AudioFailed || state.Call != "idle" && !state.Audio)
                    {
                        callCard.Children.Add(Small(L.T("Call sound stays on the phone until it is routed to this computer.")));
                    }

                    var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                    if (state.Call == "incoming")
                    {
                        var accept = new Button { Content = L.T("Accept"), Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
                        accept.Click += (_, _) => model.Answer();
                        actions.Children.Add(accept);
                        var decline = new Button { Content = L.T("Decline") };
                        decline.Click += (_, _) => model.Decline();
                        actions.Children.Add(decline);
                    }
                    else if (state.Call != "idle")
                    {
                        var end = new Button { Content = L.T("End") };
                        end.Click += (_, _) => model.End();
                        actions.Children.Add(end);
                        if (state.Audio)
                        {
                            var mute = new Button { Content = L.T(state.Muted ? "Unmute" : "Mute") };
                            mute.Click += (_, _) => model.Mute(!state.Muted);
                            actions.Children.Add(mute);
                        }

                        if (state.CanHold)
                        {
                            var hold = new Button { Content = L.T(state.Call == "held" ? "Resume" : "Hold") };
                            hold.Click += (_, _) => model.Hold();
                            actions.Children.Add(hold);
                        }

                        if (state.Call == "active" && !state.Audio)
                        {
                            var route = new Button { Content = L.T("Use this computer for sound") };
                            route.Click += (_, _) => model.RouteToMac();
                            actions.Children.Add(route);
                        }
                    }

                    if (actions.Children.Count > 0)
                    {
                        callCard.Children.Add(actions);
                    }
                }
            }

            syncing = false;
            UiText.Translate(root);
        }

        void selectPhone()
        {
            var wanted = model.PhoneId;
            var selected = picker.Items.OfType<ComboBoxItem>().FirstOrDefault(item => item.Tag as string == wanted);
            if (!ReferenceEquals(picker.SelectedItem, selected))
            {
                picker.SelectedItem = selected;
            }
        }

        enabled.Toggled += (_, _) =>
        {
            if (!syncing && enabled.IsOn != model.Enabled)
            {
                model.SetEnabled(enabled.IsOn);
            }
        };
        showWindow.Toggled += (_, _) =>
        {
            if (!syncing && showWindow.IsOn != model.ShowCallWindow)
            {
                model.ShowCallWindow = showWindow.IsOn;
            }
        };
        picker.SelectionChanged += (_, _) =>
        {
            if (syncing || picker.SelectedItem is not ComboBoxItem { Tag: string id } item)
            {
                return;
            }

            model.SelectPhone(id, item.Content as string);
        };
        model.Changed += () => Render();
        Render();
        return root;
    }

    static Border Card(UIElement child) => new()
    {
        Style = (Style)Application.Current.Resources["SettingsCard"],
        Child = child,
    };

    static Border ToggleCard(string title, string caption, ToggleSwitch toggle)
    {
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.WrapWholeWords });
        if (caption.Length > 0)
        {
            text.Children.Add(Small(caption));
        }

        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(text);
        toggle.MinWidth = 0;
        toggle.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(toggle, 1);
        row.Children.Add(toggle);
        return Card(row);
    }

    static TextBlock Small(string text = "") => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        TextWrapping = TextWrapping.WrapWholeWords,
    };

    static TextBlock Note(string text) => Small(text);
}
