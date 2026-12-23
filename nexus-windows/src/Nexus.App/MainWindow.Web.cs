using System.Text;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Nexus.Localization;
using Nexus.Web;
using Windows.ApplicationModel.DataTransfer;

namespace Nexus.App;

/// Nexus Web: switches the local server on and off, shows the addresses, the one-time pairing
/// code and QR, and lists the paired browsers with their permissions.
public sealed partial class MainWindow
{
    private readonly WebModel web = new();
    private WebRuntime? webRuntime;
    private DispatcherQueueTimer? webTimer;
    private TextBlock? webCodeNote;
    private string webShown = "";
    private bool syncingWeb;

    private void LoadWeb()
    {
        web.Changed += () => DispatcherQueue.TryEnqueue(RenderWebSettings);
        webTimer = DispatcherQueue.CreateTimer();
        webTimer.Interval = TimeSpan.FromSeconds(1);
        webTimer.Tick += (_, _) =>
        {
            if (!web.IsOn)
            {
                return;
            }
            web.Refresh();
            if (section == "web")
            {
                UpdateWebCodeNote();
            }
        };
        webTimer.Start();
    }

    private void StartWeb()
    {
        if (!model.IsRunning)
        {
            return;
        }
        web.Attach(model);
        web.Autostart();
    }

    private void StopWeb() => web.Attach(null);

    private string WebSignature()
    {
        var status = web.Status;
        var signature = new StringBuilder();
        signature.Append(L.Language).Append('|').Append(status.Enabled).Append('|').Append(web.Busy).Append('|').Append(web.Error)
            .Append('|').Append(status.Url).Append('|').Append(status.BootstrapUrl).Append('|').Append(status.PairingCode)
            .Append('|').Append(status.CertificateFingerprint).Append('|').Append(status.QrMatrix.Length);
        if (web.Activity is { } activity)
        {
            signature.Append('|').Append(activity.Screen).Append(activity.ScreenFps).Append(activity.ScreenFrames).Append(activity.ScreenDropped)
                .Append(activity.Input).Append(activity.InputDropped).Append(activity.Camera).Append(activity.Microphone)
                .Append(activity.Sound).Append(activity.MediaAudioBlocks).Append(activity.MediaVideoFrames).Append(activity.MediaVideoDropped);
        }
        foreach (var browser in status.Browsers)
        {
            signature.Append('|').Append(browser.DeviceId).Append(':').Append(browser.Name).Append(':').Append(browser.Connected)
                .Append(':').Append(browser.ActiveSessions);
            foreach (var permission in WebPermissionsExtensions.All)
            {
                signature.Append(permission.Allows(browser.Permissions) ? '1' : '0');
            }
        }
        return signature.ToString();
    }

    private void RenderWebSettings()
    {
        if (section != "web")
        {
            return;
        }

        var signature = WebSignature();
        if (signature == webShown)
        {
            UpdateWebCodeNote();
            return;
        }
        webShown = signature;
        webCodeNote = null;
        WebPanel.Children.Clear();

        var status = web.Status;
        var allowTitle = L.T("Allow web browsers on this network");
        syncingWeb = true;
        var allow = RowSwitch(allowTitle, status.Enabled);
        allow.IsEnabled = !web.Busy;
        syncingWeb = false;
        allow.Toggled += (_, _) =>
        {
            if (!syncingWeb)
            {
                web.SetEnabled(allow.IsOn);
            }
        };
        WebPanel.Children.Add(ToggleCard(allowTitle,
            L.T("Nexus Web is off by default. A browser pairs with a one-time code and receives only the permissions you grant below. No account, cloud, or internet connection is used."),
            allow));
        if (web.Error.Length > 0)
        {
            WebPanel.Children.Add(new TextBlock
            {
                Text = L.T(web.Error),
                Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush"),
                TextWrapping = TextWrapping.WrapWholeWords,
                Margin = new Thickness(2, 4, 2, 0),
            });
        }
        if (!status.Enabled)
        {
            return;
        }

        WebPanel.Children.Add(GroupTitle(L.T("Connect a browser")));
        WebPanel.Children.Add(SettingRow(L.T("Address"), "", AddressControl(status.Url), "\uE774"));
        WebPanel.Children.Add(SettingRow(L.T("Setup address"), "", AddressControl(status.BootstrapUrl), "\uE774"));

        var code = new TextBlock
        {
            Text = status.PairingCode,
            FontSize = 20,
            VerticalAlignment = VerticalAlignment.Center,
            IsTextSelectionEnabled = true,
        };
        var newCode = new Button { Content = L.T("New code"), VerticalAlignment = VerticalAlignment.Center };
        newCode.Click += (_, _) => web.RotateCode();
        var codeRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center };
        codeRow.Children.Add(code);
        codeRow.Children.Add(newCode);
        var codeCard = SettingRow(L.T("Pairing code"), "", codeRow, "\uE8D7");
        WebPanel.Children.Add(codeCard);
        webCodeNote = Small();
        webCodeNote.Margin = new Thickness(4, 0, 0, 4);
        WebPanel.Children.Add(webCodeNote);
        UpdateWebCodeNote();

        if (status.QrMatrix.Length > 0)
        {
            var qr = WebQrCanvas(status.QrMatrix);
            var notes = new StackPanel { Spacing = 6, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 420 };
            notes.Children.Add(new TextBlock { Text = L.T("Scan with a phone or another computer on this network."), TextWrapping = TextWrapping.WrapWholeWords });
            notes.Children.Add(Small(L.T("Open the setup address once to install this computer's certificate, then open the HTTPS address and enter the pairing code.")));
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 18, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(new Border
            {
                Background = new SolidColorBrush(Microsoft.UI.Colors.White),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(0),
                Child = qr,
            });
            row.Children.Add(notes);
            WebPanel.Children.Add(Box(row));
        }

        var fingerprint = new TextBlock
        {
            Text = status.CertificateFingerprint,
            FontFamily = new FontFamily("Consolas"),
            FontSize = 12,
            IsTextSelectionEnabled = true,
            TextWrapping = TextWrapping.WrapWholeWords,
        };
        WebPanel.Children.Add(new Expander
        {
            Header = L.T("Certificate fingerprint"),
            Content = fingerprint,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(0, 4, 0, 0),
        });

        if (status.Activity is { } current && (current.Screen || current.Input || current.Camera || current.Microphone || current.Sound))
        {
            WebPanel.Children.Add(GroupTitle(L.T("Browser activity")));
            var activity = new StackPanel { Spacing = 6 };
            if (current.Screen)
            {
                activity.Children.Add(Small(L.F("Screen: {0} fps", current.ScreenFps)));
            }
            if (current.Input)
            {
                activity.Children.Add(Small(L.T("Remote control: on")));
            }
            if (current.Camera)
            {
                activity.Children.Add(Small(L.T("Camera") + " · " + L.T("In use by a browser")));
            }
            if (current.Microphone)
            {
                activity.Children.Add(Small(L.T("Microphone") + " · " + L.T("In use by a browser")));
            }
            if (current.Sound)
            {
                activity.Children.Add(Small(L.T("Computer sound") + " · " + L.T("Playing in a browser")));
            }
            if (current.Camera || current.Microphone || current.Sound)
            {
                var stop = new Button { Content = L.T("Stop"), HorizontalAlignment = HorizontalAlignment.Left };
                stop.Click += (_, _) => web.StopBrowserMedia();
                activity.Children.Add(stop);
            }
            WebPanel.Children.Add(Box(activity));
        }

        WebPanel.Children.Add(GroupTitle(L.T("Paired browsers")));
        if (status.Browsers.Length == 0)
        {
            WebPanel.Children.Add(Small(L.T("No browsers are paired yet. Turn Nexus Web on and enter the pairing code in a browser.")));
        }
        else
        {
            foreach (var browser in status.Browsers)
            {
                WebPanel.Children.Add(BrowserCard(browser));
            }
        }
    }

    private UIElement AddressControl(string address)
    {
        var text = new TextBlock
        {
            Text = address,
            VerticalAlignment = VerticalAlignment.Center,
            IsTextSelectionEnabled = true,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = 260,
        };
        var copy = new Button { Content = L.T("Copy"), VerticalAlignment = VerticalAlignment.Center };
        copy.Click += (_, _) =>
        {
            var package = new DataPackage();
            package.SetText(address);
            Clipboard.SetContent(package);
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(text);
        row.Children.Add(copy);
        return row;
    }

    private static Canvas WebQrCanvas(string[] matrix)
    {
        const double module = 5;
        const int quiet = 4;
        var count = matrix.Length;
        var side = (count + quiet * 2) * module;
        var canvas = new Canvas
        {
            Width = side,
            Height = side,
            Background = new SolidColorBrush(Microsoft.UI.Colors.White),
        };
        var dark = new SolidColorBrush(Microsoft.UI.Colors.Black);
        for (var y = 0; y < count; y++)
        {
            var line = matrix[y];
            for (var x = 0; x < line.Length; x++)
            {
                if (line[x] != '1')
                {
                    continue;
                }
                var cell = new Rectangle { Width = module, Height = module, Fill = dark };
                Canvas.SetLeft(cell, (x + quiet) * module);
                Canvas.SetTop(cell, (y + quiet) * module);
                canvas.Children.Add(cell);
            }
        }
        AutomationProperties.SetName(canvas, L.T("QR code for the setup address"));
        return canvas;
    }

    private void UpdateWebCodeNote()
    {
        if (webCodeNote is null)
        {
            return;
        }
        var remaining = Math.Max(0, (long)web.Status.PairingCodeExpiresUnix - DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        webCodeNote.Text = remaining == 0
            ? L.T("The pairing code is being renewed.")
            : L.F("The code expires in {0} and can be used once.", $"{remaining / 60}:{remaining % 60:00}");
    }

    private Border BrowserCard(WebBrowser browser)
    {
        var content = new StackPanel { Spacing = 10 };
        var header = new Grid { ColumnSpacing = 12 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var dot = new Ellipse
        {
            Width = 9,
            Height = 9,
            VerticalAlignment = VerticalAlignment.Center,
            Fill = browser.Connected
                ? ThemeBrush.Get("SystemFillColorSuccessBrush")
                : ThemeBrush.Get("TextFillColorTertiaryBrush"),
        };
        header.Children.Add(dot);
        var title = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        title.Children.Add(new TextBlock { Text = browser.Name, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords });
        title.Children.Add(Small(L.T(browser.Connected ? "Connected" : "Disconnected")));
        Grid.SetColumn(title, 1);
        header.Children.Add(title);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (browser.ActiveSessions > 0)
        {
            var disconnect = new Button { Content = L.T("Disconnect") };
            disconnect.Click += (_, _) => web.Disconnect(browser.DeviceId);
            actions.Children.Add(disconnect);
        }
        var revoke = new Button { Content = L.T("Revoke"), Foreground = ThemeBrush.Get("SystemFillColorCriticalBrush") };
        revoke.Click += async (_, _) => await ConfirmRevokeWeb(browser);
        actions.Children.Add(revoke);
        Grid.SetColumn(actions, 2);
        header.Children.Add(actions);
        content.Children.Add(header);

        foreach (var permission in WebPermissionsExtensions.All)
        {
            var label = L.T(permission.Title());
            var toggle = RowSwitch(label, permission.Allows(browser.Permissions));
            toggle.OnContent = "";
            toggle.OffContent = "";
            var permissionId = browser.DeviceId;
            toggle.Toggled += (_, _) => web.SetPermission(permission, permissionId, toggle.IsOn);
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.WrapWholeWords });
            Grid.SetColumn(toggle, 1);
            row.Children.Add(toggle);
            content.Children.Add(row);
        }

        return Box(content);
    }

    private async Task ConfirmRevokeWeb(WebBrowser browser)
    {
        var dialog = new ContentDialog
        {
            Title = L.T("Revoke this browser?"),
            Content = L.F("{0} will lose its saved trust and have to pair again.", browser.Name),
            PrimaryButtonText = L.T("Revoke"),
            CloseButtonText = L.T("Cancel"),
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = Content.XamlRoot,
        };
        if (await ShowOneAsync(dialog) == ContentDialogResult.Primary)
        {
            web.Revoke(browser.DeviceId);
        }
    }
}
