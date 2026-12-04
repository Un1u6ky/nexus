using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.Localization;
using Nexus.Uninstall;
using Nexus.VirtualDisplay;

namespace Nexus.App;

/// Settings › Uninstall Nexus. The list and the steps are Nexus.Uninstall's; the window asks and shows.
public sealed partial class MainWindow
{
    /// Runs in Closed, after the core is disposed.
    private Action? afterClose;

    private static string DisplaySetupPath => Path.Combine(DisplayDriver.PackageFolder, "NexusDisplaySetup.exe");

    private async void UninstallNexus(object sender, RoutedEventArgs e)
    {
        var probe = Uninstaller.Probe(display.DriverInstalled, DisplaySetupPath);
        var list = new StackPanel { Spacing = 2 };
        var admin = new TextBlock { Text = "Windows asks for an administrator once.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7 };
        var forget = new CheckBox { Content = "Also remove the device key and the list of trusted devices", IsChecked = true };
        void Fill()
        {
            list.Children.Clear();
            var items = Uninstaller.Present(probe, forget.IsChecked == true);
            foreach (var item in items)
            {
                list.Children.Add(new TextBlock { Text = "• " + L.T(item.Title), TextWrapping = TextWrapping.WrapWholeWords });
            }

            admin.Visibility = items.Any(item => item.NeedsAdministrator) ? Visibility.Visible : Visibility.Collapsed;
        }

        forget.Checked += (_, _) => Fill();
        forget.Unchecked += (_, _) => Fill();
        Fill();
        var body = new StackPanel { Spacing = 10, MaxWidth = 460 };
        body.Children.Add(new TextBlock { Text = "These are removed from this PC:", TextWrapping = TextWrapping.WrapWholeWords });
        body.Children.Add(list);
        body.Children.Add(forget);
        body.Children.Add(new TextBlock { Text = "Other devices will have to be paired with this PC again.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7 });
        body.Children.Add(admin);
        var dialog = new ContentDialog
        {
            Title = "Uninstall Nexus",
            Content = body,
            PrimaryButtonText = "Uninstall",
            CloseButtonText = "Cancel",
            XamlRoot = Content.XamlRoot,
            DefaultButton = ContentDialogButton.Close,
        };
        if (await ShowOneAsync(dialog) != ContentDialogResult.Primary)
        {
            return;
        }

        UninstallButton.IsEnabled = false;
        var forgetIdentity = forget.IsChecked == true;
        // The monitor and the shared screen first: a driver in use is removed only by force.
        desktop.StopSharing();
        display.Stop();
        DisplayDriver.RemoveMonitor();
        var chosen = Uninstaller.Present(probe, forgetIdentity);
        var left = new List<UninstallItem>();
        await Task.Run(() =>
        {
            if (UninstallPlan.AdministratorScript(chosen, probe) is { } script && Uninstaller.RunAsAdministrator(script) != Uninstaller.AdministratorResult.Done)
            {
                left.AddRange(chosen.Where(item => item.NeedsAdministrator));
            }

            left.AddRange(Uninstaller.RemoveUserParts(chosen));
        });

        if (left.Count > 0)
        {
            var stays = new StackPanel { Spacing = 2 };
            stays.Children.Add(new TextBlock { Text = "These stay on this PC:", TextWrapping = TextWrapping.WrapWholeWords });
            foreach (var item in left)
            {
                stays.Children.Add(new TextBlock { Text = "• " + L.T(item.Title), TextWrapping = TextWrapping.WrapWholeWords });
            }

            stays.Children.Add(new TextBlock { Text = "Remove them in Windows Settings, or install Nexus again and press Uninstall Nexus.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7 });
            await ShowOneAsync(new ContentDialog
            {
                Title = "Windows did not allow everything",
                Content = stays,
                CloseButtonText = "Quit Nexus",
                XamlRoot = Content.XamlRoot,
            });
        }

        var data = Uninstaller.DataDirectory;
        var after = UninstallPlan.AfterExitScript(Environment.ProcessId, chosen, probe, keepIdentity: !forgetIdentity);
        afterClose = () =>
        {
            if (forgetIdentity && NexusIdentityCore.Forget(data) is { } error)
            {
                System.Diagnostics.Debug.WriteLine($"Nexus could not forget the device key: {error}"); // not UI
            }

            Uninstaller.StartAfterExit(after);
        };
        ExitFromTray();
    }
}
