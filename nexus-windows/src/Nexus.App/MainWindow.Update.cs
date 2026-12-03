using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.AppUpdate;
using Nexus.FileTransfer;
using Nexus.Localization;

namespace Nexus.App;

/// Settings › About: Check for updates and Update. Nexus goes to the internet only from these two buttons.
public sealed partial class MainWindow
{
    private AppUpdater? updater;
    private UpdateOffer? updateOffer;
    private bool updateBusy;

    private AppUpdater Updater => updater ??= new AppUpdater(Environment.ProcessPath ?? "", AppVersion);

    private async void CheckForUpdates(object sender, RoutedEventArgs e)
    {
        if (updateBusy)
        {
            return;
        }

        updateBusy = true;
        CheckUpdatesButton.IsEnabled = false;
        InstallUpdateButton.Visibility = Visibility.Collapsed;
        UpdateNotes.Visibility = Visibility.Collapsed;
        ShowUpdateStatus(L.T("Checking for updates…"));
        try
        {
            var offer = await Updater.CheckAsync();
            updateOffer = offer;
            if (!offer.Available)
            {
                ShowUpdateStatus(L.T("You have the latest version."));
            }
            else if (offer.Manual)
            {
                ShowUpdateStatus(L.F("Version {0} is out. Install it by hand from {1}", offer.Version, offer.ReleaseUrl));
            }
            else
            {
                ShowUpdateStatus(L.F("Version {0} is available.", offer.Version));
                InstallUpdateButton.Visibility = Visibility.Visible;
            }

            if (offer.Available && offer.Notes.Length > 0)
            {
                UpdateNotes.Text = offer.Notes;
                UpdateNotes.Visibility = Visibility.Visible;
            }
        }
        catch (UpdateException error)
        {
            ShowUpdateStatus(L.T(error.Message));
        }
        finally
        {
            updateBusy = false;
            CheckUpdatesButton.IsEnabled = true;
        }
    }

    private async void InstallUpdate(object sender, RoutedEventArgs e)
    {
        if (updateBusy || updateOffer is not { File: not null } offer)
        {
            return;
        }

        if (UpdateWouldInterrupt() && !await ConfirmUpdateInterruptAsync())
        {
            return;
        }

        updateBusy = true;
        CheckUpdatesButton.IsEnabled = false;
        InstallUpdateButton.IsEnabled = false;
        UpdateProgress.Value = 0;
        UpdateProgress.Visibility = Visibility.Visible;
        ShowUpdateStatus(L.F("Downloading Nexus {0}…", offer.Version));
        try
        {
            var progress = new Progress<double>(value => UpdateProgress.Value = value);
            var path = await Updater.DownloadAsync(offer, progress);
            ShowUpdateStatus(L.T("Installing the update. Nexus will start again."));
            Updater.Install(path);
            if (Updater.Kind == InstallKind.Portable)
            {
                ExitFromTray();
            }
        }
        catch (UpdateException error)
        {
            ShowUpdateStatus(L.T(error.Message));
            UpdateProgress.Visibility = Visibility.Collapsed;
            CheckUpdatesButton.IsEnabled = true;
            InstallUpdateButton.IsEnabled = true;
        }
        finally
        {
            updateBusy = false;
        }
    }

    /// A transfer, the shared screen, or a phone camera or microphone would stop with the restart.
    private bool UpdateWouldInterrupt() =>
        model.Transfers.Any(transfer => !transfer.Phase.IsTerminal())
        || desktop.Sharing
        || phone.CanStopCamera
        || phone.CanStopAudio;

    private async Task<bool> ConfirmUpdateInterruptAsync()
    {
        var dialog = new ContentDialog
        {
            Title = "Update now?",
            Content = "Nexus restarts to update. Transfers, screen sharing, and the phone camera and microphone stop.",
            PrimaryButtonText = "Update",
            CloseButtonText = "Cancel",
            XamlRoot = Content.XamlRoot,
            DefaultButton = ContentDialogButton.Close,
        };
        return await ShowOneAsync(dialog) == ContentDialogResult.Primary;
    }

    private void ShowUpdateStatus(string text)
    {
        UpdateStatus.Text = text;
        UpdateStatus.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}
