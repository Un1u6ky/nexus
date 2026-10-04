using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Nexus.DeviceDiscovery;
using Nexus.FileTransfer;
using Nexus.Pairing;
using Nexus.Protocol;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Nexus.App;

public sealed partial class MainWindow : Window
{
    private readonly SessionModel model;
    private string section = "nearby";

    public MainWindow()
    {
        InitializeComponent();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(980, 640));
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.ico");
        if (File.Exists(icon))
        {
            AppWindow.SetIcon(icon);
        }

        var logo = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.png");
        if (File.Exists(logo))
        {
            Logo.Source = new BitmapImage(new Uri(logo));
        }

        model = new SessionModel(DispatcherQueue);
        Closed += (_, _) => model.Dispose();
        model.Changed += Render;
        model.PromptAsync = ShowPairingAsync;
        model.IncomingAsync = ShowIncomingAsync;
        DeviceList.ItemTemplate = DeviceTemplate();
        TrustedList.ItemTemplate = TrustedTemplate();
        Activated += StartOnce;
    }

    private async void StartOnce(object sender, WindowActivatedEventArgs args)
    {
        Activated -= StartOnce;
        await model.StartAsync();
        Render();
    }

    private void Render()
    {
        NameBox.Text = model.DeviceName;
        NetworkText.Text = string.IsNullOrEmpty(model.StartupError) ? model.NetworkStatus : model.StartupError;
        DeviceList.ItemsSource = model.Devices;
        TrustedList.ItemsSource = model.Trusted;
        LogList.ItemsSource = model.Lines;
        var device = model.Selected;
        var showDevice = section == "nearby" && device is not null && string.IsNullOrEmpty(model.StartupError);
        EmptyState.Visibility = section == "nearby" && device is null ? Visibility.Visible : Visibility.Collapsed;
        DeviceState.Visibility = showDevice ? Visibility.Visible : Visibility.Collapsed;
        TrustedDetail.Visibility = section == "trusted" ? Visibility.Visible : Visibility.Collapsed;
        if (device is not null)
        {
            PeerName.Text = device.DeviceName;
            PeerDetail.Text = Subtitle(device);
            SendButton.IsEnabled = device.CanSendFiles;
            SendFolderButton.IsEnabled = device.CanSendFiles;
        }

        ProgressPanel.Children.Clear();
        var showProgress = section == "nearby" && model.Transfers.Count > 0;
        ProgressPanel.Visibility = showProgress ? Visibility.Visible : Visibility.Collapsed;
        foreach (var transfer in model.Transfers)
        {
            var row = new StackPanel { Spacing = 4 };
            row.Children.Add(new TextBlock { Text = transfer.FileName });
            row.Children.Add(new ProgressBar { Maximum = 100, Value = transfer.Fraction * 100 });
            row.Children.Add(new TextBlock { Text = $"{ByteFormat.Format(transfer.BytesDone)} / {ByteFormat.Format(transfer.BytesTotal)}" });
            row.Children.Add(new TextBlock { Text = $"Speed: {ByteFormat.FormatSpeed(transfer.SpeedBytesPerSecond)}    ETA: {ByteFormat.FormatEta(transfer.EtaSeconds)}" });
            row.Children.Add(new TextBlock { Text = transfer.StatusText });
            if (!transfer.Phase.IsTerminal())
            {
                var cancel = new Button { Content = "Cancel", Tag = transfer.Id };
                cancel.Click += CancelOne;
                row.Children.Add(cancel);
            }

            ProgressPanel.Children.Add(row);
        }

        ErrorText.Text = string.IsNullOrEmpty(model.StatusMessage) ? model.StartupError : model.StatusMessage;
    }

    private void ShowNearby(object sender, RoutedEventArgs e) => Show("nearby");
    private void ShowTrusted(object sender, RoutedEventArgs e) => Show("trusted");
    private void ShowLog(object sender, RoutedEventArgs e) => Show("log");

    private void Show(string next)
    {
        section = next;
        DeviceList.Visibility = next == "nearby" ? Visibility.Visible : Visibility.Collapsed;
        TrustedList.Visibility = next == "trusted" ? Visibility.Visible : Visibility.Collapsed;
        LogList.Visibility = next == "log" ? Visibility.Visible : Visibility.Collapsed;
        Render();
    }

    private void DeviceSelected(object sender, SelectionChangedEventArgs e)
    {
        model.Select(DeviceList.SelectedItem as NearbyDevice);
    }

    private void SaveName(object sender, RoutedEventArgs e) => model.Rename(NameBox.Text);

    private async void SendFiles(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var files = await picker.PickMultipleFilesAsync();
        if (files is null || files.Count == 0)
        {
            return;
        }

        await model.SendAsync(files.Select(file => file.Path).ToArray());
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        e.AcceptedOperation = DataPackageOperation.Copy;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            return;
        }

        var items = await e.DataView.GetStorageItemsAsync();
        var paths = items.Select(item => item.Path).Where(path => !string.IsNullOrEmpty(path)).ToArray();
        if (paths.Length > 0)
        {
            await model.SendAsync(paths);
        }
    }

    private async void SendFolder(object sender, RoutedEventArgs e)
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null)
        {
            await model.SendAsync(new[] { folder.Path });
        }
    }

    private async void ChooseFolder(object sender, RoutedEventArgs e)
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is not null)
        {
            model.SaveDirectory = folder.Path;
        }
    }

    private void CancelOne(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: Guid id })
        {
            model.CancelTransfer(id);
        }
    }

    private void BlockSelected(object sender, RoutedEventArgs e)
    {
        if (model.Selected is not null)
        {
            model.Block(model.Selected.DeviceId);
        }
    }

    private void RemoveTrusted(object sender, RoutedEventArgs e)
    {
        if (TrustedList.SelectedItem is TrustedDeviceRecord record)
        {
            model.RemoveTrusted(record.DeviceId);
        }
    }

    private void BlockTrusted(object sender, RoutedEventArgs e)
    {
        if (TrustedList.SelectedItem is TrustedDeviceRecord record)
        {
            model.Block(record.DeviceId);
        }
    }

    private async Task<bool> ShowPairingAsync(PairingPrompt prompt)
    {
        var dialog = new ContentDialog
        {
            Title = $"{prompt.DeviceName} wants to connect",
            Content = $"Allow this {prompt.Platform} device?\nKey fingerprint {prompt.FingerprintHex}",
            PrimaryButtonText = "Allow",
            CloseButtonText = "Reject",
            XamlRoot = Content.XamlRoot,
            DefaultButton = ContentDialogButton.Close,
        };
        var result = await dialog.ShowAsync();
        return result == ContentDialogResult.Primary;
    }

    private async Task<IncomingDecision> ShowIncomingAsync(IncomingOffer offer)
    {
        var lines = string.Join("\n", offer.Files.Select(file => $"{file.Filename}\n{ByteFormat.Format(file.Size)}"));
        var dialog = new ContentDialog
        {
            Title = $"{offer.PeerName} wants to send:",
            Content = lines + "\n\n" + (string.IsNullOrEmpty(model.SaveDirectory) ? "Files are saved to Downloads." : $"Files are saved to {model.SaveDirectory}"),
            PrimaryButtonText = "Accept",
            CloseButtonText = "Decline",
            XamlRoot = Content.XamlRoot,
            DefaultButton = ContentDialogButton.Close,
        };
        var result = await dialog.ShowAsync();
        return new IncomingDecision
        {
            Accepted = result == ContentDialogResult.Primary,
            Directory = model.SaveDirectory,
        };
    }

    private static string Subtitle(NearbyDevice device)
    {
        var parts = new List<string> { device.Platform.ToWire() };
        if (device.Transports.Contains(TransportKind.LocalNetwork)) parts.Add("LAN");
        if (device.Transports.Contains(TransportKind.Bluetooth)) parts.Add("BLE");
        if (device.Trust == TrustState.Trusted) parts.Add("Trusted");
        if (device.Trust == TrustState.Blocked) parts.Add("Blocked");
        return string.Join(" · ", parts);
    }

    private static DataTemplate DeviceTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <StackPanel Padding="4">
                    <TextBlock Text="{Binding DeviceName}" />
                    <TextBlock Text="{Binding Summary}" Opacity="0.7" />
                </StackPanel>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }

    private static DataTemplate TrustedTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <StackPanel Padding="4">
                    <TextBlock Text="{Binding DeviceName}" />
                    <TextBlock Text="{Binding State}" Opacity="0.7" />
                </StackPanel>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }
}
