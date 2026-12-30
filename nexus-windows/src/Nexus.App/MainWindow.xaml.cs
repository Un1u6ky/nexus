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
using Microsoft.Windows.Storage.Pickers;
using WinRT;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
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
    private bool displayDriverChecked;
    bool fillingMonitors;
    bool fillingResolutions;
    bool monitorsFilled;
    private readonly ClipboardBoard clipboard = new();
    private readonly PointerEngine pointer = new();
    private readonly List<PointerPeer> pointerPeers = new();
    private readonly HashSet<Guid> pointerSeen = new();
    private readonly HashSet<Guid> pointerFound = new();
    private readonly ObservableCollection<ClipboardEntry> clipboardHistory = new();
    /// The history as the search box lets it show.
    private readonly ObservableCollection<ClipboardEntry> clipboardShown = new();
    private readonly object clipboardHistoryGate = new();
    private ClipboardEntry[]? pendingClipboardHistory;
    private bool clipboardHistoryWriting;
    private readonly NexusTray? tray;
    public bool HasTray => tray is not null;
    private bool exitRequested;
    private int shownLogLines;
    private readonly CameraSurface camera = new();
    private readonly WifiStreaming wifi = new();
    private bool mediaLive;
    private double microphoneLevel;
    private bool cameraLive;
    private bool cameraPreview;
    private bool syncingNav;
    private bool syncingTabs;
    private Guid? selectedPointer;
    private bool pointerAway;
    private Guid? selectedDesktop;
    private bool desktopHelloOpen;
    private bool windowReady;
    private bool desktopStoppedOpen;
    private readonly ObservableCollection<DesktopPeer> desktopPeers = new();

    public MainWindow()
    {
        InitializeComponent();
        DirectOnlySwitch.IsOn = File.Exists(DirectOnlyFlag);
        DirectOnlySwitch.Toggled += DirectOnlyChanged;
        // Pages built in code take their brushes from ThemeBrush, which repaints them when Windows switches
        // between light and dark while Nexus runs.
        ThemeBrush.Apply(Root.ActualTheme);
        Root.ActualThemeChanged += (_, _) => ThemeBrush.Apply(Root.ActualTheme);
        FeedbackAddress.Text = FeedbackMail;
        BoostyButton.Content = BoostyName;
        TributeButton.Content = TributeName;
        AppVersionText.Text = L.F("Version {0}", AppVersion);
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1120, 760));
        // Below this the rows of a page run into each other next to the always open pane.
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = 880;
            presenter.PreferredMinimumHeight = 600;
        }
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

        model = new SessionModel(DispatcherQueue) { ApproveDirect = ApproveDirectAsync };
        phone = new PhoneMedia(model, DispatcherQueue);
        tray = NexusTray.TryCreate(icon, ShowFromTray, ExitFromTray);
        AppWindow.Closing += HideToTray;
        Closed += (_, _) =>
        {
            webTimer?.Stop();
            StopWeb();
            logWindow?.Close();
            tray?.Dispose();
            desktop.Dispose();
            display.Dispose();
            clipboard.Dispose();
            pointer.Dispose();
            webRuntime?.Dispose();
            webRuntime = null;
            phone.Dispose();
            camera.Dispose();
            wifi.Dispose();
            CloseCallPopup();
            ClosePhoneNotifications();
            hub.Dispose();
            SystemMicrophone.Close();
            model.Dispose();
            // Settings › About › Uninstall Nexus: the key and the data go once the core is closed.
            afterClose?.Invoke();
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
        model.DirectBusy = () => UpdateWouldInterrupt() || display.Desktop.Sharing ||
            desktop.Viewing || display.Desktop.Viewing;
        // Every device list draws its icon from the device's platform.
        Application.Current.Resources[PlatformLook.Key] = new PlatformLook();
        PlatformLook.Lookup = id => model.Devices.FirstOrDefault(item => item.DeviceId == id)?.Platform
            ?? model.Trusted.FirstOrDefault(item => item.DeviceId == id)?.Platform;
        PlatformLook.TabletLookup = id => model.Devices.FirstOrDefault(item => item.DeviceId == id) is { } device
            ? IsTablet(device)
            : model.Trusted.FirstOrDefault(item => item.DeviceId == id) is { } record && IsTablet(record);
        DisplayRateBox.SelectedIndex = display.FramesPerSecond >= 120 ? 1 : 0;
        NearbyDevice.Translate = L.T;
        IphoneCandidate.Translate = L.T;
        DesktopText.Translate = L.T;
        ClipboardHistory.ItemsSource = clipboardShown;
        LoadClipboardHistory();
        LoadClipboardSwitch();
        LoadAutostart();
        LoadPointerSwitch();
        LoadKeyboardSwitch();
        LoadPaneWidth();
        LoadFeatures();
        webRuntime = new WebRuntime(model, hub, DispatcherQueue);
        phone.IsRelayOpen = id => webRuntime?.IsRelayingMediaTo(id) == true;
        // After LoadFeatures: the pointer's place travels in the feature hub's presence message.
        LoadPointerSide();
        LoadPhoneNotifications();
        LoadShell();
        LoadWeb();
        BuildLevelBlocks();
        UiText.Attach(Root);
        FindTone.Changed += () => DispatcherQueue.TryEnqueue(ShowFindPlaying);
        model.FindAnswered += FindAnswered;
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
        model.ClipboardArrived += (sender, text) =>
        {
            // A device whose clipboard is turned off on its page is not heard here.
            if (!ClipboardEnabled.IsOn || !hub.Permissions.Allows(DevicePermissions.Kind.Clipboard, sender))
            {
                return;
            }

            clipboard.Receive(text);
            DispatcherQueue.TryEnqueue(() => ShowClipboardText(text, ClipboardSource(sender)));
        };
        model.ClipboardImageArrived += (sender, path) =>
        {
            if (!ClipboardEnabled.IsOn || !hub.Permissions.Allows(DevicePermissions.Kind.Clipboard, sender))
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
                ShowPhoto(png, ClipboardSource(sender));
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
                        Go(page);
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
        StartWeb();
        hub.Start();
        desktop.Browse(model.LocalId == Guid.Empty ? null : model.LocalId);
        display.Desktop.Browse(model.LocalId == Guid.Empty ? null : model.LocalId);
        Render();
    }

    /// Lays the launch animation over the whole window, title bar included, and takes it away when it has faded.
    /// The caption buttons are drawn white over its deep blue meanwhile. The window stays cloaked until the
    /// animation has drawn, so the blank white frame WinUI shows before its first one never appears.
    public void PlaySplash()
    {
        var hwnd = WindowNative.GetWindowHandle(this);
        Cloak(hwnd, true);
        var shown = false;
        void Reveal()
        {
            if (!shown)
            {
                shown = true;
                Cloak(hwnd, false);
            }
        }

        // Should the animation never draw, the window shows anyway.
        var fallback = DispatcherQueue.CreateTimer();
        fallback.Interval = TimeSpan.FromSeconds(1.5);
        fallback.IsRepeating = false;
        fallback.Tick += (_, _) => Reveal();
        fallback.Start();
        var titleBar = AppWindow.TitleBar;
        var foreground = titleBar.ButtonForegroundColor;
        titleBar.ButtonForegroundColor = Microsoft.UI.Colors.White;
        SplashView? view = null;
        view = new SplashView(Reveal, () =>
        {
            Root.Children.Remove(view);
            titleBar.ButtonForegroundColor = foreground;
        });
        Grid.SetRowSpan(view, 2);
        Canvas.SetZIndex(view, 100);
        Root.Children.Add(view);
    }

    static void Cloak(IntPtr hwnd, bool on)
    {
        var value = on ? 1 : 0;
        _ = DwmSetWindowAttribute(hwnd, 13, ref value, sizeof(int));
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);

    private readonly Dictionary<Guid, ProgressRow> progressRows = new();

    /// Draws the window from the session. Each section draws only while it shows; the rest waits.
    private void Render()
    {
        model.DevicePageOpen = section == "devices";
        SyncScan();
        var waiting = model.Devices.Count(item => item.Trust == TrustState.Unknown && item.Online);
        WaitingBadge.Value = waiting;
        WaitingBadge.Visibility = waiting > 0 ? Visibility.Visible : Visibility.Collapsed;
        RenderShell();
        ShowPanels();
        SyncScreenPeers();
        SyncClipboard();
        SyncPointer();
        switch (mode)
        {
            case "devices":
                RenderDevicesHome();
                break;
            case "device":
                RenderDevicePage();
                break;
            case "files":
                RenderFiles();
                break;
            case "desktop":
                RenderDesktop();
                break;
            case "display":
                RenderDisplay();
                break;
            case "sound":
            case "camera":
            case "microphone":
                RenderMedia();
                break;
            case "settings":
                RenderSettingsPage();
                SettingsDeviceName.Text = model.DeviceName;
                RefreshSaveFolder();
                break;
            case "web":
                RenderWebSettings();
                break;
        }

        RenderPhoneNotifications();
        RenderFeatures();
        RenderSettingsExtra();
        RenderStatus();
        RenderPairingCode();
        RenderLog();
    }

    /// Shows the panel of the current section and tab and hides the rest.
    private string panelsShown = "";

    private void ShowPanels()
    {
        if (mode != panelsShown)
        {
            panelsShown = mode;
            // A virtual microphone installed while Nexus runs shows up the next time these pages open.
            if (mode is "sound" or "camera" or "microphone" or "settings")
            {
                cableInstalled = null;
            }
        }

        static Visibility When(bool on) => on ? Visibility.Visible : Visibility.Collapsed;
        DevicesDetail.Visibility = When(mode == "devices");
        DeviceDetail.Visibility = When(mode == "device");
        FilesDetail.Visibility = When(mode == "files");
        ClipboardDetail.Visibility = When(mode == "clipboard");
        DesktopDetail.Visibility = When(mode == "desktop");
        DisplayDetail.Visibility = When(mode == "display");
        PointerDetail.Visibility = When(mode == "pointer");
        NotificationsDetail.Visibility = When(mode == "notifications");
        MediaDetail.Visibility = When(mode is "sound" or "camera" or "microphone");
        DataDetail.Visibility = When(mode is "photos" or "contacts" or "calendar");
        SettingsDetail.Visibility = When(mode == "settings");
        WebDetail.Visibility = When(mode == "web");
        if (mode == "desktop" && !monitorsFilled)
        {
            monitorsFilled = true;
            FillMonitors();
        }
        else if (mode != "desktop")
        {
            monitorsFilled = false;
        }

        if ((mode == "display" || (settingsOpen && settingsPage == SettingsPage.Drivers)) && !displayDriverChecked)
        {
            displayDriverChecked = true;
            ThreadPool.QueueUserWorkItem(_ => display.CheckDriver());
        }
    }

    /// Share › Files: the drop zone and the transfers for the device in the menu.
    private void RenderFiles()
    {
        var device = Chosen("share");
        // Nothing online: the page drops the device that went away instead of keeping it selected.
        if (model.Selected?.DeviceId != device?.DeviceId)
        {
            model.Select(device);
        }

        FilesEmpty.Visibility = device is null ? Visibility.Visible : Visibility.Collapsed;
        DeviceState.Visibility = device is null ? Visibility.Collapsed : Visibility.Visible;
        if (device is not null)
        {
            SendTitle.Text = L.F("Send to {0}", device.DeviceName);
            SendButton.IsEnabled = device.CanSendFiles;
            PasteButton.IsEnabled = device.CanSendFiles;
        }

        SyncProgress();
        if (model.StartupError.Length > 0)
        {
            ErrorText.Text = model.StartupError;
        }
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
    private Task<bool> ApproveDirectAsync(string name, CancellationToken cancel)
    {
        var decision = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (!DispatcherQueue.TryEnqueue(async () =>
        {
            try
            {
                var dialog = new ContentDialog
                {
                    Title = "Nexus Direct",
                    Content = L.F("Join the temporary Wi-Fi network created by {0}?", name),
                    PrimaryButtonText = "Connect",
                    CloseButtonText = "Cancel",
                    XamlRoot = Content.XamlRoot
                };
                using var registration = cancel.Register(() => DispatcherQueue.TryEnqueue(dialog.Hide));
                var result = await ShowOneAsync(dialog, () => !cancel.IsCancellationRequested);
                decision.TrySetResult(result == ContentDialogResult.Primary);
            }
            catch (Exception) { decision.TrySetResult(false); }
        })) decision.TrySetResult(false);
        return decision.Task;
    }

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
            row.Bar.Visibility = finished ? Visibility.Collapsed : Visibility.Visible;
            row.Speed.Visibility = finished ? Visibility.Collapsed : Visibility.Visible;
            row.Cancel.Visibility = finished ? Visibility.Collapsed : Visibility.Visible;
            row.Dismiss.Visibility = finished ? Visibility.Visible : Visibility.Collapsed;
            row.Reveal.Visibility = transfer.CanReveal ? Visibility.Visible : Visibility.Collapsed;
        }

        var showProgress = model.Transfers.Count > 0;
        ProgressPanel.Visibility = showProgress ? Visibility.Visible : Visibility.Collapsed;
        TransfersTitle.Visibility = ProgressPanel.Visibility;
    }

    private sealed class ProgressRow
    {
        public required Border Panel { get; init; }
        public required TextBlock Name { get; init; }
        public required ProgressBar Bar { get; init; }
        public required TextBlock Bytes { get; init; }
        public required TextBlock Speed { get; init; }
        public required TextBlock Status { get; init; }
        public required Button Cancel { get; init; }
        public required Button Dismiss { get; init; }
        public required Button Reveal { get; init; }

        /// One transfer as a card: the file icon, the name, the bar, the bytes and speed, and Cancel, Show in
        /// Explorer, or × on the right.
        public static ProgressRow Create(Guid id, RoutedEventHandler cancel, RoutedEventHandler dismiss, RoutedEventHandler reveal)
        {
            var name = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis };
            var bar = new ProgressBar { Maximum = 100, Margin = new Thickness(0, 4, 0, 2) };
            var bytes = Small();
            var speed = Small();
            var status = Small();
            var button = new Button { Content = "Cancel", Tag = id, VerticalAlignment = VerticalAlignment.Center };
            button.Click += cancel;
            var close = new Button { Content = "\u00D7", Tag = id, Visibility = Visibility.Collapsed, Padding = new Thickness(10, 2, 10, 2), VerticalAlignment = VerticalAlignment.Center };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(close, "Dismiss");
            close.Click += dismiss;
            var show = new Button { Content = "Show in Explorer", Tag = id, Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
            show.Click += reveal;
            var text = new StackPanel { Spacing = 0, VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(name);
            text.Children.Add(bar);
            text.Children.Add(bytes);
            text.Children.Add(speed);
            text.Children.Add(status);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            buttons.Children.Add(button);
            buttons.Children.Add(show);
            buttons.Children.Add(close);
            var row = new Grid { ColumnSpacing = 16 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new FontIcon { Glyph = "\uE8A5", FontSize = 20, VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(text, 1);
            row.Children.Add(text);
            Grid.SetColumn(buttons, 2);
            row.Children.Add(buttons);
            return new ProgressRow
            {
                Reveal = show,
                Panel = RowCard(row),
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

    private const string FeedbackMail = "nexus_app_feedback@proton.me";

    /// The version from Directory.Build.props, as 1.0.0: the fourth part of the assembly version is always 0.
    private static string AppVersion => typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "?";

    /// Settings › About › Feedback: a mail to the Nexus address in the default mail app, with the version and Windows build.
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

    /// WinUI 3 pickers can complete on a worker thread. Results and the model belong to the window thread.
    private Task<T> OnUiThread<T>(Func<T> action)
    {
        if (DispatcherQueue.HasThreadAccess)
        {
            try
            {
                return Task.FromResult(action());
            }
            catch (Exception exception)
            {
                return Task.FromException<T>(exception);
            }
        }

        var completion = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (!DispatcherQueue.TryEnqueue(() =>
        {
            try
            {
                completion.TrySetResult(action());
            }
            catch (Exception exception)
            {
                completion.TrySetException(exception);
            }
        }))
        {
            completion.TrySetCanceled();
        }

        return completion.Task;
    }

    private async void SendFiles(object sender, RoutedEventArgs e)
    {
        try
        {
            var picker = new FileOpenPicker(AppWindow.Id);
            var files = await picker.PickMultipleFilesAsync();
            await OnUiThread(() =>
            {
                if (files is null || files.Count == 0)
                {
                    return false;
                }

                var paths = files.Select(file => file.Path).Where(path => !string.IsNullOrWhiteSpace(path)).ToArray();
                if (paths.Length == 0)
                {
                    return false;
                }

                _ = model.SendAsync(paths);
                return true;
            });
        }
        catch (Exception)
        {
            DispatcherQueue.TryEnqueue(() => ErrorText.Text = L.T("The files could not be sent."));
        }
    }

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
        try
        {
            var picker = new FolderPicker(AppWindow.Id)
            {
                SuggestedStartLocation = PickerLocationId.Downloads,
            };
            var folder = await picker.PickSingleFolderAsync();
            await OnUiThread(() =>
            {
                if (folder is null)
                {
                    return false;
                }

                model.SaveDirectory = folder.Path;
                RefreshSaveFolder();
                return true;
            });
        }
        catch (Exception)
        {
        }
    }

    private void RefreshSaveFolder()
    {
        var path = model.SaveDirectory;
        if (string.IsNullOrWhiteSpace(path))
        {
            path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        }

        var name = Path.GetFileName(Path.TrimEndingDirectorySeparator(path));
        SaveFolderPath.Text = name.Length == 0 ? path : name;
        ToolTipService.SetToolTip(SaveFolderPath, path);
    }

    private async void PasteFiles(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        if (Root.XamlRoot is not null && FocusManager.GetFocusedElement(Root.XamlRoot) is TextBox)
        {
            return;
        }

        if (mode != "files" || model.Selected is not { CanSendFiles: true })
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

    /// The Paste button next to the drop zone: sends what Ctrl+C copied in Explorer.
    private async void PasteClicked(object sender, RoutedEventArgs e)
    {
        if (model.Selected is not { CanSendFiles: true })
        {
            return;
        }

        var paths = CopiedFiles();
        if (paths.Length == 0)
        {
            ErrorText.Text = L.T("Copy files in Explorer first.");
            return;
        }

        ErrorText.Text = "";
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
        Go("files");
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

    private static DataTemplate LogTemplate()
    {
        var xaml = """
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
                <TextBlock Text="{Binding}" TextWrapping="WrapWholeWords" FontFamily="Consolas" />
            </DataTemplate>
            """;
        return (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(xaml);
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
        if (screenDirect is not null)
        {
            CancelScreenDirect();
            Render();
            return;
        }

        var peer = displayPeers.FirstOrDefault(item => item.Id == selectedDisplay);
        if (peer is null || string.IsNullOrWhiteSpace(peer.Host) || peer.Port == 0)
        {
            if (CanScreenDirect(Chosen("screen")))
            {
                StartScreenDirect(displayMode: true);
            }
            return;
        }

        OpenDisplayPeer(peer);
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

    /// Stops the sound another device started on this PC.
    private void StopFindHere(object sender, RoutedEventArgs e)
    {
        model.StopFindHere();
    }

    private void ShowFindPlaying()
    {
        FindPlayingBar.IsOpen = FindTone.Playing;
    }

    /// The battery of a device at the right of its card: the picture and the percent, the state under them.
    /// Red at 20% or less with no charger, green while charging.
    private static StackPanel DeviceBattery(int? percent, string state)
    {
        var secondary = ThemeBrush.Get("TextFillColorSecondaryBrush");
        var tint = WindowsBattery.Low(percent, state)
            ? ThemeBrush.Get("SystemFillColorCriticalBrush")
            : state == "charging"
                ? ThemeBrush.Get("SystemFillColorSuccessBrush")
                : ThemeBrush.Get("TextFillColorPrimaryBrush");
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
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        });
        panel.Children.Add(new TextBlock { Text = value.Length > 0 ? value : "—", TextWrapping = TextWrapping.WrapWholeWords, IsTextSelectionEnabled = true });
        return panel;
    }

    private bool Online(Guid id) => model.Devices.Any(item => item.DeviceId == id && item.Online);

    private static TextBlock Note(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.WrapWholeWords,
        Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
    };

    private static string PlatformName(DevicePlatform platform, bool isTablet = false) => isTablet && platform == DevicePlatform.Ios ? "iPadOS" : platform switch
    {
        DevicePlatform.Macos => "Mac",
        DevicePlatform.Windows => "Windows",
        DevicePlatform.Ios => "iPhone",
        DevicePlatform.Android => "Android",
        DevicePlatform.Linux => "Linux",
        DevicePlatform.Web => "Web",
        _ => "Computer",
    };

    /// How a device is reached now, as the phones show it: LAN, BLE, or both. Empty when it is not in sight.
    private static List<string> Reach(NearbyDevice? device)
    {
        var parts = new List<string>();
        if (device is null)
        {
            return parts;
        }

        if (device.Transports.Contains(TransportKind.Direct)) parts.Add("Nexus Direct");
        else if (device.Transports.Contains(TransportKind.LocalNetwork)) parts.Add("LAN");
        if (device.Transports.Contains(TransportKind.Bluetooth)) parts.Add("BLE");
        return parts;
    }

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


    private void ClipboardEnabledChanged(object sender, RoutedEventArgs e)
    {
        if (!windowReady)
        {
            return;
        }

        model.WebClipboardEnabled = ClipboardEnabled.IsOn;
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

        model.WebClipboardEnabled = ClipboardEnabled.IsOn;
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

        ShowClipboardText(text, model.DeviceName);
        model.Refresh();
        SendToClipboardPeers(device => model.SendClipboard(device, text));
    }

    /// The devices a copy goes to: confirmed, in sight, and reachable over the network. A confirmed device
    /// that is switched off, or heard only over Bluetooth, is not asked: it used to answer every copy with
    /// "not on this network" while the copy had reached the others.
    private Guid[] ClipboardPeers() => model.Devices
        .Where(device => device.Trust == TrustState.Trusted && device.Online && device.Transports.Contains(TransportKind.LocalNetwork))
        .Where(device => device.Platform != DevicePlatform.Web || device.Capabilities.Contains(Capability.Clipboard))
        .Where(device => hub.Permissions.Allows(DevicePermissions.Kind.Clipboard, device.DeviceId))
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

        ShowPhoto(png, model.DeviceName);
        model.Refresh();
        SendToClipboardPeers(device => model.SendClipboardImage(device, png));
    }

    private string ClipboardSource(Guid sender) =>
        model.Devices.FirstOrDefault(device => device.DeviceId == sender)?.DeviceName
        ?? model.Trusted.FirstOrDefault(device => device.DeviceId == sender)?.DeviceName
        ?? L.T("Device");

    private void ShowClipboardText(string text, string source)
    {
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        if (clipboardHistory.Count > 0 && clipboardHistory[0].Png is null && clipboardHistory[0].Text == text && clipboardHistory[0].Source == source)
        {
            return;
        }

        InsertClipboardEntry(new ClipboardEntry(text, null, source, DateTimeOffset.Now));
    }

    private void ShowPhoto(byte[] png, string source)
    {
        if (png.Length == 0)
        {
            return;
        }

        var latest = clipboardHistory.Count > 0 ? clipboardHistory[0].Png : null;
        if (latest is not null && latest.Length == png.Length && latest.AsSpan().SequenceEqual(png) && clipboardHistory[0].Source == source)
        {
            return;
        }

        var entry = new ClipboardEntry(null, png, source, DateTimeOffset.Now);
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

        UpdateClipboardHistory();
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

    private ClipboardEntry? ClipboardEntryFor(object sender) =>
        sender is Button { Tag: string id } ? clipboardHistory.FirstOrDefault(entry => entry.Id == id) : null;

    private void CopyClipboardEntry(object sender, RoutedEventArgs e)
    {
        if (ClipboardEntryFor(sender) is not { } entry)
        {
            return;
        }

        var index = clipboardHistory.IndexOf(entry);
        if (index > 0)
        {
            clipboardHistory.Move(index, 0);
            UpdateClipboardHistory();
        }

        if (entry.Png is { Length: > 0 } png)
        {
            clipboard.ReceiveImage(png);
            if (ClipboardEnabled.IsOn)
            {
                model.Refresh();
                SendToClipboardPeers(device => model.SendClipboardImage(device, png));
            }
        }
        else if (entry.Text is { Length: > 0 } text)
        {
            clipboard.Receive(text);
            if (ClipboardEnabled.IsOn)
            {
                model.Refresh();
                SendToClipboardPeers(device => model.SendClipboard(device, text));
            }
        }
    }

    private void DeleteClipboardEntry(object sender, RoutedEventArgs e)
    {
        if (ClipboardEntryFor(sender) is { } entry && clipboardHistory.Remove(entry))
        {
            UpdateClipboardHistory();
        }
    }

    private void ClearClipboardEntries(object sender, RoutedEventArgs e)
    {
        clipboardHistory.Clear();
        UpdateClipboardHistory();
    }

    private void UpdateClipboardHistory()
    {
        ShowClipboardHistory();
        SaveClipboardHistory();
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

                    var entry = new ClipboardEntry(null, png, record.Source, record.Time);
                    clipboardHistory.Add(entry);
                    LoadClipboardPhoto(entry, png);
                    continue;
                }

                if (!string.IsNullOrEmpty(record.Text))
                {
                    clipboardHistory.Add(new ClipboardEntry(record.Text, null, record.Source, record.Time));
                }
            }

            ShowClipboardHistory();
        }
        catch (Exception)
        {
        }
    }

    private void SaveClipboardHistory()
    {
        var snapshot = clipboardHistory.Take(10).ToArray();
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
            ClipboardEntry[] snapshot;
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
                foreach (var entry in snapshot)
                {
                    if (entry.Png is { Length: > 0 } png)
                    {
                        var name = entry.Id + ".png";
                        var path = Path.Combine(directory, name);
                        if (!File.Exists(path))
                        {
                            File.WriteAllBytes(path + ".part", png);
                            File.Move(path + ".part", path, overwrite: true);
                        }
                        records.Add(new ClipboardHistoryRecord { Image = name, Source = entry.Source, Time = entry.Time });
                        keep.Add(name);
                    }
                    else if (entry.Text is { Length: > 0 } text)
                    {
                        records.Add(new ClipboardHistoryRecord { Text = text, Source = entry.Source, Time = entry.Time });
                    }
                }

                var index = Path.Combine(directory, "index.json");
                File.WriteAllText(index + ".part", JsonSerializer.Serialize(records));
                File.Move(index + ".part", index, overwrite: true);

                foreach (var file in Directory.EnumerateFiles(directory, "*.png"))
                {
                    if (!keep.Contains(Path.GetFileName(file)))
                    {
                        TryDelete(file);
                    }
                }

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


    private void ViewDesktop(object sender, RoutedEventArgs e)
    {
        if (screenDirect is not null)
        {
            CancelScreenDirect();
            Render();
            return;
        }

        var peer = desktopPeers.FirstOrDefault(item => item.Id == selectedDesktop);
        if (peer is not null && !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0)
        {
            desktop.View(peer);
        }
        else if (CanScreenDirect(Chosen("screen")))
        {
            StartScreenDirect(displayMode: false);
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

    [JsonPropertyName("source")]
    public string? Source { get; set; }

    [JsonPropertyName("time")]
    public DateTimeOffset? Time { get; set; }
}

public sealed class ClipboardEntry : INotifyPropertyChanged
{
    public ClipboardEntry(string? text, byte[]? png, string? source, DateTimeOffset? time)
    {
        Text = text;
        Png = png;
        Preview = text ?? L.T("Photo");
        Source = source;
        Time = time;
    }

    public string Id { get; } = Guid.NewGuid().ToString("N");

    public string? Text { get; }

    public byte[]? Png { get; }

    public string Preview { get; }

    public string? Source { get; }

    public DateTimeOffset? Time { get; }

    public string Metadata => string.Join(" · ", new[] { Source, Time?.ToLocalTime().ToString("g") }
        .Where(value => !string.IsNullOrEmpty(value)));

    public Visibility MetadataVisibility => Source is null && Time is null ? Visibility.Collapsed : Visibility.Visible;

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
