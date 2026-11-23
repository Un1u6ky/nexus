using System.Collections.ObjectModel;
using System.Numerics;
using System.Text.Json;
using Microsoft.Win32;
using System.Text.Json.Serialization;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using Microsoft.UI.Composition;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using Nexus.Battery;
using Nexus.ClipboardSync;
using Nexus.SecureApproval;
using Nexus.SharedPointer;
using Nexus.DeviceDiscovery;
using Nexus.FileTransfer;
using Nexus.FindDevice;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.PhoneNotifications;
using Nexus.Protocol;
using Nexus.RemoteAudio;
using Nexus.RemoteCamera;
using Nexus.RemoteDesktop;
using Nexus.VirtualDisplay;
using WinRT;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;
using WinRT.Interop;

namespace Nexus.App;

[ComImport]
[Guid("63aad0b8-7c24-40ff-85a8-640d944cc325")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ISwapChainPanelNative
{
    void SetSwapChain(IntPtr swapChain);
}

public sealed partial class MainWindow : Window
{
    private readonly SessionModel model;
    private readonly PhoneMedia phone;
    private readonly DesktopController desktop = new();
    private readonly VirtualDisplayController display = new();
    private readonly ObservableCollection<DesktopPeer> displayPeers = new();
    private Guid? selectedDisplay;
    private bool displayHelloOpen;
    private bool syncingDisplay;
    private bool displayDriverChecked;
    bool fillingMonitors;
    bool fillingResolutions;
    bool monitorsFilled;
    private readonly ClipboardBoard clipboard = new();
    private readonly PointerEngine pointer = new();
    private readonly ObservableCollection<PointerPeer> pointerPeers = new();
    private readonly HashSet<Guid> pointerSeen = new();
    private readonly HashSet<Guid> pointerFound = new();
    private readonly ObservableCollection<ClipboardPeer> clipboardPeers = new();
    private readonly ObservableCollection<ClipboardEntry> clipboardHistory = new();
    private readonly object clipboardHistoryGate = new();
    private (string? Text, byte[]? Png)[]? pendingClipboardHistory;
    private bool clipboardHistoryWriting;
    private readonly NexusTray? tray;
    public bool HasTray => tray is not null;
    private bool exitRequested;
    private int shownLogLines;
    private string section = "nearby";
    private string mode = "devices";
    private readonly ObservableCollection<NearbyDevice> sendDevices = new();
    private bool syncingSend;
    private string devicesShown = "";
    private readonly ObservableCollection<PhoneRow> cameraPhones = new();
    private readonly ObservableCollection<PhoneRow> microphonePhones = new();
    private readonly CameraSurface camera = new();
    private readonly WifiStreaming wifi = new();
    private bool mediaLive;
    private bool syncingPhones;
    private double microphoneLevel;
    private bool cameraLive;
    private bool cameraPreview;
    private bool settingsOpen;
    private bool syncingNav;
    private bool syncingTabs;
    private double sideWidth = 320;
    private Guid? selectedPointer;
    private bool pointerAway;
    private bool syncingPointer;
    private Guid? selectedDesktop;
    private bool desktopHelloOpen;
    private bool syncingDesktop;
    private bool windowReady;
    private bool desktopStoppedOpen;
    private readonly ObservableCollection<DesktopPeer> desktopPeers = new();

    public MainWindow()
    {
        InitializeComponent();
        FeedbackAddress.Text = FeedbackMail;
        BoostyButton.Content = BoostyName;
        TributeButton.Content = TributeName;
        AppVersionText.Text = L.F("Version {0}", AppVersion);
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        foreach (var item in Nav.MenuItems.OfType<NavigationViewItem>())
        {
            if (item.Tag is string page && item.Content is string title)
            {
                DressNavItem(item, title, page);
            }
        }
        DressNavGroups();
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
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
        phone = new PhoneMedia(model, DispatcherQueue);
        var logTemplate = LogTemplate();
        LogList.ItemTemplate = logTemplate;
        LogView.ItemTemplate = logTemplate;
        tray = NexusTray.TryCreate(icon, ShowFromTray, ExitFromTray);
        AppWindow.Closing += HideToTray;
        Closed += (_, _) =>
        {
            tray?.Dispose();
            desktop.Dispose();
            display.Dispose();
            clipboard.Dispose();
            pointer.Dispose();
            phone.Dispose();
            camera.Dispose();
            wifi.Dispose();
            ClosePhoneNotifications();
            hub.Dispose();
            SystemMicrophone.Close();
            model.Dispose();
        };
        model.Changed += Render;
        model.Media += phone.Apply;
        phone.Changed += () => DispatcherQueue.TryEnqueue(Render);
        phone.Changed += () => DispatcherQueue.TryEnqueue(SteadyWifiWhileStreaming);
        CameraView.Loaded += (_, _) => camera.Bind(AttachCamera, action => DispatcherQueue.TryEnqueue(() => action()));
        phone.VideoFrame += (bytes, keyframe, timestamp) => camera.Submit(bytes, keyframe, phone.CameraWidth, phone.CameraHeight, timestamp);
        phone.Sound.LevelChanged += level => DispatcherQueue.TryEnqueue(() => ShowMicrophoneLevel(level));
        model.PromptAsync = ShowPairingAsync;
        model.IncomingAsync = ShowIncomingAsync;
        desktop.Changed += () => DispatcherQueue.TryEnqueue(Render);
        desktop.Hello += name => DispatcherQueue.TryEnqueue(() => _ = ShowDesktopHelloAsync(name));
        display.Changed += () => DispatcherQueue.TryEnqueue(Render);
        display.Desktop.Changed += () => DispatcherQueue.TryEnqueue(Render);
        display.Desktop.Hello += name => DispatcherQueue.TryEnqueue(() => _ = ShowDisplayHelloAsync(name));
        // Screen sharing and the virtual display listen on the same port.
        desktop.WillShare += () => display.Stop();
        display.Desktop.WillShare += () => desktop.StopSharing();
        // Every device list draws its icon from the device's platform.
        Application.Current.Resources[PlatformLook.Key] = new PlatformLook();
        PlatformLook.Lookup = id => model.Devices.FirstOrDefault(item => item.DeviceId == id)?.Platform
            ?? model.Trusted.FirstOrDefault(item => item.DeviceId == id)?.Platform;
        DisplayList.ItemTemplate = RowTemplate();
        ClipboardList.ItemTemplate = RowTemplate();
        PointerList.ItemTemplate = RowTemplate();
        FindList.ItemTemplate = RowTemplate();
        CameraList.ItemTemplate = RowTemplate();
        MicrophoneList.ItemTemplate = RowTemplate();
        DisplayList.ItemsSource = displayPeers;
        DisplayRateBox.SelectedIndex = display.FramesPerSecond >= 120 ? 1 : 0;
        NearbyDevice.Translate = L.T;
        IphoneCandidate.Translate = L.T;
        DeviceList.ItemTemplate = DeviceTemplate();
        DesktopList.ItemTemplate = DesktopTemplate();
        DesktopList.ItemsSource = desktopPeers;
        ClipboardList.ItemsSource = clipboardPeers;
        ClipboardHistory.ItemsSource = clipboardHistory;
        LoadClipboardHistory();
        PointerList.ItemsSource = pointerPeers;
        CameraList.ItemsSource = cameraPhones;
        MicrophoneList.ItemsSource = microphonePhones;
        LoadClipboardSwitch();
        LoadAutostart();
        LoadPointerSwitch();
        LoadKeyboardSwitch();
        LoadPaneWidth();
        LoadFeatures();
        LoadPhoneNotifications();
        UiText.Attach(Root);
        FindTone.Changed += () => DispatcherQueue.TryEnqueue(ShowFindPlaying);
        pointer.NeighborsChanged += items => DispatcherQueue.TryEnqueue(() => RememberPointerNeighbors(items));
        pointer.AnnouncedChanged += items => DispatcherQueue.TryEnqueue(() => RememberPointerAnnounced(items));
        pointer.AwayChanged += away => DispatcherQueue.TryEnqueue(() =>
        {
            pointerAway = away;
            ShowPointerPanel();
        });
        pointer.SendFiles = (id, paths) => DispatcherQueue.TryEnqueue(() => model.SendDrag(id, paths));
        pointer.SaveDropped = paths => DispatcherQueue.TryEnqueue(() => model.KeepDropped(paths));
        model.DragFilesArrived += (id, paths) => pointer.FilesReady(id, paths);
        // A device removed or blocked here, or one that forgot this PC, loses the screen and the virtual display.
        model.TrustedChanged += trusted =>
        {
            desktop.KeepViewers(trusted);
            display.Desktop.KeepViewers(trusted);
        };
        windowReady = true;
        clipboard.SetWatching(ClipboardEnabled.IsOn);
        clipboard.LocalCopy += SendLocalClipboard;
        clipboard.LocalImage += SendLocalImage;
        model.ClipboardArrived += text =>
        {
            if (!ClipboardEnabled.IsOn)
            {
                return;
            }

            clipboard.Receive(text);
            DispatcherQueue.TryEnqueue(() => ShowClipboardText(text));
        };
        model.ClipboardImageArrived += path =>
        {
            if (!ClipboardEnabled.IsOn)
            {
                TryDelete(path);
                return;
            }

            byte[]? png = null;
            try
            {
                png = File.ReadAllBytes(path);
            }
            catch (Exception)
            {
            }

            TryDelete(path);
            if (png is null || png.Length == 0)
            {
                return;
            }

            DispatcherQueue.TryEnqueue(() =>
            {
                ShowPhoto(png);
                clipboard.ReceiveImage(png);
            });
        };
        Activated += StartOnce;
    }

    public void ShowSend(IReadOnlyList<string> paths)
    {
        // A tel: or sms: link opened with Nexus goes to Calls & Messages, not to Send.
        var links = paths.Where(path => path.StartsWith("tel:", StringComparison.OrdinalIgnoreCase) || path.StartsWith("sms:", StringComparison.OrdinalIgnoreCase)).ToArray();
        if (links.Length > 0)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                foreach (var link in links)
                {
                    if (hub.Open(link) is string page)
                    {
                        ShowPage(page);
                    }
                }

                AppWindow.Show();
                Activate();
            });
            paths = paths.Except(links).ToArray();
            if (paths.Count == 0)
            {
                return;
            }
        }

        var files = paths.ToArray();
        DispatcherQueue.TryEnqueue(() =>
        {
            if (sendWindow is null)
            {
                sendWindow = new SendWindow(model);
                sendWindow.Closed += (sender, _) =>
                {
                    if (ReferenceEquals(sendWindow, sender))
                    {
                        sendWindow = null;
                    }
                };
            }

            sendWindow.Offer(files);
        });
    }

    SendWindow? sendWindow;

    private bool sessionStarted;

    public void StartSession()
    {
        if (sessionStarted)
        {
            return;
        }

        sessionStarted = true;
        _ = StartCore();
    }

    public void RunInTray()
    {
        AppWindow.Hide();
        StartSession();
    }

    private void StartOnce(object sender, WindowActivatedEventArgs args)
    {
        Activated -= StartOnce;
        StartSession();
    }

    /// While the phone streams its camera or microphone, Wi-Fi does not scan in the background.
    private void SteadyWifiWhileStreaming()
    {
        var live = phone.CameraConnection != "Not connected" || phone.AudioConnection != "Not connected";
        if (live == mediaLive)
        {
            return;
        }

        mediaLive = live;
        if (live)
        {
            wifi.Start();
        }
        else
        {
            wifi.Stop();
        }
    }

    private async Task StartCore()
    {
        await model.StartAsync();
        hub.Start();
        desktop.Browse(model.LocalId == Guid.Empty ? null : model.LocalId);
        display.Desktop.Browse(model.LocalId == Guid.Empty ? null : model.LocalId);
        Render();
    }

    private readonly Dictionary<Guid, ProgressRow> progressRows = new();

    private void Render()
    {
        if (NameBox.FocusState == FocusState.Unfocused && NameBox.Text != model.DeviceName)
        {
            NameBox.Text = model.DeviceName;
        }

        if (!ReferenceEquals(DeviceList.ItemsSource, sendDevices))
        {
            DeviceList.ItemsSource = sendDevices;
        }

        SyncSendDevices();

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

        var device = model.Selected is { Trust: TrustState.Trusted } chosen ? chosen : null;
        var files = mode == "files";
        var devicesMode = mode == "devices";
        var desktopMode = mode == "desktop";
        var displayMode = mode == "display";
        var clipboardMode = mode == "clipboard";
        var pointerMode = mode == "pointer";
        var cameraMode = mode == "camera";
        var microphoneMode = mode == "microphone";
        var deviceMode = mode == "device";
        var findMode = mode == "find";
        var notificationsMode = mode == "notifications";
        var featureMode = FeatureMode;
        model.DevicePageOpen = deviceMode;
        var showDevice = !settingsOpen && files && section == "nearby" && device is not null && string.IsNullOrEmpty(model.StartupError);
        EmptyState.Visibility = !settingsOpen && files && section == "nearby" && device is null ? Visibility.Visible : Visibility.Collapsed;
        EmptyTitle.Text = sendDevices.Count == 0 ? "No confirmed devices" : "Confirmed devices";
        EmptyHint.Text = sendDevices.Count == 0
            ? "Confirm a device on the Confirm devices page. It shows up here when it is nearby."
            : "Select a computer to send files.";
        DeviceState.Visibility = showDevice ? Visibility.Visible : Visibility.Collapsed;
        DevicesDetail.Visibility = !settingsOpen && devicesMode ? Visibility.Visible : Visibility.Collapsed;
        LogDetail.Visibility = !settingsOpen && files && section == "log" ? Visibility.Visible : Visibility.Collapsed;
        SettingsDetail.Visibility = settingsOpen ? Visibility.Visible : Visibility.Collapsed;
        if (settingsOpen)
        {
            RefreshSaveFolder();
        }
        DeviceList.Visibility = files && section == "nearby" ? Visibility.Visible : Visibility.Collapsed;
        LogList.Visibility = files && section == "log" ? Visibility.Visible : Visibility.Collapsed;
        FileTabs.Visibility = files ? Visibility.Visible : Visibility.Collapsed;
        DesktopList.Visibility = desktopMode ? Visibility.Visible : Visibility.Collapsed;
        ClipboardList.Visibility = clipboardMode ? Visibility.Visible : Visibility.Collapsed;
        PointerList.Visibility = pointerMode ? Visibility.Visible : Visibility.Collapsed;
        DesktopLocal.Visibility = desktopMode ? Visibility.Visible : Visibility.Collapsed;
        if (desktopMode && !monitorsFilled)
        {
            monitorsFilled = true;
            FillMonitors();
        }
        else if (!desktopMode)
        {
            monitorsFilled = false;
        }
        DesktopDetail.Visibility = !settingsOpen && desktopMode ? Visibility.Visible : Visibility.Collapsed;
        DisplayList.Visibility = displayMode ? Visibility.Visible : Visibility.Collapsed;
        DisplayLocal.Visibility = displayMode ? Visibility.Visible : Visibility.Collapsed;
        DisplayDetail.Visibility = !settingsOpen && displayMode ? Visibility.Visible : Visibility.Collapsed;
        if (displayMode && !displayDriverChecked)
        {
            displayDriverChecked = true;
            ThreadPool.QueueUserWorkItem(_ => display.CheckDriver());
        }
        ClipboardDetail.Visibility = !settingsOpen && clipboardMode ? Visibility.Visible : Visibility.Collapsed;
        PointerDetail.Visibility = !settingsOpen && pointerMode ? Visibility.Visible : Visibility.Collapsed;
        CameraList.Visibility = cameraMode ? Visibility.Visible : Visibility.Collapsed;
        MicrophoneList.Visibility = microphoneMode ? Visibility.Visible : Visibility.Collapsed;
        CameraDetail.Visibility = !settingsOpen && cameraMode ? Visibility.Visible : Visibility.Collapsed;
        MicrophoneDetail.Visibility = !settingsOpen && microphoneMode ? Visibility.Visible : Visibility.Collapsed;
        DeviceDetail.Visibility = !settingsOpen && deviceMode ? Visibility.Visible : Visibility.Collapsed;
        FindDetail.Visibility = !settingsOpen && findMode ? Visibility.Visible : Visibility.Collapsed;
        FindList.Visibility = findMode ? Visibility.Visible : Visibility.Collapsed;
        NotificationsDetail.Visibility = !settingsOpen && notificationsMode ? Visibility.Visible : Visibility.Collapsed;
        // Settings, Confirm devices, Device info, and Notifications use the whole width.
        var sideList = !settingsOpen && !devicesMode && !deviceMode && !notificationsMode && !featureMode;
        SidePane.Visibility = sideList ? Visibility.Visible : Visibility.Collapsed;
        Splitter.Visibility = SidePane.Visibility;
        SideColumn.Width = new GridLength(sideList ? sideWidth : 0);
        SyncNav();
        var waiting = model.Devices.Count(item => item.Trust == TrustState.Unknown);
        WaitingBadge.Value = waiting;
        WaitingBadge.Visibility = waiting > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!ReferenceEquals(FindList.ItemsSource, model.FindPeers))
        {
            FindList.ItemsSource = model.FindPeers;
        }

        RenderDevice();
        RenderTrust();
        RenderFind();
        RenderDesktop();
        RenderPhone();
        RenderPhoneNotifications();
        RenderFeatures();
        RenderSettingsExtra();
        if (device is not null && showDevice)
        {
            if ((DeviceList.SelectedItem as NearbyDevice)?.DeviceId != device.DeviceId)
            {
                DeviceList.SelectedItem = device;
            }

            PeerName.Text = device.DeviceName;
            PeerDetail.Text = Subtitle(device);
            SendButton.IsEnabled = device.CanSendFiles;
            SendFolderButton.IsEnabled = device.CanSendFiles;
        }

        SyncProgress();
        ErrorText.Text = model.StartupError;
        RenderStatus();
        RenderPairingCode();
    }

    private string statusShown = "";
    private DispatcherQueueTimer? statusTimer;

    /// The last error, closable, on every page. It goes away by itself after ten seconds.
    private void RenderStatus()
    {
        var text = model.StatusMessage;
        if (text == statusShown)
        {
            return;
        }

        statusShown = text;
        StatusBar.Title = L.T(text);
        StatusBar.IsOpen = text.Length > 0;
        // The Confirm devices page already says it in its own line.
        StatusBar.Visibility = mode == "devices" && !settingsOpen ? Visibility.Collapsed : Visibility.Visible;
        statusTimer?.Stop();
        if (text.Length == 0)
        {
            return;
        }

        statusTimer = DispatcherQueue.CreateTimer();
        statusTimer.Interval = TimeSpan.FromSeconds(10);
        statusTimer.IsRepeating = false;
        statusTimer.Tick += (_, _) =>
        {
            if (model.StatusMessage == text)
            {
                model.ClearStatus();
            }
        };
        statusTimer.Start();
    }

    private void CloseStatus(InfoBar sender, object args) => model.ClearStatus();

    private void ClosePairingCode(InfoBar sender, object args) => model.ClosePairingCode();

    /// While this PC waits for the device it asked, its code stays on every page.
    private void RenderPairingCode()
    {
        var code = model.PairingCode;
        PairingCodeBar.IsOpen = code is not null;
        if (code is null)
        {
            return;
        }

        PairingCodeBar.Title = L.F("Pairing code {0}", code.Code);
        PairingCodeBar.Message = L.F("Check that {0} shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.", code.Name);
    }

    private static ContentDialog Localized(ContentDialog dialog) => UiText.Localize(dialog);

    /// WinUI allows one ContentDialog at a time and ends the app on a second one ("Only a single ContentDialog can
    /// be open at any time"). A pairing request that came while "Remote access was interrupted" or a screen request
    /// was on screen did exactly that. Every dialog waits here for the one before it.
    readonly SemaphoreSlim dialogGate = new(1, 1);

    /// <paramref name="ready"/> runs once the dialog's turn comes; false skips the dialog (an offer that was
    /// withdrawn while it waited) and returns None.
    private async Task<ContentDialogResult> ShowOneAsync(ContentDialog dialog, Func<bool>? ready = null)
    {
        await dialogGate.WaitAsync();
        try
        {
            if (ready is not null && !ready())
            {
                return ContentDialogResult.None;
            }

            return await Localized(dialog).ShowAsync();
        }
        finally
        {
            dialogGate.Release();
        }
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
                row = ProgressRow.Create(transfer.Id, CancelOne, DismissOne, RevealOne);
                progressRows[transfer.Id] = row;
                ProgressPanel.Children.Add(row.Panel);
                UiText.Translate(row.Panel);
            }

            row.Name.Text = transfer.FileName;
            row.Bar.Value = transfer.Fraction * 100;
            row.Bytes.Text = $"{ByteFormat.Format(transfer.BytesDone)} / {ByteFormat.Format(transfer.BytesTotal)}";
            row.Speed.Text = $"Speed: {ByteFormat.FormatSpeed(transfer.SpeedBytesPerSecond)}    ETA: {ByteFormat.FormatEta(transfer.EtaSeconds)}";
            row.Status.Text = transfer.StatusText;
            var finished = transfer.Phase.IsTerminal();
            row.Cancel.Visibility = finished ? Visibility.Collapsed : Visibility.Visible;
            row.Dismiss.Visibility = finished ? Visibility.Visible : Visibility.Collapsed;
            row.Reveal.Visibility = transfer.CanReveal ? Visibility.Visible : Visibility.Collapsed;
        }

        var showProgress = mode == "files" && section == "nearby" && model.Transfers.Count > 0;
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
        public required Button Dismiss { get; init; }
        public required Button Reveal { get; init; }

        public static ProgressRow Create(Guid id, RoutedEventHandler cancel, RoutedEventHandler dismiss, RoutedEventHandler reveal)
        {
            var name = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.WrapWholeWords };
            var bar = new ProgressBar { Maximum = 100 };
            var bytes = new TextBlock();
            var speed = new TextBlock();
            var status = new TextBlock();
            var button = new Button { Content = "Cancel", Tag = id };
            button.Click += cancel;
            var close = new Button { Content = "\u00D7", Tag = id, Visibility = Visibility.Collapsed, Padding = new Thickness(10, 2, 10, 2) };
            close.Click += dismiss;
            var header = new Grid { ColumnSpacing = 10 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            // A document glyph on a small accent tile, as each transfer row on the Mac starts with the file's icon.
            var icon = new Border
            {
                Width = 28,
                Height = 28,
                CornerRadius = new CornerRadius(6),
                Background = (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"],
                VerticalAlignment = VerticalAlignment.Center,
                Child = new FontIcon
                {
                    Glyph = "\uE8A5",
                    FontSize = 14,
                    Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                },
            };
            header.Children.Add(icon);
            Grid.SetColumn(name, 1);
            header.Children.Add(name);
            Grid.SetColumn(close, 2);
            header.Children.Add(close);
            var panel = new StackPanel { Spacing = 4 };
            panel.Children.Add(header);
            panel.Children.Add(bar);
            panel.Children.Add(bytes);
            panel.Children.Add(speed);
            panel.Children.Add(status);
            panel.Children.Add(button);
            var show = new Button { Content = "Show in Explorer", Tag = id, Visibility = Visibility.Collapsed };
            show.Click += reveal;
            panel.Children.Add(show);
            return new ProgressRow
            {
                Reveal = show,
                Panel = panel,
                Name = name,
                Bar = bar,
                Bytes = bytes,
                Speed = speed,
                Status = status,
                Cancel = button,
                Dismiss = close,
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

    private void FileTabChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (syncingTabs || !windowReady)
        {
            return;
        }

        Show(ReferenceEquals(sender.SelectedItem, LogTab) ? "log" : "nearby");
    }

    private void Show(string next)
    {
        section = next;
        DeviceList.Visibility = next == "nearby" ? Visibility.Visible : Visibility.Collapsed;
        LogList.Visibility = next == "log" ? Visibility.Visible : Visibility.Collapsed;
        syncingTabs = true;
        FileTabs.SelectedItem = next == "log" ? LogTab : NearbyTab;
        syncingTabs = false;
        Render();
    }

    private void NavSelected(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (syncingNav || !windowReady)
        {
            return;
        }

        if (args.IsSettingsSelected)
        {
            settingsOpen = true;
            Render();
            return;
        }

        if (args.SelectedItem is not NavigationViewItem { Tag: string next })
        {
            return;
        }

        mode = next;
        settingsOpen = false;
        Render();
        if (next is "devices" or "device")
        {
            model.Refresh();
        }
    }

    /// Colour and Segoe glyph of each page tile. The colours are the Mac sidebar's, so both apps look alike.
    static (Windows.UI.Color Color, string Glyph) NavTile(string page) => page switch
    {
        "devices" => (Rgb(52, 199, 89), "\uEA18"),
        "device" => (Rgb(142, 142, 147), "\uE946"),
        "find" => (Rgb(255, 149, 0), "\uE767"),
        "files" => (Rgb(0, 122, 255), "\uE8AB"),
        "clipboard" => (Rgb(48, 176, 199), "\uE77F"),
        "desktop" => (Rgb(88, 86, 214), "\uE7F4"),
        "display" => (Rgb(48, 176, 199), "\uE8A7"),
        "pointer" => (Rgb(175, 82, 222), "\uE7C9"),
        "camera" => (Rgb(255, 45, 85), "\uE722"),
        "microphone" => (Rgb(255, 59, 48), "\uE720"),
        "notifications" => (Rgb(255, 59, 48), "\uEA8F"),
        "remote" => (Rgb(88, 86, 214), "\uE8B0"),
        "handoff" => (Rgb(0, 122, 255), "\uE8A7"),
        "sound" => (Rgb(255, 45, 85), "\uE767"),
        "photos" => (Rgb(255, 149, 0), "\uEB9F"),
        "contacts" => (Rgb(162, 132, 94), "\uE77B"),
        "calendar" => (Rgb(255, 59, 48), "\uE787"),
        "calls" => (Rgb(52, 199, 89), "\uE717"),
        _ => (Rgb(142, 142, 147), "\uE713"),
    };

    static Windows.UI.Color Rgb(byte r, byte g, byte b) => Windows.UI.Color.FromArgb(255, r, g, b);

    /// A white glyph on a small coloured tile, then the page name, as in the Mac sidebar.
    private static string NavGroupsFile => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "collapsed-groups.txt");

    /// Makes the group headers of the sidebar (Devices, Share, Phone) fold their pages away on a click, as
    /// the Mac sidebar does. Which groups are folded is remembered. A system header draws only plain text
    /// and takes no click, so each one is replaced by a row of its own that cannot be selected.
    private void DressNavGroups()
    {
        var collapsed = NavGroups.Read(NavGroupsFile);
        var groups = new List<(int Index, string Name, List<NavigationViewItem> Pages)>();
        for (var index = 0; index < Nav.MenuItems.Count; index++)
        {
            if (Nav.MenuItems[index] is NavigationViewItemHeader { Content: string name })
            {
                groups.Add((index, name, new List<NavigationViewItem>()));
            }
            else if (Nav.MenuItems[index] is NavigationViewItem page && groups.Count > 0)
            {
                groups[^1].Pages.Add(page);
            }
        }

        var toggles = new Dictionary<NavigationViewItem, Action>();
        foreach (var (index, name, pages) in groups)
        {
            var (row, toggle) = NavGroupRow(name, pages, collapsed);
            Nav.MenuItems[index] = row;
            toggles[row] = toggle;
        }

        // A click and Enter or Space on the row both arrive here.
        Nav.ItemInvoked += (_, args) =>
        {
            if (args.InvokedItemContainer is NavigationViewItem row && toggles.TryGetValue(row, out var toggle))
            {
                toggle();
            }
        };
    }

    private static (NavigationViewItem Row, Action Toggle) NavGroupRow(string name, List<NavigationViewItem> pages, HashSet<string> collapsed)
    {
        var label = new TextBlock
        {
            Text = name,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
        };
        var arrow = new FontIcon { FontSize = 10, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.7 };
        Grid.SetColumn(arrow, 1);
        var content = new Grid { ColumnSpacing = 8 };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.Children.Add(label);
        content.Children.Add(arrow);
        var row = new NavigationViewItem { Content = content, SelectsOnInvoked = false, Margin = new Thickness(0, 8, 0, 0) };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row, name);
        void Apply()
        {
            var folded = collapsed.Contains(name);
            arrow.Glyph = folded ? "\uE76C" : "\uE70D";
            foreach (var page in pages)
            {
                page.Visibility = folded ? Visibility.Collapsed : Visibility.Visible;
            }
        }

        void Toggle()
        {
            if (!collapsed.Remove(name))
            {
                collapsed.Add(name);
            }

            Apply();
            NavGroups.Write(NavGroupsFile, collapsed);
        }

        Apply();
        return (row, Toggle);
    }

    static void DressNavItem(NavigationViewItem item, string title, string page)
    {
        var (color, glyph) = NavTile(page);
        var light = Windows.UI.Color.FromArgb(255, (byte)(color.R + (255 - color.R) / 5), (byte)(color.G + (255 - color.G) / 5), (byte)(color.B + (255 - color.B) / 5));
        var fill = new LinearGradientBrush { StartPoint = new Windows.Foundation.Point(0, 0), EndPoint = new Windows.Foundation.Point(0, 1) };
        fill.GradientStops.Add(new GradientStop { Color = light, Offset = 0 });
        fill.GradientStops.Add(new GradientStop { Color = color, Offset = 1 });
        var tile = new Border
        {
            Width = 22,
            Height = 22,
            CornerRadius = new CornerRadius(6),
            Background = fill,
            VerticalAlignment = VerticalAlignment.Center,
            Child = new FontIcon
            {
                Glyph = glyph,
                FontSize = 13,
                Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            },
        };
        var label = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        Grid.SetColumn(label, 1);
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.Children.Add(tile);
        row.Children.Add(label);
        item.Icon = null;
        item.Content = row;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, title);
    }

    /// The Settings item exists only once the pane is built.
    private void NavLoaded(object sender, RoutedEventArgs e)
    {
        if (Nav.SettingsItem is NavigationViewItem settings)
        {
            DressNavItem(settings, "Settings", "settings");
            UiText.Translate(settings);
        }
    }

    /// Keeps the highlighted page in step when the code switches pages, for example on an incoming file.
    private void SyncNav()
    {
        object? want = settingsOpen
            ? Nav.SettingsItem
            : Nav.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(item => item.Tag as string == mode);
        if (want is null || ReferenceEquals(Nav.SelectedItem, want))
        {
            return;
        }

        syncingNav = true;
        Nav.SelectedItem = want;
        syncingNav = false;
    }

    private void RefreshCurrent(object sender, RoutedEventArgs e)
    {
        switch (mode)
        {
            case "desktop":
                desktop.Refresh();
                break;
            case "display":
                display.Desktop.Refresh();
                ThreadPool.QueueUserWorkItem(_ => display.CheckDriver());
                break;
            default:
                model.Refresh();
                break;
        }
    }

    private void DeviceSelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingSend)
        {
            return;
        }

        model.Select(DeviceList.SelectedItem as NearbyDevice);
    }

    /// File transfer lists only confirmed devices. The rest wait on the Confirm devices page.
    private void SyncSendDevices()
    {
        var incoming = model.Devices.Where(item => item.Trust == TrustState.Trusted).ToList();
        if (incoming.Count == sendDevices.Count && incoming.Select((item, index) => ReferenceEquals(item, sendDevices[index])).All(same => same))
        {
            return;
        }

        syncingSend = true;
        try
        {
            sendDevices.Clear();
            foreach (var item in incoming)
            {
                sendDevices.Add(item);
            }

            DeviceList.SelectedItem = sendDevices.FirstOrDefault(item => item.DeviceId == model.Selected?.DeviceId);
        }
        finally
        {
            syncingSend = false;
        }
    }

    private void SaveName(object sender, RoutedEventArgs e) => model.Rename(NameBox.Text);

    private const string FeedbackMail = "nexus_app_feedback@proton.me";

    /// The version from Directory.Build.props, as 1.0.0: the fourth part of the assembly version is always 0.
    private static string AppVersion => typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "?";

    /// Settings › Feedback: a mail to the Nexus address in the default mail app, with the version and Windows build.
    private async void WriteFeedback(object sender, RoutedEventArgs e)
    {
        var body = $"\n\n—\nNexus {AppVersion}, {Environment.OSVersion.VersionString}";
        var uri = new Uri($"mailto:{FeedbackMail}?subject={Uri.EscapeDataString("Nexus feedback (Windows)")}&body={Uri.EscapeDataString(body)}");
        bool opened;
        try { opened = await Windows.System.Launcher.LaunchUriAsync(uri); }
        catch { opened = false; }
        if (!opened)
        {
            CopyFeedbackAddress(sender, e);
            FeedbackNote.Text = L.T("No mail app opened. The address is copied, paste it into your mail.");
            FeedbackNote.Visibility = Visibility.Visible;
        }
    }

    // Service names, the same in every language.
    private const string BoostyName = "Boosty";
    private const string TributeName = "Tribute";
    private const string BoostyUrl = "https://boosty.to/un1u6ky/donate";
    private const string TributeUrl = "https://web.tribute.tg/d/UwQ";

    private void OpenBoosty(object sender, RoutedEventArgs e) => OpenDonatePage(BoostyUrl);

    private void OpenTribute(object sender, RoutedEventArgs e) => OpenDonatePage(TributeUrl);

    /// Settings › About: a donation page in the default browser. When nothing opens, the link is shown to copy by hand.
    private async void OpenDonatePage(string url)
    {
        bool opened;
        try { opened = await Windows.System.Launcher.LaunchUriAsync(new Uri(url)); }
        catch { opened = false; }
        DonateNote.Text = opened ? "" : L.F("Couldn't open the page. The link is {0}", url);
        DonateNote.Visibility = opened ? Visibility.Collapsed : Visibility.Visible;
    }

    private void CopyFeedbackAddress(object sender, RoutedEventArgs e)
    {
        var data = new DataPackage();
        data.SetText(FeedbackMail);
        Clipboard.SetContent(data);
        CopyFeedbackButton.Content = L.T("Address copied");
    }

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

    private bool splitting;
    private bool paneResizing;
    private const double PaneMin = 180;
    private const double PaneMax = 420;

    private static string PaneWidthFile => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "pane-width.txt");

    private void LoadPaneWidth()
    {
        try
        {
            if (File.Exists(PaneWidthFile) && double.TryParse(File.ReadAllText(PaneWidthFile), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var width))
            {
                SetPaneWidth(width);
            }
        }
        catch (Exception)
        {
        }
    }

    private void SetPaneWidth(double width)
    {
        width = Math.Round(Math.Clamp(width, PaneMin, PaneMax));
        Nav.OpenPaneLength = width;
        PaneHandle.Margin = new Thickness(width - 4, 0, 0, 0);
    }

    private void PaneHandlePressed(object sender, PointerRoutedEventArgs e)
    {
        paneResizing = true;
        PaneHandle.CapturePointer(e.Pointer);
    }

    private void PaneHandleMoved(object sender, PointerRoutedEventArgs e)
    {
        if (paneResizing)
        {
            SetPaneWidth(e.GetCurrentPoint(Root).Position.X);
        }
    }

    private void PaneHandleReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!paneResizing)
        {
            return;
        }

        paneResizing = false;
        SetPaneWidth(e.GetCurrentPoint(Root).Position.X);
        PaneHandle.ReleasePointerCapture(e.Pointer);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(PaneWidthFile)!);
            File.WriteAllText(PaneWidthFile, Nav.OpenPaneLength.ToString(System.Globalization.CultureInfo.InvariantCulture));
        }
        catch (Exception)
        {
        }
    }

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

        sideWidth = Math.Clamp(e.GetCurrentPoint(Body).Position.X, 240, 640);
        SideColumn.Width = new GridLength(sideWidth);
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

    private async void ChooseSaveFolder(object sender, RoutedEventArgs e)
    {
        var picker = new FolderPicker();
        picker.SuggestedStartLocation = PickerLocationId.Downloads;
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var folder = await picker.PickSingleFolderAsync();
        if (folder is null)
        {
            return;
        }

        model.SaveDirectory = folder.Path;
        RefreshSaveFolder();
    }

    private void RefreshSaveFolder()
    {
        var path = model.SaveDirectory;
        if (string.IsNullOrWhiteSpace(path))
        {
            path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }

        SaveFolderPath.Text = path;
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

    private async void PasteFiles(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (Root.XamlRoot is not null && FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox)
        {
            return;
        }

        if (mode != "files" || model.Selected is not { CanSendFiles: true, Trust: TrustState.Trusted })
        {
            return;
        }

        var paths = CopiedFiles();
        if (paths.Length == 0)
        {
            return;
        }

        args.Handled = true;
        await model.SendAsync(paths);
    }

    private void CancelOne(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: Guid id })
        {
            model.CancelTransfer(id);
        }
    }

    private void RevealOne(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: Guid id } && model.Transfers.FirstOrDefault(item => item.Id == id) is { CanReveal: true } transfer)
        {
            SavedFiles.Reveal(transfer.SavedPaths);
        }
    }

    private void DismissOne(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: Guid id })
        {
            model.DismissTransfer(id);
        }
    }

    private void BlockSelected(object sender, RoutedEventArgs e)
    {
        if (model.Selected is not null)
        {
            model.Block(model.Selected.DeviceId);
        }
    }


    private async Task<bool> ShowPairingAsync(PairingPrompt prompt)
    {
        if (!AppWindow.IsVisible)
        {
            AppWindow.Show();
            Activate();
        }

        var status = new TextBlock { TextWrapping = TextWrapping.WrapWholeWords };
        var body = new StackPanel { Spacing = 8 };
        if (prompt.Code.Length > 0)
        {
            body.Children.Add(new TextBlock
            {
                Text = prompt.Code,
                FontSize = 40,
                FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Consolas"),
                IsTextSelectionEnabled = true,
            });
            body.Children.Add(new TextBlock
            {
                Text = $"{prompt.DeviceName} shows a code too. Allow only if both codes match: another device on this network can take the same name.\nKey fingerprint {prompt.FingerprintHex}\n\nAllow asks for Windows Hello.",
                TextWrapping = TextWrapping.WrapWholeWords,
            });
        }
        else
        {
            body.Children.Add(new TextBlock
            {
                Text = $"Allow this {prompt.Platform} device?\nKey fingerprint {prompt.FingerprintHex}\n\nAllow asks for Windows Hello.",
                TextWrapping = TextWrapping.WrapWholeWords,
            });
        }
        body.Children.Add(status);
        var dialog = new ContentDialog
        {
            Title = $"{prompt.DeviceName} wants to connect",
            Content = body,
            PrimaryButtonText = "Allow",
            CloseButtonText = "Reject",
            XamlRoot = Content.XamlRoot,
            DefaultButton = ContentDialogButton.Close,
        };
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            args.Cancel = true;
            var deferral = args.GetDeferral();
            try
            {
                var decision = await DeviceApproval.Confirm(L.F("Allow {0} to pair with this PC.", prompt.DeviceName), WindowNative.GetWindowHandle(this));
                if (decision.Confirmed)
                {
                    args.Cancel = false;
                    return;
                }

                status.Text = decision.Message is { } message ? L.T(message) : "";
            }
            finally
            {
                deferral.Complete();
            }
        };
        var result = await ShowOneAsync(dialog);
        return result == ContentDialogResult.Primary;
    }

    private async Task<IncomingDecision> ShowIncomingAsync(IncomingOffer offer)
    {
        mode = "files";
        settingsOpen = false;
        Show("nearby");
        if (!AppWindow.IsVisible)
        {
            AppWindow.Show();
        }

        BringForward();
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
        // The sender may withdraw the offer while it waits behind another dialog or while it is up.
        var result = await ShowOneAsync(dialog, () => model.Offers.Showing(offer.TransferId, () => DispatcherQueue.TryEnqueue(dialog.Hide)));
        return new IncomingDecision
        {
            Accepted = result == ContentDialogResult.Primary,
            Directory = model.SaveDirectory,
        };
    }

    void BringForward()
    {
        var hwnd = WindowNative.GetWindowHandle(this);
        var foreground = GetForegroundWindow();
        var foregroundThread = GetWindowThreadProcessId(foreground, out _);
        var targetThread = GetWindowThreadProcessId(hwnd, out _);
        var attached = foregroundThread != 0 && targetThread != 0 && foregroundThread != targetThread && AttachThreadInput(foregroundThread, targetThread, true);
        ShowWindow(hwnd, 5);
        SetForegroundWindow(hwnd);
        if (attached)
        {
            AttachThreadInput(foregroundThread, targetThread, false);
        }

        Activate();
    }

    private static string Subtitle(NearbyDevice device)
    {
        var parts = new List<string> { device.Platform.ToWire() };
        if (device.Transports.Contains(TransportKind.LocalNetwork)) parts.Add("LAN");
        if (device.Transports.Contains(TransportKind.Bluetooth)) parts.Add("BLE");
        if (device.Trust == TrustState.Trusted) parts.Add("Trusted");
        if (device.Trust == TrustState.Blocked) parts.Add("Blocked");
        if (!device.Online) parts.Add("Offline");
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
                <Grid Padding="0,8" ColumnSpacing="12">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="*" />
                    </Grid.ColumnDefinitions>
                    <Grid Width="36" Height="36" VerticalAlignment="Center">
                        <Ellipse Fill="{Binding Platform, Converter={StaticResource PlatformLook}, ConverterParameter=brush}" Opacity="{Binding TileOpacity}" />
                        <FontIcon Glyph="{Binding Platform, Converter={StaticResource PlatformLook}}" FontSize="17" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center" />
                        <Ellipse Width="11" Height="11" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,-1,-1"
                                 Fill="#34C759" Stroke="{ThemeResource SolidBackgroundFillColorBaseBrush}" StrokeThickness="2" Opacity="{Binding OnlineDot}" />
                    </Grid>
                    <StackPanel Grid.Column="1" VerticalAlignment="Center">
                        <TextBlock Text="{Binding DeviceName}" TextTrimming="CharacterEllipsis" Style="{StaticResource BodyStrongTextBlockStyle}" />
                        <TextBlock Text="{Binding Caption}" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis" />
                    </StackPanel>
                </Grid>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }


    private void RenderDesktop()
    {
        SectionCaption.Text = mode switch
        {
            "desktop" => "Remote desktop",
            "display" => "Virtual display",
            "clipboard" => "Clipboard sync",
            "pointer" => "Shared pointer",
            "camera" => "Remote camera",
            "microphone" => "Remote audio",
            "devices" => "Confirm devices",
            "device" => "Device info",
            "find" => "Find device",
            "notifications" => "Notifications",
            "remote" => "Remote control",
            "handoff" => "Activity handoff",
            "sound" => "Sound on phone",
            "photos" => "Photos",
            "contacts" => "Contacts",
            "calendar" => "Calendar",
            "calls" => "Calls & Messages",
            _ => "File transfer",
        };
        SyncDesktopPeers();
        DesktopStatus.Text = desktop.Status;
        if (desktop.Status == "The other computer stopped sharing.")
        {
            if (!desktopStoppedOpen)
            {
                desktopStoppedOpen = true;
                _ = ShowDesktopStoppedAsync();
            }
        }
        else
        {
            desktopStoppedOpen = false;
        }
        ShareButton.Visibility = desktop.Sharing ? Visibility.Collapsed : Visibility.Visible;
        StopShareButton.Visibility = desktop.Sharing ? Visibility.Visible : Visibility.Collapsed;
        var peer = desktopPeers.FirstOrDefault(item => item.Id == selectedDesktop);
        DesktopEmpty.Visibility = mode == "desktop" && peer is null ? Visibility.Visible : Visibility.Collapsed;
        DesktopPeerPanel.Visibility = mode == "desktop" && peer is not null ? Visibility.Visible : Visibility.Collapsed;
        if (peer is not null)
        {
            DesktopPeerName.Text = peer.Name;
            DesktopPeerHost.Text = $"On the local network · {peer.Host}";
            ViewButton.IsEnabled = !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0;
        }

        RenderDisplay();
        SyncClipboard();
        SyncPointer();
    }

    private void RenderDisplay()
    {
        SyncDisplayPeers();
        var host = display.Desktop;
        DisplayStatus.Text = host.Status;
        var driverReady = display.DriverInstalled && !display.DriverOutdated;
        DisplayInstallButton.Content = display.Installing ? "Installing…" : display.DriverOutdated ? "Update driver" : "Install driver";
        DisplayInstallButton.IsEnabled = !display.Installing;
        DisplayInstallButton.Visibility = driverReady ? Visibility.Collapsed : Visibility.Visible;
        DisplayDriverHint.Visibility = driverReady ? Visibility.Collapsed : Visibility.Visible;
        DisplayDriverHint.Text = display.DriverHint;
        DisplayOfferButton.Visibility = host.Sharing ? Visibility.Collapsed : Visibility.Visible;
        DisplayOfferButton.IsEnabled = driverReady;
        DisplayStopButton.Visibility = host.Sharing ? Visibility.Visible : Visibility.Collapsed;
        var peer = displayPeers.FirstOrDefault(item => item.Id == selectedDisplay);
        DisplayEmpty.Visibility = mode == "display" && peer is null ? Visibility.Visible : Visibility.Collapsed;
        DisplayPeerPanel.Visibility = mode == "display" && peer is not null ? Visibility.Visible : Visibility.Collapsed;
        if (peer is not null)
        {
            DisplayPeerName.Text = peer.Name;
            DisplayPeerHost.Text = $"On the local network · {peer.Host}";
            UseDisplayButton.IsEnabled = !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0;
        }
    }

    private void SyncDisplayPeers()
    {
        display.Desktop.SetComputers(model.Devices
            .Where(device => device.Trust == TrustState.Trusted)
            .Select(device => new DesktopComputer
            {
                Id = device.DeviceId,
                Name = device.DeviceName,
                Host = device.Lan?.Host ?? "",
                Online = device.Online,
                Phone = device.Platform is DevicePlatform.Ios or DevicePlatform.Android,
            })
            .ToArray());
        var incoming = display.Desktop.Peers;
        if (incoming.Count == displayPeers.Count && incoming.Zip(displayPeers).All(pair => pair.First.Id == pair.Second.Id && pair.First.Host == pair.Second.Host && pair.First.Name == pair.Second.Name))
        {
            return;
        }

        syncingDisplay = true;
        try
        {
            displayPeers.Clear();
            foreach (var item in incoming)
            {
                displayPeers.Add(item);
            }

            if (selectedDisplay is Guid selected && displayPeers.All(item => item.Id != selected))
            {
                selectedDisplay = null;
            }

            DisplayList.SelectedItem = displayPeers.FirstOrDefault(item => item.Id == selectedDisplay);
        }
        finally
        {
            syncingDisplay = false;
        }
    }

    private void DisplaySelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingDisplay)
        {
            return;
        }

        if (DisplayList.SelectedItem is DesktopPeer peer)
        {
            selectedDisplay = peer.Id;
        }

        Render();
    }

    private void DisplayRateChanged(object sender, SelectionChangedEventArgs e)
    {
        if (DisplayRateBox is null)
        {
            return;
        }

        display.SetFrameRate(DisplayRateBox.SelectedIndex == 0 ? 60 : 120);
    }

    private void InstallDisplayDriver(object sender, RoutedEventArgs e) => _ = display.InstallDriverAsync();

    private void OfferDisplay(object sender, RoutedEventArgs e)
    {
        var name = string.IsNullOrWhiteSpace(model.DeviceName) ? Environment.MachineName : model.DeviceName;
        display.Offer(model.LocalId, name);
    }

    private void StopDisplay(object sender, RoutedEventArgs e) => display.Stop();

    private void UseDisplay(object sender, RoutedEventArgs e)
    {
        var peer = displayPeers.FirstOrDefault(item => item.Id == selectedDisplay);
        if (peer is null || string.IsNullOrWhiteSpace(peer.Host) || peer.Port == 0)
        {
            return;
        }

        // The monitor this window is on, in pixels.
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        var bounds = area.OuterBounds;
        display.Use(peer, new DesktopDisplay(bounds.X, bounds.Y, bounds.Width, bounds.Height, area.IsPrimary, "This screen"));
    }

    private async Task ShowDisplayHelloAsync(string name)
    {
        if (displayHelloOpen || Content.XamlRoot is null)
        {
            return;
        }

        displayHelloOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                Title = $"{name} wants to be a display of this PC",
                Content = "Allow this only if you recognize the computer. It will show a new display of this PC and control the pointer. This computer can connect again without asking.",
                PrimaryButtonText = "Allow",
                CloseButtonText = "Reject",
                XamlRoot = Content.XamlRoot,
                DefaultButton = ContentDialogButton.Close,
            };
            var result = await ShowOneAsync(dialog);
            if (result == ContentDialogResult.Primary)
            {
                display.Desktop.Allow();
            }
            else
            {
                display.Desktop.Reject();
            }
        }
        finally
        {
            displayHelloOpen = false;
        }
    }

    private void FindSelected(object sender, SelectionChangedEventArgs e) => Render();

    private void PlayFind(object sender, RoutedEventArgs e)
    {
        if (FindList.SelectedItem is FindPeer peer)
        {
            model.PlayFind(peer.Id);
        }
    }

    /// Stops the sound another device started on this PC.
    private void StopFindHere(object sender, RoutedEventArgs e)
    {
        FindTone.Stop();
    }

    private void ShowFindPlaying()
    {
        FindPlayingBar.IsOpen = FindTone.Playing;
    }

    private void StopFind(object sender, RoutedEventArgs e)
    {
        if (FindList.SelectedItem is FindPeer peer)
        {
            model.StopFind(peer.Id);
        }
    }

    private void RenderDevice()
    {
        if (mode != "device")
        {
            return;
        }

        DeviceCards.Children.Clear();
        foreach (var card in model.DeviceCards())
        {
            DeviceCards.Children.Add(DeviceInfoCard(card));
        }

        UiText.Translate(DeviceCards);
    }

    /// One device on the Device info page: the platform mark, the name, the battery on the right, and the
    /// model and the system under a thin line. A device with no details yet shows one line instead.
    private static Border DeviceInfoCard(DeviceCard card)
    {
        var secondary = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        var mark = new Grid { Width = 40, Height = 40, VerticalAlignment = VerticalAlignment.Center };
        mark.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse { Fill = PlatformLook.BrushFor(card.Platform) });
        mark.Children.Add(new FontIcon
        {
            Glyph = PlatformLook.Glyph(card.Platform),
            FontSize = 17,
            Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });

        var name = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        name.Children.Add(new TextBlock { Text = card.Title, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextTrimming = TextTrimming.CharacterEllipsis });
        var caption = string.Join(" · ", new[] { PlatformName(card.Platform), L.T(card.Caption) }.Where(part => part.Length > 0));
        name.Children.Add(new TextBlock { Text = caption, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], Foreground = secondary, TextTrimming = TextTrimming.CharacterEllipsis });

        var header = new Grid { ColumnSpacing = 12 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(mark);
        Grid.SetColumn(name, 1);
        header.Children.Add(name);

        var body = new StackPanel { Spacing = 12 };
        body.Children.Add(header);
        if (card.Note.Length > 0)
        {
            body.Children.Add(new TextBlock { Text = card.Note, Foreground = secondary, TextWrapping = TextWrapping.WrapWholeWords });
        }
        else
        {
            var battery = DeviceBattery(card.Percent, card.State);
            Grid.SetColumn(battery, 2);
            header.Children.Add(battery);
            body.Children.Add(new Border { Height = 1, Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"] });
            var facts = new Grid { ColumnSpacing = 24 };
            facts.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            facts.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            facts.Children.Add(DeviceFact("Model", card.Model));
            var system = DeviceFact("Operating system", card.SystemName);
            Grid.SetColumn(system, 1);
            facts.Children.Add(system);
            body.Children.Add(facts);
        }

        return new Border
        {
            Child = body,
            Padding = new Thickness(16),
            CornerRadius = new CornerRadius(8),
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
        };
    }

    /// The battery of a device at the right of its card: the picture and the percent, the state under them.
    /// Red at 20% or less with no charger, green while charging.
    private static StackPanel DeviceBattery(int? percent, string state)
    {
        var secondary = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        var tint = WindowsBattery.Low(percent, state)
            ? (Brush)Application.Current.Resources["SystemFillColorCriticalBrush"]
            : state == "charging"
                ? (Brush)Application.Current.Resources["SystemFillColorSuccessBrush"]
                : (Brush)Application.Current.Resources["TextFillColorPrimaryBrush"];
        var level = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
        var glyph = WindowsBattery.Glyph(percent, state);
        if (glyph.Length > 0)
        {
            level.Children.Add(new FontIcon { Glyph = glyph, FontSize = 20, Foreground = tint, VerticalAlignment = VerticalAlignment.Center });
        }

        if (percent is int value && glyph.Length > 0)
        {
            level.Children.Add(new TextBlock { Text = $"{value}%", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], Foreground = tint, VerticalAlignment = VerticalAlignment.Center });
        }

        var panel = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        if (level.Children.Count > 0)
        {
            panel.Children.Add(level);
        }

        panel.Children.Add(new TextBlock
        {
            Text = WindowsBattery.StateName(state),
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = secondary,
            HorizontalAlignment = HorizontalAlignment.Right,
        });
        return panel;
    }

    private static StackPanel DeviceFact(string label, string value)
    {
        var panel = new StackPanel { Spacing = 2 };
        panel.Children.Add(new TextBlock
        {
            Text = label,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
        panel.Children.Add(new TextBlock { Text = value.Length > 0 ? value : "—", TextWrapping = TextWrapping.WrapWholeWords, IsTextSelectionEnabled = true });
        return panel;
    }

    private void RenderTrust()
    {
        if (mode != "devices")
        {
            devicesShown = "";
            return;
        }

        DevicesStatus.Text = model.StatusMessage;
        DevicesStatus.Visibility = string.IsNullOrEmpty(model.StatusMessage) ? Visibility.Collapsed : Visibility.Visible;
        var waiting = model.Devices
            .Where(item => item.Trust == TrustState.Unknown && item.Online)
            .OrderBy(item => item.DeviceName, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var confirmed = model.Trusted
            .Where(record => record.State == TrustState.Trusted)
            .OrderBy(record => record.DeviceName, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var blocked = model.Trusted
            .Where(record => record.State == TrustState.Blocked)
            .OrderBy(record => record.DeviceName, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var shown = string.Join("|", waiting.Select(item => $"w{item.DeviceId}{item.DeviceName}{item.CanSendFiles}{string.Join(",", Reach(item))}"))
            + string.Join("|", confirmed.Select(record => $"c{record.DeviceId}{record.DeviceName}{Online(record.DeviceId)}{string.Join(",", Reach(model.Devices.FirstOrDefault(item => item.DeviceId == record.DeviceId)))}{hub.Presence.Label(record.DeviceId)}"))
            + string.Join("|", blocked.Select(record => $"b{record.DeviceId}{record.DeviceName}"))
            + model.Trusting;
        if (shown == devicesShown)
        {
            return;
        }

        devicesShown = shown;
        DevicesPanel.Children.Clear();
        DevicesPanel.Children.Add(SectionTitle("Waiting"));
        if (waiting.Length == 0)
        {
            DevicesPanel.Children.Add(Note("Devices on this network that still need confirmation show up here."));
        }

        foreach (var item in waiting)
        {
            var confirm = new Button
            {
                Content = model.Trusting == item.DeviceId ? "Waiting" : "Confirm",
                Style = (Style)Application.Current.Resources["AccentButtonStyle"],
                IsEnabled = item.CanSendFiles && model.Trusting is null,
            };
            var id = item.DeviceId;
            confirm.Click += (_, _) => model.TrustDevice(id);
            DevicesPanel.Children.Add(Card(item.DeviceName, $"{PlatformName(item.Platform)} · {Presence(item)}", confirm));
        }

        DevicesPanel.Children.Add(SectionTitle("Confirmed"));
        if (confirmed.Length == 0)
        {
            DevicesPanel.Children.Add(Note("Confirmed devices can be used from the other pages."));
        }

        foreach (var record in confirmed)
        {
            var id = record.DeviceId;
            var remove = new Button { Content = "Remove" };
            remove.Click += (_, _) => model.RemoveTrusted(id);
            var block = new Button { Content = "Block" };
            block.Click += (_, _) => model.Block(id);
            var reach = Online(id) ? Reach(model.Devices.FirstOrDefault(item => item.DeviceId == id)) : new List<string>();
            var caption = string.Join(" · ", reach.Prepend(PlatformName(record.Platform))) + (Online(id) ? " · Online" : " · Offline");
            if (Online(id) && hub.Presence.Label(id) is { Length: > 0 } presence)
            {
                caption += " · " + presence;
            }
            DevicesPanel.Children.Add(Card(record.DeviceName, caption, remove, block));
        }

        DevicesPanel.Children.Add(SectionTitle("Blocked"));
        if (blocked.Length == 0)
        {
            DevicesPanel.Children.Add(Note("Blocked devices stay off the other pages."));
        }

        foreach (var record in blocked)
        {
            var id = record.DeviceId;
            var unblock = new Button { Content = "Unblock" };
            unblock.Click += (_, _) => model.RemoveTrusted(id);
            var name = string.IsNullOrWhiteSpace(record.DeviceName) ? "Blocked device" : record.DeviceName;
            DevicesPanel.Children.Add(Card(name, PlatformName(record.Platform), unblock));
        }

        UiText.Translate(DevicesPanel);
    }

    private bool Online(Guid id) => model.Devices.Any(item => item.DeviceId == id && item.Online);

    private static TextBlock SectionTitle(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"],
        Margin = new Thickness(0, 8, 0, 0),
    };

    private static TextBlock Note(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.WrapWholeWords,
        Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
    };

    private static Border Card(string title, string caption, params Button[] actions)
    {
        var text = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(new TextBlock { Text = title, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.WrapWholeWords });
        text.Children.Add(new TextBlock
        {
            Text = caption,
            TextWrapping = TextWrapping.WrapWholeWords,
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        foreach (var action in actions)
        {
            buttons.Children.Add(action);
        }

        var row = new Grid { ColumnSpacing = 16 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(text);
        Grid.SetColumn(buttons, 1);
        row.Children.Add(buttons);
        return new Border
        {
            Child = row,
            Padding = new Thickness(16),
            CornerRadius = new CornerRadius(8),
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"],
            BorderThickness = new Thickness(1),
        };
    }

    private static string PlatformName(DevicePlatform platform) => platform switch
    {
        DevicePlatform.Macos => "Mac",
        DevicePlatform.Windows => "Windows",
        DevicePlatform.Ios => "iPhone",
        DevicePlatform.Android => "Android",
        DevicePlatform.Linux => "Linux",
        _ => "Computer",
    };

    private static string Presence(NearbyDevice device)
    {
        var parts = Reach(device);
        parts.Add(device.Online ? "Online" : "Offline");
        return string.Join(" · ", parts);
    }

    /// How a device is reached now, as the phones show it: LAN, BLE, or both. Empty when it is not in sight.
    private static List<string> Reach(NearbyDevice? device)
    {
        var parts = new List<string>();
        if (device is null)
        {
            return parts;
        }

        if (device.Transports.Contains(TransportKind.LocalNetwork)) parts.Add("LAN");
        if (device.Transports.Contains(TransportKind.Bluetooth)) parts.Add("BLE");
        return parts;
    }

    private void RenderFind()
    {
        var peer = FindList.SelectedItem as FindPeer;
        var show = mode == "find" && peer is not null;
        FindEmpty.Visibility = mode == "find" && peer is null ? Visibility.Visible : Visibility.Collapsed;
        FindPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        if (peer is not null)
        {
            FindPeerName.Text = peer.Name;
        }
    }

    private void RenderPhone()
    {
        SyncPhones(cameraPhones, CameraList, phone.CameraSelection);
        SyncPhones(microphonePhones, MicrophoneList, phone.AudioSelection);
        var phones = phone.Phones;
        var cameraPhone = phones.FirstOrDefault(item => item.DeviceId == phone.CameraSelection) ?? (phones.Count == 1 ? phones[0] : null);
        var audioPhone = phones.FirstOrDefault(item => item.DeviceId == phone.AudioSelection) ?? (phones.Count == 1 ? phones[0] : null);
        CameraEmpty.Visibility = cameraPhone is null ? Visibility.Visible : Visibility.Collapsed;
        CameraPanel.Visibility = cameraPhone is null ? Visibility.Collapsed : Visibility.Visible;
        MicrophoneEmpty.Visibility = audioPhone is null ? Visibility.Visible : Visibility.Collapsed;
        MicrophonePanel.Visibility = audioPhone is null ? Visibility.Collapsed : Visibility.Visible;
        if (cameraPhone is not null)
        {
            CameraPhoneName.Text = cameraPhone.DeviceName;
            CameraConnectionText.Text = L.F("Connection: {0}", L.T(phone.CameraConnection));
            CameraStateText.Text = L.T(phone.CameraState);
            CameraNotice.Text = phone.Notice;
            CameraStartButton.IsEnabled = phone.CanStartCamera;
            CameraStopButton.IsEnabled = phone.CanStopCamera;
        }

        if (audioPhone is not null)
        {
            MicrophonePhoneName.Text = audioPhone.DeviceName;
            MicrophoneConnectionText.Text = L.F("Connection: {0}", L.T(phone.AudioConnection));
            var input = phone.Sound.SystemInput;
            MicrophoneStateText.Text = input.Length == 0 ? L.T(phone.MicrophoneState) : $"{L.T(phone.MicrophoneState)}\n{L.F("System input: {0}", input)}";
            MicrophoneNotice.Text = phone.Notice;
            MicrophoneStartButton.IsEnabled = phone.CanStartAudio;
            MicrophoneStopButton.IsEnabled = phone.CanStopAudio;
            ShowMicrophoneLevel(microphoneLevel);
        }

        var cameraOn = phone.CameraConnection == "Connected";
        CameraHost.Visibility = cameraOn && cameraPreview ? Visibility.Visible : Visibility.Collapsed;
        CameraPreviewNote.Visibility = cameraOn && !cameraPreview ? Visibility.Visible : Visibility.Collapsed;
        CameraPreviewButton.IsEnabled = cameraOn;
        CameraPreviewButton.Content = cameraPreview ? "Hide preview" : "Show preview";
        if (cameraOn)
        {
            cameraLive = true;
            PlaceCamera();
        }
        else if (cameraLive)
        {
            cameraLive = false;
            camera.Reset();
        }
    }

    private void SyncPhones(ObservableCollection<PhoneRow> rows, ListView list, Guid? selected)
    {
        var incoming = phone.Phones;
        syncingPhones = true;
        try
        {
            for (var index = rows.Count - 1; index >= 0; index--)
            {
                if (incoming.All(item => item.DeviceId != rows[index].Id))
                {
                    rows.RemoveAt(index);
                }
            }

            foreach (var item in incoming)
            {
                var current = rows.FirstOrDefault(row => row.Id == item.DeviceId);
                if (current is null)
                {
                    rows.Add(new PhoneRow { Id = item.DeviceId, Name = item.DeviceName });
                }
                else if (current.Name != item.DeviceName)
                {
                    var index = rows.IndexOf(current);
                    rows[index] = new PhoneRow { Id = item.DeviceId, Name = item.DeviceName };
                }
            }

            var pick = selected ?? (rows.Count == 1 ? rows[0].Id : (Guid?)null);
            list.SelectedItem = pick is Guid id ? rows.FirstOrDefault(row => row.Id == id) : null;
        }
        finally
        {
            syncingPhones = false;
        }
    }

    private void CameraSelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingPhones || CameraList.SelectedItem is not PhoneRow row)
        {
            return;
        }

        phone.SelectCamera(row.Id);
    }

    private void MicrophoneSelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingPhones || MicrophoneList.SelectedItem is not PhoneRow row)
        {
            return;
        }

        phone.SelectAudio(row.Id);
    }

    private void StartCamera(object sender, RoutedEventArgs e) => phone.StartCamera();

    // The preview in this window is off until asked for. The camera keeps running for apps that use Nexus Camera.
    private void ToggleCameraPreview(object sender, RoutedEventArgs e)
    {
        cameraPreview = !cameraPreview;
        camera.SetPreview(cameraPreview);
        Render();
    }

    private void StopCamera(object sender, RoutedEventArgs e) => phone.StopCamera();

    private void StartMicrophone(object sender, RoutedEventArgs e) => phone.StartAudio();

    private void StopMicrophone(object sender, RoutedEventArgs e) => phone.StopAudio();

    private void FitCamera(object sender, SizeChangedEventArgs e) => PlaceCamera();

    private void PlaceCamera()
    {
        var videoW = phone.CameraWidth;
        var videoH = phone.CameraHeight;
        var slotW = CameraHost.ActualWidth;
        var slotH = CameraHost.ActualHeight;
        if (videoW <= 0 || videoH <= 0 || slotW <= 0 || slotH <= 0)
        {
            return;
        }

        var scale = Math.Min(slotW / videoW, slotH / videoH);
        var dipW = videoW * scale;
        var dipH = videoH * scale;
        CameraView.Width = dipW;
        CameraView.Height = dipH;
        var pixelsX = CameraView.CompositionScaleX;
        var pixelsY = CameraView.CompositionScaleY;
        if (pixelsX < 0.5)
        {
            pixelsX = 1;
        }

        if (pixelsY < 0.5)
        {
            pixelsY = 1;
        }

        camera.SetView((int)Math.Round(dipW * pixelsX), (int)Math.Round(dipH * pixelsY));
    }

    void AttachCamera(IntPtr chain) => CameraView.As<ISwapChainPanelNative>().SetSwapChain(chain);

    private void LevelTrackSized(object sender, SizeChangedEventArgs e) => ShowMicrophoneLevel(microphoneLevel);

    private void ShowMicrophoneLevel(double level)
    {
        microphoneLevel = Math.Clamp(level, 0, 1);
        var width = LevelTrack.ActualWidth * microphoneLevel;
        LevelFill.Width = double.IsFinite(width) ? width : 0;
        LevelFill.Background = microphoneLevel > 0.85
            ? levelLoudBrush ??= new SolidColorBrush(Microsoft.UI.Colors.Red)
            : levelBrush ??= new SolidColorBrush(Microsoft.UI.Colors.Green);
    }

    private SolidColorBrush? levelBrush;
    private SolidColorBrush? levelLoudBrush;


    private void PointerEnabledChanged(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        SavePointerSwitch();
        if (!PointerEnabled.IsOn)
        {
            KeyboardEnabled.IsOn = false;
        }

        Render();
    }

    private void KeyboardEnabledChanged(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        SaveKeyboardSwitch();
        pointer.SetKeyboard(PointerEnabled.IsOn && KeyboardEnabled.IsOn);
    }

    private void PointerSelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingPointer || PointerList.SelectedItem is not PointerPeer peer)
        {
            return;
        }

        selectedPointer = peer.Id;
        pointer.SetTarget(peer.Id);
        ShowPointerPanel();
    }

    private static string PointerSwitchPath()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "shared-pointer.txt");
    }

    private static string KeyboardSwitchPath()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "shared-keyboard.txt");
    }

    private void LoadPointerSwitch()
    {
        try
        {
            if (File.ReadAllText(PointerSwitchPath()).Trim() == "on")
            {
                PointerEnabled.IsOn = true;
            }
        }
        catch (Exception)
        {
        }
    }

    private void SavePointerSwitch()
    {
        try
        {
            var path = PointerSwitchPath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, PointerEnabled.IsOn ? "on" : "off");
        }
        catch (Exception)
        {
        }
    }

    private void LoadKeyboardSwitch()
    {
        try
        {
            if (File.ReadAllText(KeyboardSwitchPath()).Trim() == "on")
            {
                KeyboardEnabled.IsOn = true;
            }
        }
        catch (Exception)
        {
        }
    }

    private void SaveKeyboardSwitch()
    {
        try
        {
            var path = KeyboardSwitchPath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, KeyboardEnabled.IsOn ? "on" : "off");
        }
        catch (Exception)
        {
        }
    }

    private void RememberPointerNeighbors(IReadOnlyList<PointerNeighbor> items)
    {
        pointerSeen.Clear();
        foreach (var item in items)
        {
            pointerSeen.Add(item.Id);
        }

        ShowPointerPanel();
    }

    private void RememberPointerAnnounced(IReadOnlyList<Guid> items)
    {
        pointerFound.Clear();
        foreach (var item in items)
        {
            pointerFound.Add(item);
        }

        ShowPointerPanel();
    }

    private void SyncPointer()
    {
        var peers = model.Devices
            .Where(device => device.Trust == TrustState.Trusted && device.Platform != DevicePlatform.Ios && device.Platform != DevicePlatform.Android)
            .OrderBy(device => device.DeviceName, StringComparer.OrdinalIgnoreCase)
            .Select(device => new PointerPeer { Id = device.DeviceId, Name = device.DeviceName })
            .ToArray();
        syncingPointer = true;
        pointerPeers.Clear();
        foreach (var peer in peers)
        {
            pointerPeers.Add(peer);
        }

        if (selectedPointer is null || peers.All(peer => peer.Id != selectedPointer))
        {
            selectedPointer = peers.Length == 1 ? peers[0].Id : null;
        }

        PointerList.SelectedItem = pointerPeers.FirstOrDefault(peer => peer.Id == selectedPointer);
        syncingPointer = false;
        pointer.SetTrusted(peers.Select(peer => peer.Id));
        pointer.SetNaturalScroll(model.Devices
            .Where(device => device.Trust == TrustState.Trusted && device.Platform == DevicePlatform.Macos)
            .Select(device => device.DeviceId));
        var deviceKey = model.DevicePublicKey();
        if (deviceKey is { Length: 65 })
        {
            desktop.SetIdentity(deviceKey, model.AgreeUdp);
            display.Desktop.SetIdentity(deviceKey, model.AgreeUdp);
            pointer.SetCipher(deviceKey, model.AgreeUdp);
            desktop.Presence ??= model.PresenceId;
            desktop.Resolve ??= model.ResolvePresence;
            display.Desktop.Presence ??= model.PresenceId;
            display.Desktop.Resolve ??= model.ResolvePresence;
            pointer.Presence ??= model.PresenceId;
            pointer.Resolve ??= model.ResolvePresence;
        }
        pointer.SetHosts(model.Devices
            .Where(device => device.Trust == TrustState.Trusted && device.Platform != DevicePlatform.Ios && device.Platform != DevicePlatform.Android && !string.IsNullOrWhiteSpace(device.Lan?.Host))
            .Select(device => (device.DeviceId, device.Lan!.Host!)));
        pointer.SetTarget(selectedPointer);
        if (windowReady && model.LocalId != Guid.Empty)
        {
            pointer.SetEnabled(PointerEnabled.IsOn, model.LocalId, model.DeviceName);
            pointer.SetKeyboard(PointerEnabled.IsOn && KeyboardEnabled.IsOn);
        }

        ShowPointerPanel();
    }

    private void ShowPointerPanel()
    {
        var on = PointerEnabled.IsOn;
        KeyboardEnabled.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        PointerOffNote.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        PointerAwayNote.Visibility = on && pointerAway ? Visibility.Visible : Visibility.Collapsed;
        var peer = pointerPeers.FirstOrDefault(item => item.Id == selectedPointer);
        if (!on)
        {
            PointerHint.Text = "";
            return;
        }

        if (peer is null)
        {
            PointerHint.Text = pointerPeers.Count == 0
                ? "Confirm a device on the Confirm devices page. The pointer can then leave either side of this screen."
                : "Select the computer that sits to the right of this screen.";
            return;
        }

        PointerHint.Text = PointerStatus.Text(peer.Name, pointerFound.Contains(peer.Id), pointerSeen.Contains(peer.Id));
    }


    private void ClipboardEnabledChanged(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        SaveClipboardSwitch();
        Render();
    }

    private static string ClipboardSwitchPath()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "clipboard-sync.txt");
    }

    private static string AutostartPath()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "autostart.txt");
    }

    private void LoadAutostart()
    {
        var on = true;
        try
        {
            var stored = File.ReadAllText(AutostartPath()).Trim();
            if (stored == "off")
            {
                on = false;
            }
        }
        catch (Exception)
        {
        }

        AutostartEnabled.IsOn = on;
        ApplyAutostart(on);
    }

    private void AutostartChanged(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        var on = AutostartEnabled.IsOn;
        try
        {
            var path = AutostartPath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, on ? "on" : "off");
        }
        catch (Exception)
        {
        }

        ApplyAutostart(on);
    }

    private static void ApplyAutostart(bool on)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run");
            if (key is null)
            {
                return;
            }

            if (!on)
            {
                key.DeleteValue("Nexus", false);
                return;
            }

            var exe = Environment.ProcessPath;
            if (!string.IsNullOrEmpty(exe))
            {
                key.SetValue("Nexus", $"\"{exe}\" --tray");
            }
        }
        catch (Exception)
        {
        }
    }

    private void LoadClipboardSwitch()
    {
        try
        {
            if (File.ReadAllText(ClipboardSwitchPath()).Trim() == "off")
            {
                ClipboardEnabled.IsOn = false;
            }
        }
        catch (Exception)
        {
        }
    }

    private void SaveClipboardSwitch()
    {
        try
        {
            var path = ClipboardSwitchPath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, ClipboardEnabled.IsOn ? "on" : "off");
        }
        catch (Exception)
        {
        }
    }

    private void SendLocalClipboard(string text)
    {
        DispatcherQueue.TryEnqueue(() => DeliverLocalClipboard(text));
    }

    private void DeliverLocalClipboard(string text)
    {
        if (!ClipboardEnabled.IsOn)
        {
            return;
        }

        ShowClipboardText(text);
        model.Refresh();
        SendToClipboardPeers(device => model.SendClipboard(device, text));
    }

    /// The devices a copy goes to: confirmed, in sight, and reachable over the network. A confirmed device
    /// that is switched off, or heard only over Bluetooth, is not asked: it used to answer every copy with
    /// "not on this network" while the copy had reached the others.
    private Guid[] ClipboardPeers() => model.Devices
        .Where(device => device.Trust == TrustState.Trusted && device.Online && device.Transports.Contains(TransportKind.LocalNetwork))
        .Select(device => device.DeviceId)
        .ToArray();

    /// Sends a copy to every clipboard peer. An error shows only when the copy reached none of them.
    private void SendToClipboardPeers(Action<Guid> send)
    {
        var targets = ClipboardPeers();
        if (targets.Length == 0)
        {
            return;
        }

        Task.Run(() =>
        {
            var reached = 0;
            string? failure = null;
            foreach (var device in targets)
            {
                try
                {
                    send(device);
                    reached++;
                }
                catch (Exception exception)
                {
                    failure = exception is NexusException nexus ? nexus.UserMessage : exception.Message;
                }
            }

            if (reached == 0 && failure is not null)
            {
                DispatcherQueue.TryEnqueue(() => ErrorText.Text = failure);
            }
        });
    }

    private void SendLocalImage(byte[] png)
    {
        DispatcherQueue.TryEnqueue(() => DeliverLocalImage(png));
    }

    private void DeliverLocalImage(byte[] png)
    {
        if (!ClipboardEnabled.IsOn)
        {
            return;
        }

        ShowPhoto(png);
        model.Refresh();
        SendToClipboardPeers(device => model.SendClipboardImage(device, png));
    }

    private void ShowClipboardText(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        if (clipboardHistory.Count > 0 && clipboardHistory[0].Png is null && clipboardHistory[0].Text == text)
        {
            return;
        }

        InsertClipboardEntry(new ClipboardEntry(text, null));
    }

    private void ShowPhoto(byte[] png)
    {
        if (png.Length == 0)
        {
            return;
        }

        var latest = clipboardHistory.Count > 0 ? clipboardHistory[0].Png : null;
        if (latest is not null && latest.Length == png.Length && latest.AsSpan().SequenceEqual(png))
        {
            return;
        }

        var entry = new ClipboardEntry(null, png);
        InsertClipboardEntry(entry);
        LoadClipboardPhoto(entry, png);
    }

    private void InsertClipboardEntry(ClipboardEntry entry)
    {
        clipboardHistory.Insert(0, entry);
        while (clipboardHistory.Count > 10)
        {
            clipboardHistory.RemoveAt(clipboardHistory.Count - 1);
        }

        ShowClipboardPanel();
        SaveClipboardHistory();
    }

    private async void LoadClipboardPhoto(ClipboardEntry entry, byte[] png)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            using var writer = new DataWriter(stream);
            writer.WriteBytes(png);
            await writer.StoreAsync();
            writer.DetachStream();
            stream.Seek(0);
            var image = new BitmapImage { DecodePixelHeight = 120 };
            await image.SetSourceAsync(stream);
            if (clipboardHistory.Contains(entry))
            {
                entry.Photo = image;
            }
        }
        catch (Exception)
        {
        }
    }

    private void CopyClipboardEntry(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string id })
        {
            return;
        }

        var index = -1;
        for (var item = 0; item < clipboardHistory.Count; item++)
        {
            if (clipboardHistory[item].Id == id)
            {
                index = item;
                break;
            }
        }

        if (index < 0)
        {
            return;
        }

        var entry = clipboardHistory[index];
        if (index != 0)
        {
            clipboardHistory.RemoveAt(index);
            clipboardHistory.Insert(0, entry);
            SaveClipboardHistory();
        }

        if (entry.Png is { Length: > 0 } png)
        {
            clipboard.ReceiveImage(png);
        }
        else if (!string.IsNullOrEmpty(entry.Text))
        {
            clipboard.Receive(entry.Text);
        }
    }

    private void LoadClipboardHistory()
    {
        try
        {
            var directory = ClipboardHistoryDirectory();
            var index = Path.Combine(directory, "index.json");
            if (!File.Exists(index))
            {
                return;
            }

            var records = JsonSerializer.Deserialize<List<ClipboardHistoryRecord>>(File.ReadAllText(index));
            if (records is null)
            {
                return;
            }

            foreach (var record in records.Take(10))
            {
                if (!string.IsNullOrEmpty(record.Image))
                {
                    var name = Path.GetFileName(record.Image);
                    if (!string.Equals(name, record.Image, StringComparison.Ordinal))
                    {
                        continue;
                    }

                    var path = Path.Combine(directory, name);
                    if (!File.Exists(path))
                    {
                        continue;
                    }

                    var png = File.ReadAllBytes(path);
                    if (png.Length == 0)
                    {
                        continue;
                    }

                    var entry = new ClipboardEntry(null, png);
                    clipboardHistory.Add(entry);
                    LoadClipboardPhoto(entry, png);
                    continue;
                }

                if (!string.IsNullOrEmpty(record.Text))
                {
                    clipboardHistory.Add(new ClipboardEntry(record.Text, null));
                }
            }

            ShowClipboardPanel();
        }
        catch (Exception)
        {
        }
    }

    private void SaveClipboardHistory()
    {
        var snapshot = clipboardHistory
            .Take(10)
            .Select(entry => (entry.Text, entry.Png?.ToArray()))
            .ToArray();
        lock (clipboardHistoryGate)
        {
            pendingClipboardHistory = snapshot;
            if (clipboardHistoryWriting)
            {
                return;
            }

            clipboardHistoryWriting = true;
        }

        Task.Run(WriteClipboardHistory);
    }

    private void WriteClipboardHistory()
    {
        while (true)
        {
            (string? Text, byte[]? Png)[] snapshot;
            lock (clipboardHistoryGate)
            {
                if (pendingClipboardHistory is null)
                {
                    clipboardHistoryWriting = false;
                    return;
                }

                snapshot = pendingClipboardHistory;
                pendingClipboardHistory = null;
            }

            try
            {
                var directory = ClipboardHistoryDirectory();
                Directory.CreateDirectory(directory);
                var records = new List<ClipboardHistoryRecord>();
                var keep = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                for (var index = 0; index < snapshot.Length; index++)
                {
                    var (text, png) = snapshot[index];
                    if (png is { Length: > 0 })
                    {
                        var name = index + ".png";
                        File.WriteAllBytes(Path.Combine(directory, name), png);
                        records.Add(new ClipboardHistoryRecord { Image = name });
                        keep.Add(name);
                    }
                    else if (!string.IsNullOrEmpty(text))
                    {
                        records.Add(new ClipboardHistoryRecord { Text = text });
                    }
                }

                foreach (var file in Directory.EnumerateFiles(directory, "*.png"))
                {
                    if (!keep.Contains(Path.GetFileName(file)))
                    {
                        TryDelete(file);
                    }
                }

                File.WriteAllText(Path.Combine(directory, "index.json"), JsonSerializer.Serialize(records));
            }
            catch (Exception)
            {
            }
        }
    }

    private static string ClipboardHistoryDirectory()
    {
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "clipboard-history");
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception)
        {
        }
    }

    private void SyncClipboard()
    {
        var incoming = model.Devices
            .Where(device => device.Trust == TrustState.Trusted)
            .OrderBy(device => device.DeviceName, StringComparer.OrdinalIgnoreCase)
            .Select(device => new ClipboardPeer { Id = device.DeviceId, Name = device.DeviceName })
            .ToList();
        for (var index = clipboardPeers.Count - 1; index >= 0; index--)
        {
            if (incoming.All(item => item.Id != clipboardPeers[index].Id))
            {
                clipboardPeers.RemoveAt(index);
            }
        }

        foreach (var item in incoming)
        {
            var index = clipboardPeers.ToList().FindIndex(current => current.Id == item.Id);
            if (index < 0)
            {
                clipboardPeers.Add(item);
            }
            else if (clipboardPeers[index].Name != item.Name)
            {
                clipboardPeers[index] = item;
            }
        }

        ShowClipboardPanel();
        clipboard.SetWatching(ClipboardEnabled.IsOn);
    }

    private void ShowClipboardPanel()
    {
        var clipboardOn = ClipboardEnabled.IsOn;
        var ready = clipboardPeers.Count > 0;
        var hasHistory = clipboardHistory.Count > 0;
        ClipboardOffNote.Visibility = clipboardOn ? Visibility.Collapsed : Visibility.Visible;
        ClipboardHint.Visibility = clipboardOn ? Visibility.Visible : Visibility.Collapsed;
        ClipboardHistoryNote.Visibility = hasHistory ? Visibility.Collapsed : Visibility.Visible;
        ClipboardEmpty.Visibility = mode == "clipboard" && !ready && !hasHistory ? Visibility.Visible : Visibility.Collapsed;
        ClipboardPeerPanel.Visibility = mode == "clipboard" && (ready || hasHistory) ? Visibility.Visible : Visibility.Collapsed;
        if (ready)
        {
            ClipboardPeerName.Text = clipboardPeers.Count == 1 ? clipboardPeers[0].Name : "Trusted computers";
        }
        else if (hasHistory)
        {
            ClipboardPeerName.Text = "Clipboard";
        }
    }

    private void FrameRateChanged(object sender, SelectionChangedEventArgs e)
    {
        if (FrameRateBox.SelectedIndex < 0)
        {
            return;
        }

        desktop.SetFrameRate(FrameRateBox.SelectedIndex == 1 ? 120 : 60);
    }

    private void FillMonitors()
    {
        desktop.RefreshMonitors();
        fillingMonitors = true;
        MonitorBox.Items.Clear();
        foreach (var display in desktop.Monitors)
        {
            MonitorBox.Items.Add(display.Name);
        }

        MonitorBox.SelectedIndex = desktop.Monitors.Count == 0 ? -1 : desktop.MonitorIndex;
        fillingMonitors = false;
        FillResolutions();
    }

    private void FillResolutions()
    {
        fillingResolutions = true;
        ResolutionBox.Items.Clear();
        var sizes = desktop.Resolutions;
        foreach (var size in sizes)
        {
            ResolutionBox.Items.Add(size.Label);
        }

        var selected = -1;
        for (var index = 0; index < sizes.Count; index++)
        {
            if (sizes[index].Width == desktop.ResolutionWidth && sizes[index].Height == desktop.ResolutionHeight)
            {
                selected = index;
            }
        }

        ResolutionBox.SelectedIndex = sizes.Count == 0 ? -1 : selected >= 0 ? selected : sizes.Count - 1;
        fillingResolutions = false;
    }

    private void MonitorChanged(object sender, SelectionChangedEventArgs e)
    {
        if (fillingMonitors || MonitorBox.SelectedIndex < 0)
        {
            return;
        }

        desktop.SetMonitor(MonitorBox.SelectedIndex);
        FillResolutions();
    }

    private void ResolutionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (fillingResolutions || ResolutionBox.SelectedIndex < 0)
        {
            return;
        }

        var sizes = desktop.Resolutions;
        if ((uint)ResolutionBox.SelectedIndex >= (uint)sizes.Count)
        {
            return;
        }

        var size = sizes[ResolutionBox.SelectedIndex];
        desktop.SetResolution(size.Width, size.Height);
    }

    private void ShareScreen(object sender, RoutedEventArgs e)
    {
        var name = string.IsNullOrWhiteSpace(model.DeviceName) ? Environment.MachineName : model.DeviceName;
        desktop.Share(model.LocalId, name);
    }

    private void StopSharing(object sender, RoutedEventArgs e) => desktop.StopSharing();


    private void SyncDesktopPeers()
    {
        desktop.SetComputers(model.Devices
            .Where(device => device.Trust == TrustState.Trusted)
            .Select(device => new DesktopComputer
            {
                Id = device.DeviceId,
                Name = device.DeviceName,
                Host = device.Lan?.Host ?? "",
                Online = device.Online,
                Phone = device.Platform is DevicePlatform.Ios or DevicePlatform.Android,
            })
            .ToArray());
        var incoming = desktop.Peers;
        syncingDesktop = true;
        try
        {
            for (var index = desktopPeers.Count - 1; index >= 0; index--)
            {
                var current = desktopPeers[index];
                var match = incoming.FirstOrDefault(item => item.Id == current.Id);
                if (match is null)
                {
                    desktopPeers.RemoveAt(index);
                    continue;
                }

                if (match.Name != current.Name || match.Host != current.Host || match.Port != current.Port)
                {
                    desktopPeers[index] = match;
                }
            }

            foreach (var item in incoming)
            {
                if (desktopPeers.Any(current => current.Id == item.Id))
                {
                    continue;
                }

                var insertAt = 0;
                while (insertAt < desktopPeers.Count && string.Compare(desktopPeers[insertAt].Name, item.Name, StringComparison.OrdinalIgnoreCase) < 0)
                {
                    insertAt++;
                }

                desktopPeers.Insert(insertAt, item);
            }

            if (selectedDesktop is Guid selected && desktopPeers.All(item => item.Id != selected))
            {
                selectedDesktop = null;
            }

            var selectedPeer = desktopPeers.FirstOrDefault(item => item.Id == selectedDesktop);
            if (!ReferenceEquals(DesktopList.SelectedItem, selectedPeer))
            {
                DesktopList.SelectedItem = selectedPeer;
            }
        }
        finally
        {
            syncingDesktop = false;
        }
    }

    private void DesktopSelected(object sender, SelectionChangedEventArgs e)
    {
        if (syncingDesktop)
        {
            return;
        }

        if (DesktopList.SelectedItem is DesktopPeer peer)
        {
            selectedDesktop = peer.Id;
        }

        Render();
    }

    private void ViewDesktop(object sender, RoutedEventArgs e)
    {
        var peer = desktopPeers.FirstOrDefault(item => item.Id == selectedDesktop);
        if (peer is not null && !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0)
        {
            desktop.View(peer);
        }
    }

    private async Task ShowDesktopHelloAsync(string name)
    {
        if (desktopHelloOpen)
        {
            return;
        }

        desktopHelloOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                Title = $"{name} wants to view this screen",
                Content = "Allow this only if you recognize the computer. It will see the main screen and control the pointer. This computer can connect again without asking.",
                PrimaryButtonText = "Allow",
                CloseButtonText = "Reject",
                XamlRoot = Content.XamlRoot,
                DefaultButton = ContentDialogButton.Close,
            };
            var result = await ShowOneAsync(dialog);
            if (result == ContentDialogResult.Primary)
            {
                desktop.Allow();
            }
            else
            {
                desktop.Reject();
            }
        }
        finally
        {
            desktopHelloOpen = false;
        }
    }

    private async Task ShowDesktopStoppedAsync()
    {
        if (Content.XamlRoot is null)
        {
            desktopStoppedOpen = false;
            return;
        }

        try
        {
            var dialog = new ContentDialog
            {
                Title = "Remote access was interrupted",
                Content = "The other computer stopped sharing.",
                CloseButtonText = "OK",
                XamlRoot = Content.XamlRoot,
            };
            await ShowOneAsync(dialog);
        }
        catch (Exception)
        {
            desktopStoppedOpen = false;
        }
    }

    /// One row with the device's platform icon and the item's Name, for the lists that only show a name.
    private static DataTemplate RowTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <Grid Padding="0,10" ColumnSpacing="12">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="*" />
                    </Grid.ColumnDefinitions>
                    <Grid Width="36" Height="36" VerticalAlignment="Center">
                        <Ellipse Fill="{Binding Id, Converter={StaticResource PlatformLook}, ConverterParameter=brush}" />
                        <FontIcon Glyph="{Binding Id, Converter={StaticResource PlatformLook}}" FontSize="17" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center" />
                    </Grid>
                    <TextBlock Grid.Column="1" Text="{Binding Name}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" />
                </Grid>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }

    private static DataTemplate DesktopTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <Grid Padding="0,8" ColumnSpacing="12">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="*" />
                    </Grid.ColumnDefinitions>
                    <Grid Width="36" Height="36" VerticalAlignment="Center">
                        <Ellipse Fill="{Binding Id, Converter={StaticResource PlatformLook}, ConverterParameter=brush}" />
                        <FontIcon Glyph="{Binding Id, Converter={StaticResource PlatformLook}}" FontSize="17" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center" />
                    </Grid>
                    <StackPanel Grid.Column="1" VerticalAlignment="Center">
                        <TextBlock Text="{Binding Name}" TextTrimming="CharacterEllipsis" />
                        <TextBlock Text="{Binding Host}" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis" />
                    </StackPanel>
                </Grid>
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
    }

    static string[] CopiedFiles()
    {
        if (!OpenClipboard(IntPtr.Zero))
        {
            return Array.Empty<string>();
        }

        try
        {
            var drop = GetClipboardData(15);
            if (drop == IntPtr.Zero)
            {
                return Array.Empty<string>();
            }

            var count = DragQueryFile(drop, 0xFFFFFFFF, null, 0);
            var paths = new string[count];
            for (uint index = 0; index < count; index++)
            {
                var length = (int)DragQueryFile(drop, index, null, 0);
                var buffer = new StringBuilder(length + 1);
                DragQueryFile(drop, index, buffer, buffer.Capacity);
                paths[index] = buffer.ToString();
            }

            return paths.Where(path => !string.IsNullOrWhiteSpace(path)).ToArray();
        }
        finally
        {
            CloseClipboard();
        }
    }

    [DllImport("ole32.dll")]
    static extern int OleGetClipboard(out IDataObject data);

    [DllImport("ole32.dll")]
    static extern void ReleaseStgMedium(ref STGMEDIUM medium);

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hwnd, int command);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern bool AttachThreadInput(uint from, uint to, bool attach);

    [DllImport("user32.dll")]
    static extern bool OpenClipboard(IntPtr owner);

    [DllImport("user32.dll")]
    static extern bool CloseClipboard();

    [DllImport("user32.dll")]
    static extern IntPtr GetClipboardData(uint format);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern uint DragQueryFile(IntPtr drop, uint index, StringBuilder? path, int capacity);

}

public sealed class ClipboardHistoryRecord
{
    [JsonPropertyName("text")]
    public string? Text { get; set; }

    [JsonPropertyName("image")]
    public string? Image { get; set; }
}

public sealed class ClipboardEntry : INotifyPropertyChanged
{
    public ClipboardEntry(string? text, byte[]? png)
    {
        Text = text;
        Png = png;
        Preview = text ?? "Photo";
    }

    public string Id { get; } = Guid.NewGuid().ToString("N");

    public string? Text { get; }

    public byte[]? Png { get; }

    public string Preview { get; }

    public Visibility PhotoVisibility => photo is null ? Visibility.Collapsed : Visibility.Visible;

    BitmapImage? photo;

    public BitmapImage? Photo
    {
        get => photo;
        set
        {
            photo = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Photo)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(PhotoVisibility)));
        }
    }

    public event PropertyChangedEventHandler? PropertyChanged;
}

public sealed class PointerPeer
{
    public Guid Id { get; set; }
    public string Name { get; set; } = "";
}

sealed class PhoneRow
{
    public required Guid Id { get; init; }
    public required string Name { get; init; }
}
