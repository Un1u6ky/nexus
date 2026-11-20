using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace Nexus.App;

/// <summary>
/// Registers Nexus with Windows notifications without a package: an app id under
/// HKCU\Software\Classes\AppUserModelId with a name and an icon, and a COM class that Windows calls
/// when a notification or one of its buttons is clicked. The Windows App SDK registration needs a
/// runtime package that a plain install and the portable exe do not have, so Nexus does it itself.
/// </summary>
sealed class ToastRegistration : IDisposable
{
    public const string AppId = "Nexus.App";
    static readonly Guid ActivatorId = new("6E1A4B3C-2F7D-4C59-9B8E-5D0C3A7F1E24");
    /// Passed to Nexus.App.exe when Windows starts it for a click on a notification.
    public const string LaunchArgument = "-ToastActivated";

    readonly Action<string> invoked;
    Thread? thread;
    readonly ManualResetEventSlim stop = new();

    public ToastRegistration(Action<string> invoked)
    {
        this.invoked = invoked;
    }

    /// Writes the registry entries and starts listening for clicks. Throws if the registry cannot be written.
    public void Register()
    {
        var exe = Environment.ProcessPath ?? throw new InvalidOperationException("no process path");
        using (var app = Registry.CurrentUser.CreateSubKey($@"Software\Classes\AppUserModelId\{AppId}"))
        {
            app.SetValue("DisplayName", "Nexus");
            app.SetValue("CustomActivator", ActivatorId.ToString("B"));
            if (Icon() is { } icon)
            {
                app.SetValue("IconUri", icon);
            }
        }

        using (var server = Registry.CurrentUser.CreateSubKey($@"Software\Classes\CLSID\{ActivatorId:B}\LocalServer32"))
        {
            server.SetValue("", $"\"{exe}\" {LaunchArgument}");
        }

        // The class is registered from its own MTA thread: Windows calls it on an RPC thread,
        // not through the window's message loop.
        var ready = new ManualResetEventSlim();
        Exception? failure = null;
        thread = new Thread(() =>
        {
            uint cookie = 0;
            try
            {
                var factory = new Factory(new ClickHandler(invoked));
                var id = ActivatorId;
                Marshal.ThrowExceptionForHR(CoRegisterClassObject(ref id, factory, ClsctxLocalServer, RegclsMultipleUse, out cookie));
            }
            catch (Exception error)
            {
                failure = error;
            }

            ready.Set();
            if (failure is null)
            {
                stop.Wait();
                CoRevokeClassObject(cookie);
            }
        })
        { IsBackground = true, Name = "Nexus notification clicks" };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
        ready.Wait();
        if (failure is not null)
        {
            throw failure;
        }
    }

    /// The notification icon has to be a file that stays. The portable exe unpacks its assets into a
    /// temporary folder, so the icon is copied next to the settings.
    static string? Icon()
    {
        try
        {
            var source = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.png");
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
            var target = Path.Combine(folder, "notification-icon.png");
            if (File.Exists(source) && (!File.Exists(target) || new FileInfo(target).Length != new FileInfo(source).Length))
            {
                Directory.CreateDirectory(folder);
                File.Copy(source, target, true);
            }

            return File.Exists(target) ? target : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    public void Dispose()
    {
        stop.Set();
        thread?.Join(TimeSpan.FromSeconds(1));
        thread = null;
    }

    const uint ClsctxLocalServer = 4;
    const uint RegclsMultipleUse = 1;

    [DllImport("ole32.dll")]
    static extern int CoRegisterClassObject(ref Guid rclsid, [MarshalAs(UnmanagedType.IUnknown)] object pUnk, uint dwClsContext, uint flags, out uint lpdwRegister);

    [DllImport("ole32.dll")]
    static extern int CoRevokeClassObject(uint dwRegister);

    [ComImport]
    [Guid("53E31837-6600-4A81-9395-75CFFE746F94")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface INotificationActivationCallback
    {
        void Activate([MarshalAs(UnmanagedType.LPWStr)] string appUserModelId, [MarshalAs(UnmanagedType.LPWStr)] string invokedArgs, IntPtr data, uint count);
    }

    [ComImport]
    [Guid("00000001-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IClassFactory
    {
        [PreserveSig]
        int CreateInstance(IntPtr outer, ref Guid riid, out IntPtr instance);

        [PreserveSig]
        int LockServer([MarshalAs(UnmanagedType.Bool)] bool fLock);
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    public sealed class ClickHandler(Action<string> invoked) : INotificationActivationCallback
    {
        public void Activate(string appUserModelId, string invokedArgs, IntPtr data, uint count)
        {
            try
            {
                invoked(WithInput(invokedArgs ?? "", data, count));
            }
            catch (Exception)
            {
            }
        }
    }

    /// What was typed into the notification's text boxes (NOTIFICATION_USER_INPUT_DATA, a key and a value
    /// per box) joins the arguments as "input.&lt;id&gt;=text", so the handler gets it in the same line.
    static string WithInput(string arguments, IntPtr data, uint count)
    {
        if (data == IntPtr.Zero || count == 0)
        {
            return arguments;
        }

        var values = new Dictionary<string, string>();
        for (var index = 0; index < count; index++)
        {
            var entry = data + index * 2 * IntPtr.Size;
            var key = Marshal.PtrToStringUni(Marshal.ReadIntPtr(entry));
            var value = Marshal.PtrToStringUni(Marshal.ReadIntPtr(entry + IntPtr.Size));
            if (!string.IsNullOrEmpty(key))
            {
                values["input." + key] = value ?? "";
            }
        }

        var extra = Nexus.PhoneNotifications.ToastPayload.Arguments(values);
        return extra.Length == 0 ? arguments : arguments.Length == 0 ? extra : arguments + "&" + extra;
    }

    [ComVisible(true)]
    [ClassInterface(ClassInterfaceType.None)]
    public sealed class Factory(ClickHandler activator) : IClassFactory
    {
        const int NoAggregation = unchecked((int)0x80040110);
        const int NoInterface = unchecked((int)0x80004002);
        static readonly Guid Unknown = new("00000000-0000-0000-C000-000000000046");

        public int CreateInstance(IntPtr outer, ref Guid riid, out IntPtr instance)
        {
            instance = IntPtr.Zero;
            if (outer != IntPtr.Zero)
            {
                return NoAggregation;
            }

            if (riid == typeof(INotificationActivationCallback).GUID)
            {
                instance = Marshal.GetComInterfaceForObject(activator, typeof(INotificationActivationCallback));
                return 0;
            }

            if (riid == Unknown)
            {
                instance = Marshal.GetIUnknownForObject(activator);
                return 0;
            }

            return NoInterface;
        }

        public int LockServer(bool fLock) => 0;
    }
}
