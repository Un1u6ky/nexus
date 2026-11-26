namespace Nexus.RemoteDesktop;

/// Text this library shows on its own: monitor names in the window's list and the viewer window's title.
public static class DesktopText
{
    /// Turns an English line into the window's language. The app sets it; the library has no strings table.
    public static Func<string, string> Translate { get; set; } = text => text;

    /// "Display 2", or "Display 1 · main" for the main monitor, in the window's language.
    public static string MonitorName(int number, bool primary)
    {
        var name = Translate("Display") + " " + number.ToString(System.Globalization.CultureInfo.InvariantCulture);
        return primary ? name + " · " + Translate("main") : name;
    }
}
