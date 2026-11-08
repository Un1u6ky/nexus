using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.ActivityHandoff;

/// Reads the address of the front tab of Edge, Chrome, Brave, Opera, Vivaldi, or Firefox through UI
/// Automation: the address bar is the first edit field of the browser window. Windows asks nothing for this.
public static class BrowserTab
{
    static readonly string[] Browsers = { "msedge", "chrome", "brave", "opera", "vivaldi", "firefox", "arc" };

    const int TreeScopeDescendants = 4;
    const int ControlTypeProperty = 30003;
    const int EditControlType = 50004;
    const int ValueProperty = 30045;
    static readonly Guid AutomationClass = new("ff48dba4-60ef-4201-aa87-54103eef594e");
    static readonly Guid AutomationInterface = new("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee");

    /// The address in the browser window nearest the top, or null when no browser shows a page.
    public static string? Read()
    {
        try
        {
            foreach (var window in BrowserWindows())
            {
                if (AddressOf(window) is string address && address.Length > 0)
                {
                    return address;
                }
            }
        }
        catch (Exception)
        {
        }

        return null;
    }

    /// Visible top-level windows of browsers, front to back.
    static List<IntPtr> BrowserWindows()
    {
        var processes = new Dictionary<uint, bool>();
        var found = new List<IntPtr>();
        EnumWindows((window, _) =>
        {
            if (!IsWindowVisible(window) || GetWindowTextLength(window) == 0)
            {
                return true;
            }

            GetWindowThreadProcessId(window, out var pid);
            if (!processes.TryGetValue(pid, out var browser))
            {
                try
                {
                    using var process = Process.GetProcessById((int)pid);
                    browser = Browsers.Contains(process.ProcessName.ToLowerInvariant());
                }
                catch (Exception)
                {
                    browser = false;
                }

                processes[pid] = browser;
            }

            if (browser)
            {
                found.Add(window);
            }

            return true;
        }, IntPtr.Zero);
        return found;
    }

    static string? AddressOf(IntPtr window)
    {
        var classId = AutomationClass;
        var interfaceId = AutomationInterface;
        if (CoCreateInstance(ref classId, IntPtr.Zero, 1, ref interfaceId, out var automation) < 0 || automation == IntPtr.Zero)
        {
            return null;
        }

        IntPtr element = IntPtr.Zero, condition = IntPtr.Zero, edit = IntPtr.Zero;
        try
        {
            if (Call<ElementFromHandleFn>(automation, 6)(automation, window, out element) < 0 || element == IntPtr.Zero)
            {
                return null;
            }

            var editType = new Variant { Type = 3, Value = EditControlType };
            if (Call<PropertyConditionFn>(automation, 23)(automation, ControlTypeProperty, editType, out condition) < 0 || condition == IntPtr.Zero)
            {
                return null;
            }

            if (Call<FindFirstFn>(element, 5)(element, TreeScopeDescendants, condition, out edit) < 0 || edit == IntPtr.Zero)
            {
                return null;
            }

            var value = new Variant();
            if (Call<PropertyValueFn>(edit, 10)(edit, ValueProperty, ref value) < 0)
            {
                return null;
            }

            try
            {
                return value.Type == 8 && value.Value != 0 ? Marshal.PtrToStringBSTR((IntPtr)value.Value)?.Trim() : null;
            }
            finally
            {
                VariantClear(ref value);
            }
        }
        finally
        {
            foreach (var pointer in new[] { edit, condition, element, automation })
            {
                if (pointer != IntPtr.Zero)
                {
                    Marshal.Release(pointer);
                }
            }
        }
    }

    static T Call<T>(IntPtr instance, int slot) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(instance), slot * IntPtr.Size));

    [StructLayout(LayoutKind.Sequential)]
    struct Variant
    {
        public ushort Type;
        public ushort Reserved1;
        public ushort Reserved2;
        public ushort Reserved3;
        public long Value;
        public long Extra;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int ElementFromHandleFn(IntPtr self, IntPtr window, out IntPtr element);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int PropertyConditionFn(IntPtr self, int property, Variant value, out IntPtr condition);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int FindFirstFn(IntPtr self, int scope, IntPtr condition, out IntPtr found);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int PropertyValueFn(IntPtr self, int property, ref Variant value);

    delegate bool EnumWindowsProc(IntPtr window, IntPtr data);

    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumWindowsProc callback, IntPtr data);

    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr window);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowTextLength(IntPtr window);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);

    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid classId, IntPtr outer, int context, ref Guid interfaceId, out IntPtr instance);

    [DllImport("oleaut32.dll")]
    static extern int VariantClear(ref Variant value);
}
