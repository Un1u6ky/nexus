using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Media;
using Nexus.Protocol;

namespace Nexus.App;

/// The icon of a device in every device list: a white Segoe glyph on a circle in the platform's colour, so
/// a Mac, a Windows PC, a Linux computer, an iPhone, and an Android phone each look different at a glance.
/// A list item gives either its platform or its device id; an id is looked up among the devices Nexus knows.
public sealed partial class PlatformLook : IValueConverter
{
    /// The resource key the row templates use.
    public const string Key = "PlatformLook";

    /// Finds the platform of a device id. The window fills it in from the session.
    public static Func<Guid, DevicePlatform?> Lookup { get; set; } = _ => null;

    /// Whether the device behind an id is an iPad. The window fills it in too.
    public static Func<Guid, bool> TabletLookup { get; set; } = _ => false;

    public static string Glyph(DevicePlatform? platform, bool isIPad = false) => isIPad && platform == DevicePlatform.Ios ? "\uE70A" : platform switch
    {
        DevicePlatform.Macos => "",
        DevicePlatform.Windows => "",
        DevicePlatform.Linux => "",
        DevicePlatform.Ios => "",
        DevicePlatform.Android => "",
        DevicePlatform.Web => "\uE774",
        _ => "",
    };

    /// Mac in Apple's grey, Windows in its blue, Linux in Ubuntu orange, iPhone in Apple's blue, Android in its green.
    public static Windows.UI.Color Color(DevicePlatform? platform) => platform switch
    {
        DevicePlatform.Macos => Windows.UI.Color.FromArgb(255, 99, 99, 102),
        DevicePlatform.Windows => Windows.UI.Color.FromArgb(255, 0, 120, 212),
        DevicePlatform.Linux => Windows.UI.Color.FromArgb(255, 233, 84, 32),
        DevicePlatform.Ios => Windows.UI.Color.FromArgb(255, 10, 132, 255),
        DevicePlatform.Android => Windows.UI.Color.FromArgb(255, 61, 180, 105),
        DevicePlatform.Web => Windows.UI.Color.FromArgb(255, 48, 148, 152),
        _ => Windows.UI.Color.FromArgb(255, 142, 142, 147),
    };

    /// One brush per platform and one for an unknown device, made on first use on the window's thread.
    /// A binding pass asks for a brush for every row, so a new one each time only fed the collector.
    static readonly Dictionary<DevicePlatform, SolidColorBrush> brushes = new();
    static SolidColorBrush? fallbackBrush;

    public static SolidColorBrush BrushFor(DevicePlatform? platform)
    {
        if (platform is not DevicePlatform known)
        {
            return fallbackBrush ??= new SolidColorBrush(Color(null));
        }

        if (!brushes.TryGetValue(known, out var brush))
        {
            brush = new SolidColorBrush(Color(known));
            brushes[known] = brush;
        }

        return brush;
    }

    public object Convert(object value, Type targetType, object parameter, string language)
    {
        DevicePlatform? platform = value switch
        {
            DevicePlatform known => known,
            Guid id => Lookup(id),
            _ => null,
        };
        var isIPad = value is Guid tabletId && TabletLookup(tabletId);
        return parameter as string == "brush" ? BrushFor(platform) : Glyph(platform, isIPad);
    }

    public object ConvertBack(object value, Type targetType, object parameter, string language) => throw new NotSupportedException();
}
