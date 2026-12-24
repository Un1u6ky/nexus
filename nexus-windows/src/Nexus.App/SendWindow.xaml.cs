using System.Collections.ObjectModel;
using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Nexus.DeviceDiscovery;
using Nexus.FileTransfer;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.Protocol;
using Windows.Graphics;
using Windows.Storage;
using Windows.Storage.FileProperties;
using WinRT.Interop;

namespace Nexus.App;

public sealed partial class SendWindow : Window
{
    readonly SessionModel model;
    readonly ObservableCollection<SendTarget> targets = new();
    string[] paths = [];
    bool sending;

    public SendWindow(SessionModel model)
    {
        this.model = model;
        InitializeComponent();
        if (Content is FrameworkElement root)
        {
            UiText.Attach(root);
        }

        Devices.ItemsSource = targets;
        AppWindow.Resize(new SizeInt32(680, 420));
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.ico");
        if (File.Exists(icon))
        {
            AppWindow.SetIcon(icon);
        }

        model.Changed += Refresh;
        Closed += (_, _) => model.Changed -= Refresh;
        PlaceNearCursor();
    }

    public void Offer(IReadOnlyList<string> files)
    {
        paths = files.Where(path => !string.IsNullOrWhiteSpace(path)).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        sending = false;
        Status.Text = "";
        if (paths.Length == 0)
        {
            FileName.Text = "";
            FileSize.Text = "";
        }
        else if (paths.Length == 1)
        {
            FileName.Text = Path.GetFileName(paths[0]);
            FileSize.Text = Describe(paths[0]);
        }
        else
        {
            FileName.Text = paths.Length + " items";
            FileSize.Text = string.Join(", ", paths.Take(3).Select(Path.GetFileName));
        }

        _ = LoadIconAsync();
        Refresh();
        BringForward();
    }

    void Refresh()
    {
        if (!DispatcherQueue.HasThreadAccess)
        {
            DispatcherQueue.TryEnqueue(Refresh);
            return;
        }

        if (!string.IsNullOrEmpty(model.StartupError))
        {
            EmptyText.Text = model.StartupError;
            EmptyText.Visibility = Visibility.Visible;
            Devices.Visibility = Visibility.Collapsed;
            return;
        }

        var chosen = targets.Select(item => item.Device.DeviceId).ToHashSet();
        var available = model.Devices.Where(device => device.Trust == TrustState.Trusted && device.CanSendFiles).OrderBy(device => device.DeviceName, StringComparer.OrdinalIgnoreCase).ToList();
        var ids = available.Select(device => device.DeviceId).ToHashSet();
        if (!chosen.SetEquals(ids))
        {
            targets.Clear();
            foreach (var device in available)
            {
                targets.Add(new SendTarget(device));
            }
        }

        var empty = targets.Count == 0;
        EmptyText.Text = model.Trusted.Any(record => record.State == TrustState.Trusted)
            ? "Looking for devices…"
            : "Confirm a device on the Confirm devices page in Nexus first.";
        EmptyText.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        Devices.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
    }

    async void DeviceClicked(object sender, ItemClickEventArgs e)
    {
        if (sending || e.ClickedItem is not SendTarget target || paths.Length == 0)
        {
            return;
        }

        if (!model.IsRunning)
        {
            Status.Text = "Nexus is still starting.";
            return;
        }

        sending = true;
        Status.Text = $"Sending to {target.Name}.";
        model.Select(target.Device);
        await model.SendAsync(paths);
        Close();
    }

    async Task LoadIconAsync()
    {
        if (paths.Length != 1)
        {
            FileIcon.Source = null;
            FallbackIcon.Symbol = Symbol.Page2;
            return;
        }

        var path = paths[0];
        try
        {
            var source = new BitmapImage();
            if (Directory.Exists(path))
            {
                FallbackIcon.Symbol = Symbol.Folder;
                var folder = await StorageFolder.GetFolderFromPathAsync(path);
                var thumb = await folder.GetThumbnailAsync(ThumbnailMode.SingleItem, 96);
                await source.SetSourceAsync(thumb);
            }
            else
            {
                FallbackIcon.Symbol = Symbol.Page2;
                var file = await StorageFile.GetFileFromPathAsync(path);
                var thumb = await file.GetThumbnailAsync(ThumbnailMode.SingleItem, 96);
                await source.SetSourceAsync(thumb);
            }

            if (paths.Length == 1 && string.Equals(paths[0], path, StringComparison.OrdinalIgnoreCase))
            {
                FileIcon.Source = source;
            }
        }
        catch (Exception)
        {
            FileIcon.Source = null;
        }
    }

    static string Describe(string path)
    {
        if (Directory.Exists(path))
        {
            return "Folder";
        }

        try
        {
            return ByteFormat.Format(new FileInfo(path).Length);
        }
        catch (Exception)
        {
            return "";
        }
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

    void PlaceNearCursor()
    {
        GetCursorPos(out var cursor);
        var hwnd = WindowNative.GetWindowHandle(this);
        var area = DisplayArea.GetFromWindowId(Microsoft.UI.Win32Interop.GetWindowIdFromWindow(hwnd), DisplayAreaFallback.Primary);
        var work = area.WorkArea;
        const int width = 680;
        const int height = 420;
        var x = Math.Clamp(cursor.X - width / 2, work.X, Math.Max(work.X, work.X + work.Width - width));
        var y = Math.Clamp(cursor.Y - 48, work.Y, Math.Max(work.Y, work.Y + work.Height - height));
        AppWindow.MoveAndResize(new RectInt32(x, y, width, height));
    }

    [DllImport("user32.dll")]
    static extern bool GetCursorPos(out POINT point);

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

    [StructLayout(LayoutKind.Sequential)]
    struct POINT
    {
        public int X;
        public int Y;
    }
}

public sealed class SendTarget
{
    public SendTarget(NearbyDevice device)
    {
        Device = device;
    }

    public NearbyDevice Device { get; }

    public string Name => Device.DeviceName;

    public string Detail
    {
        get
        {
            var platform = Device.IsIPad ? "iPadOS" : Device.Platform switch
            {
                DevicePlatform.Macos => "Mac",
                DevicePlatform.Windows => "Windows",
                DevicePlatform.Ios => "iPhone",
                DevicePlatform.Android => "Android",
                DevicePlatform.Linux => "Linux",
                DevicePlatform.Web => "Web",
                _ => "Computer",
            };
            // Bound straight to the row, so the window walk never reaches it: translated here.
            return Device.Trust == TrustState.Trusted ? L.T(platform) + " · " + L.T("Trusted") : L.T(platform);
        }
    }
}
