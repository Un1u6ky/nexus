using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.UI.Xaml;

namespace Nexus.App;

public partial class App : Microsoft.UI.Xaml.Application
{
    const int SwShow = 5;
    const int SwRestore = 9;
    static Mutex? instance;

    private Window? window;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, args) => args.Handled = false;
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var command = LaunchCommand.Read();
        if (command.RegisterOnly)
        {
            ContextMenuRegistration.Ensure();
            Environment.Exit(0);
            return;
        }

        if (command.UninstallCleanup)
        {
            // The installer's uninstall: the same list as Settings › Uninstall Nexus, without the data and the key.
            Nexus.Uninstall.Uninstaller.CleanupForInstaller(
                Nexus.VirtualDisplay.DisplayDriver.IsInstalled(),
                Path.Combine(Nexus.VirtualDisplay.DisplayDriver.PackageFolder, "NexusDisplaySetup.exe"));
            Environment.Exit(0);
            return;
        }

        if (command.AfterUpdate is { } previous)
        {
            Nexus.AppUpdate.AppUpdater.WaitForPrevious(previous);
        }

        instance = new Mutex(true, @"Local\Nexus.App", out var first);
        if (!first)
        {
            instance.Dispose();
            instance = null;
            if (command.Files.Count > 0)
            {
                SendPipe.Deliver(command.Files);
            }
            else
            {
                RevealExisting();
            }

            Environment.Exit(0);
            return;
        }

        if (Environment.ProcessPath is { } exe)
        {
            Nexus.AppUpdate.AppUpdater.RemoveLeftovers(exe);
        }

        window = new MainWindow();
        var main = (MainWindow)window;
        SendPipe.Listen(main.ShowSend);
        if (command.Files.Count > 0 && main.HasTray)
        {
            main.StartSession();
            main.ShowSend(command.Files);
        }
        else if (command.Tray && main.HasTray)
        {
            main.RunInTray();
        }
        else
        {
            // A launch by hand opens with the launch animation; sign-in (--tray) and sending files do not.
            if (new LaunchSplash().Take(trayLaunch: command.Tray, sendLaunch: command.Files.Count > 0))
            {
                main.PlaySplash();
            }

            window.Activate();
            if (command.Files.Count > 0)
            {
                main.ShowSend(command.Files);
            }
        }

        _ = Task.Run(ContextMenuRegistration.Ensure);
    }

    static void RevealExisting()
    {
        var hwnd = IntPtr.Zero;
        for (var attempt = 0; attempt < 50 && hwnd == IntPtr.Zero; attempt++)
        {
            hwnd = FindMainWindow();
            if (hwnd == IntPtr.Zero)
            {
                Thread.Sleep(100);
            }
        }

        if (hwnd == IntPtr.Zero)
        {
            return;
        }

        var foreground = GetForegroundWindow();
        var foregroundThread = GetWindowThreadProcessId(foreground, out _);
        var targetThread = GetWindowThreadProcessId(hwnd, out _);
        var attached = foregroundThread != 0 && targetThread != 0 && foregroundThread != targetThread && AttachThreadInput(foregroundThread, targetThread, true);
        ShowWindow(hwnd, IsIconic(hwnd) ? SwRestore : SwShow);
        SetForegroundWindow(hwnd);
        if (attached)
        {
            AttachThreadInput(foregroundThread, targetThread, false);
        }
    }

    static IntPtr FindMainWindow()
    {
        var current = Environment.ProcessId;
        var found = IntPtr.Zero;
        EnumWindows((hwnd, _) =>
        {
            GetWindowThreadProcessId(hwnd, out var pid);
            if (pid == current || pid == 0)
            {
                return true;
            }

            try
            {
                if (!string.Equals(Process.GetProcessById((int)pid).ProcessName, "Nexus.App", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            catch (Exception)
            {
                return true;
            }

            var title = new StringBuilder(256);
            GetWindowText(hwnd, title, title.Capacity);
            if (!string.Equals(title.ToString(), "Nexus", StringComparison.Ordinal))
            {
                return true;
            }

            found = hwnd;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumProc proc, IntPtr lParam);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int count);

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hwnd, int command);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern bool IsIconic(IntPtr hwnd);

    [DllImport("user32.dll")]
    static extern bool AttachThreadInput(uint from, uint to, bool attach);
}

sealed class LaunchCommand
{
    public bool RegisterOnly { get; private init; }
    /// Run by the installer's uninstall: remove what Nexus registered, then quit without a window.
    public bool UninstallCleanup { get; private init; }
    public bool Tray { get; private init; }
    /// Started by the portable Nexus it replaces: that process id, to wait for.
    public int? AfterUpdate { get; private init; }
    public IReadOnlyList<string> Files { get; private init; } = [];

    public static LaunchCommand Read()
    {
        var args = Environment.GetCommandLineArgs();
        var files = new List<string>();
        var register = false;
        var cleanup = false;
        var tray = false;
        int? afterUpdate = null;
        for (var index = 1; index < args.Length; index++)
        {
            if (args[index] == "--register-menu")
            {
                register = true;
            }
            else if (args[index] == "--after-update" && index + 1 < args.Length)
            {
                afterUpdate = int.TryParse(args[++index], out var id) ? id : null;
            }
            else if (args[index] == "--uninstall-cleanup")
            {
                cleanup = true;
            }
            else if (args[index] == "--tray")
            {
                tray = true;
            }
            else if (args[index] == "--send-list" && index + 1 < args.Length)
            {
                var list = args[++index];
                try
                {
                    files.AddRange(File.ReadAllLines(list).Where(line => line.Length > 0));
                }
                catch (Exception)
                {
                }

                try
                {
                    File.Delete(list);
                }
                catch (Exception)
                {
                }
            }
            else if (args[index] != "--send" && !args[index].StartsWith('-'))
            {
                files.Add(args[index]);
            }
        }

        return new LaunchCommand { RegisterOnly = register, UninstallCleanup = cleanup, Tray = tray, Files = files, AfterUpdate = afterUpdate };
    }
}
