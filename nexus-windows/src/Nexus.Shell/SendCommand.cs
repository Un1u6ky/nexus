using System.Runtime.InteropServices;
using System.Text;

namespace Nexus.Shell;

[ComVisible(true)]
[Guid("c4a7e1b2-9d30-4f58-8a16-3e7b5c9d2f41")]
[ClassInterface(ClassInterfaceType.None)]
[ComDefaultInterface(typeof(IExplorerCommand))]
public sealed class SendCommand : IExplorerCommand
{
    const uint SigdnFileSystemPath = 0x80058000;
    const int DesktopAppPolicy = 0x00020012;
    const int BreakawayEnableProcessTree = 0x1;
    const uint ExtendedStartupInfoPresent = 0x00080000;

    public int GetTitle(IntPtr items, out IntPtr name)
    {
        name = Marshal.StringToCoTaskMemUni("Nexus");
        return 0;
    }

    public int GetIcon(IntPtr items, out IntPtr icon)
    {
        var path = Path.Combine(Home(), "Assets", "Nexus.ico");
        if (!File.Exists(path))
        {
            icon = IntPtr.Zero;
            return unchecked((int)0x80004001);
        }

        icon = Marshal.StringToCoTaskMemUni(path);
        return 0;
    }

    public int GetToolTip(IntPtr items, out IntPtr tip)
    {
        tip = IntPtr.Zero;
        return unchecked((int)0x80004001);
    }

    public int GetCanonicalName(out Guid command)
    {
        command = new Guid("c4a7e1b2-9d30-4f58-8a16-3e7b5c9d2f41");
        return 0;
    }

    public int GetState(IntPtr items, bool okToBeSlow, out uint state)
    {
        state = 0;
        return 0;
    }

    public int Invoke(IntPtr items, IntPtr bindContext)
    {
        try
        {
            var paths = Paths(items);
            if (paths.Count == 0)
            {
                return 0;
            }

            Launch(paths);
            return 0;
        }
        catch (Exception)
        {
            return unchecked((int)0x80004005);
        }
    }

    public int GetFlags(out uint flags)
    {
        flags = 0x200;
        return 0;
    }

    public int EnumSubCommands(out IntPtr commands)
    {
        commands = IntPtr.Zero;
        return unchecked((int)0x80004001);
    }

    static List<string> Paths(IntPtr items)
    {
        var paths = new List<string>();
        if (items == IntPtr.Zero)
        {
            return paths;
        }

        var array = (IShellItemArray)Marshal.GetObjectForIUnknown(items);
        array.GetCount(out var count);
        for (uint index = 0; index < count; index++)
        {
            array.GetItemAt(index, out var item);
            item.GetDisplayName(SigdnFileSystemPath, out var name);
            var path = Marshal.PtrToStringUni(name);
            Marshal.FreeCoTaskMem(name);
            if (!string.IsNullOrWhiteSpace(path))
            {
                paths.Add(path);
            }
        }

        return paths;
    }

    static void Launch(IReadOnlyList<string> paths)
    {
        var host = HostPath();
        var arguments = new List<string> { "--send" };
        var length = host.Length;
        foreach (var path in paths)
        {
            length += path.Length + 3;
        }

        if (length > 30000)
        {
            var list = Path.Combine(Path.GetTempPath(), "nexus-send-" + Guid.NewGuid().ToString("N") + ".txt");
            File.WriteAllLines(list, paths);
            arguments.Add("--send-list");
            arguments.Add(list);
        }
        else
        {
            arguments.AddRange(paths);
        }

        if (!StartBreakaway(host, arguments))
        {
            var start = new System.Diagnostics.ProcessStartInfo(host)
            {
                UseShellExecute = false,
                WorkingDirectory = Path.GetDirectoryName(host) ?? "",
            };
            foreach (var argument in arguments)
            {
                start.ArgumentList.Add(argument);
            }

            System.Diagnostics.Process.Start(start);
        }
    }

    static string Home()
    {
        var location = typeof(SendCommand).Assembly.Location;
        if (!string.IsNullOrEmpty(location))
        {
            return Path.GetDirectoryName(location)!;
        }

        return AppContext.BaseDirectory;
    }

    static string HostPath()
    {
        var host = Path.Combine(Home(), "host.txt");
        if (File.Exists(host))
        {
            var path = File.ReadAllText(host).Trim();
            if (File.Exists(path))
            {
                return path;
            }
        }

        return Path.GetFullPath(Path.Combine(Home(), "..", "Nexus.App.exe"));
    }

    static bool StartBreakaway(string exe, IReadOnlyList<string> arguments)
    {
        var command = new StringBuilder();
        command.Append('"').Append(exe).Append('"');
        foreach (var argument in arguments)
        {
            command.Append(' ').Append(Quote(argument));
        }

        var size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        if (size == IntPtr.Zero)
        {
            return false;
        }

        var attributes = Marshal.AllocHGlobal(size);
        var policy = Marshal.AllocHGlobal(4);
        try
        {
            if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref size))
            {
                return false;
            }

            Marshal.WriteInt32(policy, BreakawayEnableProcessTree);
            if (!UpdateProcThreadAttribute(attributes, 0, (IntPtr)DesktopAppPolicy, policy, (IntPtr)4, IntPtr.Zero, IntPtr.Zero))
            {
                return false;
            }

            var startup = new STARTUPINFOEX
            {
                StartupInfo = new STARTUPINFO { cb = Marshal.SizeOf<STARTUPINFOEX>() },
                lpAttributeList = attributes,
            };
            var text = new StringBuilder(command.ToString(), 32768);
            if (!CreateProcessW(exe, text, IntPtr.Zero, IntPtr.Zero, false, ExtendedStartupInfoPresent, IntPtr.Zero, Path.GetDirectoryName(exe), ref startup, out var process))
            {
                return false;
            }

            CloseHandle(process.hProcess);
            CloseHandle(process.hThread);
            return true;
        }
        finally
        {
            DeleteProcThreadAttributeList(attributes);
            Marshal.FreeHGlobal(attributes);
            Marshal.FreeHGlobal(policy);
        }
    }

    static string Quote(string value)
    {
        if (value.Length == 0)
        {
            return "\"\"";
        }

        if (value.IndexOfAny([' ', '\t', '"']) < 0)
        {
            return value;
        }

        return "\"" + value.Replace("\"", "\\\"") + "\"";
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFOEX
    {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool InitializeProcThreadAttributeList(IntPtr attributeList, int count, int flags, ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool UpdateProcThreadAttribute(IntPtr attributeList, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returnSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern void DeleteProcThreadAttributeList(IntPtr attributeList);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessW(string application, StringBuilder command, IntPtr processAttributes, IntPtr threadAttributes, bool inherit, uint flags, IntPtr environment, string? directory, ref STARTUPINFOEX startup, out PROCESS_INFORMATION process);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);
}

[ComImport]
[Guid("a08ce4d0-fa25-44ab-b57c-c7b1c323e0b9")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IExplorerCommand
{
    [PreserveSig]
    int GetTitle(IntPtr items, out IntPtr name);

    [PreserveSig]
    int GetIcon(IntPtr items, out IntPtr icon);

    [PreserveSig]
    int GetToolTip(IntPtr items, out IntPtr tip);

    [PreserveSig]
    int GetCanonicalName(out Guid command);

    [PreserveSig]
    int GetState(IntPtr items, [MarshalAs(UnmanagedType.Bool)] bool okToBeSlow, out uint state);

    [PreserveSig]
    int Invoke(IntPtr items, IntPtr bindContext);

    [PreserveSig]
    int GetFlags(out uint flags);

    [PreserveSig]
    int EnumSubCommands(out IntPtr commands);
}

[ComImport]
[Guid("b63ea76d-1f85-456f-a19c-48159efa858b")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IShellItemArray
{
    void BindToHandler(IntPtr bindContext, ref Guid handler, ref Guid result, out IntPtr output);

    void GetPropertyStore(int flags, ref Guid result, out IntPtr output);

    void GetPropertyDescriptionList(IntPtr key, ref Guid result, out IntPtr output);

    void GetAttributes(int flags, uint mask, out uint attributes);

    void GetCount(out uint count);

    void GetItemAt(uint index, out IShellItem item);

    void EnumItems(out IntPtr enumerator);
}

[ComImport]
[Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IShellItem
{
    void BindToHandler(IntPtr bindContext, ref Guid handler, ref Guid result, out IntPtr output);

    void GetParent(out IShellItem parent);

    void GetDisplayName(uint name, out IntPtr path);

    void GetAttributes(uint mask, out uint attributes);

    void Compare(IShellItem other, uint hint, out int order);
}
