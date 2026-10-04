using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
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
    private readonly NexusTray? tray;
    private bool exitRequested;
    private int shownLogLines;
    private string section = "nearby";

    public MainWindow()
    {
        InitializeComponent();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1120, 760));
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
        var logTemplate = LogTemplate();
        LogList.ItemTemplate = logTemplate;
        LogView.ItemTemplate = logTemplate;
        tray = NexusTray.TryCreate(icon, ShowFromTray, ExitFromTray);
        AppWindow.Closing += HideToTray;
        Closed += (_, _) =>
        {
            tray?.Dispose();
            model.Dispose();
        };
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

    private readonly Dictionary<Guid, ProgressRow> progressRows = new();

    private void Render()
    {
        if (NameBox.FocusState == FocusState.Unfocused && NameBox.Text != model.DeviceName)
        {
            NameBox.Text = model.DeviceName;
        }

        var network = string.IsNullOrEmpty(model.StartupError)
            ? model.NetworkStatus
            : model.NetworkStatus + "\n" + model.StartupError;
        if (NetworkText.Text != network)
        {
            NetworkText.Text = network;
        }

        if (!ReferenceEquals(DeviceList.ItemsSource, model.Devices))
        {
            DeviceList.ItemsSource = model.Devices;
        }

        if (!ReferenceEquals(TrustedList.ItemsSource, model.Trusted))
        {
            TrustedList.ItemsSource = model.Trusted;
        }

        if (!ReferenceEquals(LogList.ItemsSource, model.Lines))
        {
            LogList.ItemsSource = model.Lines;
            LogView.ItemsSource = model.Lines;
        }

        if (model.Lines.Count != shownLogLines)
        {
            shownLogLines = model.Lines.Count;
            if (shownLogLines > 0)
            {
                var last = model.Lines[shownLogLines - 1];
                LogList.ScrollIntoView(last);
                LogView.ScrollIntoView(last);
            }
        }

        var device = model.Selected;
        var showDevice = section == "nearby" && device is not null && string.IsNullOrEmpty(model.StartupError);
        EmptyState.Visibility = section == "nearby" && device is null ? Visibility.Visible : Visibility.Collapsed;
        DeviceState.Visibility = showDevice ? Visibility.Visible : Visibility.Collapsed;
        TrustedDetail.Visibility = section == "trusted" ? Visibility.Visible : Visibility.Collapsed;
        LogDetail.Visibility = section == "log" ? Visibility.Visible : Visibility.Collapsed;
        SettingsDetail.Visibility = section == "settings" ? Visibility.Visible : Visibility.Collapsed;
        if (section == "settings")
        {
            if (RelayPortBox.FocusState == FocusState.Unfocused)
            {
                var port = model.HostedRelayPort > 0 ? model.HostedRelayPort.ToString() : "7878";
                if (RelayPortBox.Text != port)
                {
                    RelayPortBox.Text = port;
                }
            }

            if (RelayAddressBox.FocusState == FocusState.Unfocused && RelayAddressBox.Text != model.RelayAddress)
            {
                RelayAddressBox.Text = model.RelayAddress;
            }

            RelayHostText.Text = model.RelayStatus;
        }
        if (device is not null && showDevice)
        {
            if (DeviceList.SelectedItem != device)
            {
                DeviceList.SelectedItem = device;
            }

            PeerName.Text = device.DeviceName;
            PeerDetail.Text = Subtitle(device);
            SendButton.IsEnabled = device.CanSendFiles;
            SendFolderButton.IsEnabled = device.CanSendFiles;
        }

        SyncProgress();
        ErrorText.Text = string.IsNullOrEmpty(model.StatusMessage) ? model.StartupError : model.StatusMessage;
    }

    private void SyncProgress()
    {
        var live = model.Transfers.Select(transfer => transfer.Id).ToHashSet();
        foreach (var id in progressRows.Keys.Where(id => !live.Contains(id)).ToArray())
        {
            ProgressPanel.Children.Remove(progressRows[id].Panel);
            progressRows.Remove(id);
        }

        foreach (var transfer in model.Transfers)
        {
            if (!progressRows.TryGetValue(transfer.Id, out var row))
            {
                row = ProgressRow.Create(transfer.Id, CancelOne);
                progressRows[transfer.Id] = row;
                ProgressPanel.Children.Add(row.Panel);
            }

            row.Name.Text = transfer.FileName;
            row.Bar.Value = transfer.Fraction * 100;
            row.Bytes.Text = $"{ByteFormat.Format(transfer.BytesDone)} / {ByteFormat.Format(transfer.BytesTotal)}";
            row.Speed.Text = $"Speed: {ByteFormat.FormatSpeed(transfer.SpeedBytesPerSecond)}    ETA: {ByteFormat.FormatEta(transfer.EtaSeconds)}";
            row.Status.Text = transfer.StatusText;
            row.Cancel.Visibility = transfer.Phase.IsTerminal() ? Visibility.Collapsed : Visibility.Visible;
        }

        var showProgress = section == "nearby" && model.Transfers.Count > 0;
        ProgressPanel.Visibility = showProgress ? Visibility.Visible : Visibility.Collapsed;
    }

    private sealed class ProgressRow
    {
        public required StackPanel Panel { get; init; }
        public required TextBlock Name { get; init; }
        public required ProgressBar Bar { get; init; }
        public required TextBlock Bytes { get; init; }
        public required TextBlock Speed { get; init; }
        public required TextBlock Status { get; init; }
        public required Button Cancel { get; init; }

        public static ProgressRow Create(Guid id, RoutedEventHandler cancel)
        {
            var name = new TextBlock();
            var bar = new ProgressBar { Maximum = 100 };
            var bytes = new TextBlock();
            var speed = new TextBlock();
            var status = new TextBlock();
            var button = new Button { Content = "Cancel", Tag = id };
            button.Click += cancel;
            var panel = new StackPanel { Spacing = 4 };
            panel.Children.Add(name);
            panel.Children.Add(bar);
            panel.Children.Add(bytes);
            panel.Children.Add(speed);
            panel.Children.Add(status);
            panel.Children.Add(button);
            return new ProgressRow
            {
                Panel = panel,
                Name = name,
                Bar = bar,
                Bytes = bytes,
                Speed = speed,
                Status = status,
                Cancel = button,
            };
        }
    }

    private void HideToTray(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (exitRequested || tray is null)
        {
            return;
        }

        args.Cancel = true;
        sender.Hide();
    }

    private void ShowFromTray()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            AppWindow.Show();
            Activate();
        });
    }

    private void ExitFromTray()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            exitRequested = true;
            Close();
        });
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
        SettingsHint.Visibility = next == "settings" ? Visibility.Visible : Visibility.Collapsed;
        Render();
    }

    private void ShowSettings(object sender, RoutedEventArgs e) => Show("settings");

    private void StartRelay(object sender, RoutedEventArgs e)
    {
        if (!ushort.TryParse(RelayPortBox.Text.Trim(), out var port) || port == 0)
        {
            RelayHostText.Text = "Enter a port from 1 to 65535.";
            return;
        }

        model.StartHostedRelay(port);
    }

    private void StopRelay(object sender, RoutedEventArgs e) => model.StopHostedRelay();

    private void SaveRelayAddress(object sender, RoutedEventArgs e) => model.SaveRelay(RelayAddressBox.Text);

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

    private void RefreshDevices(object sender, RoutedEventArgs e) => model.Refresh();

    private bool splitting;

    private void SplitterPressed(object sender, PointerRoutedEventArgs e)
    {
        splitting = true;
        Splitter.CapturePointer(e.Pointer);
    }

    private void SplitterMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!splitting)
        {
            return;
        }

        var width = e.GetCurrentPoint(Root).Position.X;
        SideColumn.Width = new GridLength(Math.Clamp(width, 240, 640));
    }

    private void SplitterReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!splitting)
        {
            return;
        }

        splitting = false;
        Splitter.ReleasePointerCapture(e.Pointer);
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        e.AcceptedOperation = e.DataView.Contains(StandardDataFormats.StorageItems)
            ? DataPackageOperation.Copy
            : DataPackageOperation.None;
        e.Handled = true;
        DropFill.Opacity = e.AcceptedOperation == DataPackageOperation.Copy ? 0.14 : 0;
    }

    private void OnDragLeave(object sender, DragEventArgs e)
    {
        DropFill.Opacity = 0;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            return;
        }

        var items = await e.DataView.GetStorageItemsAsync();
        var paths = items.Select(item => item.Path).Where(path => !string.IsNullOrEmpty(path)).ToArray();
        DropFill.Opacity = 0;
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
        if (device.Lan?.Host is { Length: > 0 } host && device.Lan.Port is int port and > 0) parts.Add($"{host}:{port}");
        if (device.Trust == TrustState.Trusted) parts.Add("Trusted");
        if (device.Trust == TrustState.Blocked) parts.Add("Blocked");
        return string.Join(" · ", parts);
    }

    private static DataTemplate LogTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <TextBlock Text="{Binding}" TextWrapping="WrapWholeWords" FontFamily="Consolas" />
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }

    private static DataTemplate DeviceTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <StackPanel Padding="4">
                    <TextBlock Text="{Binding DeviceName}" TextWrapping="WrapWholeWords" />
                    <TextBlock Text="{Binding Summary}" Opacity="0.7" TextWrapping="WrapWholeWords" />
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
                    <TextBlock Text="{Binding DeviceName}" TextWrapping="WrapWholeWords" />
                    <TextBlock Text="{Binding State}" Opacity="0.7" TextWrapping="WrapWholeWords" />
                </StackPanel>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }
}
