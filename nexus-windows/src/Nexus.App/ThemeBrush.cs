using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace Nexus.App;

/// Theme brushes for elements the window builds in code. `Application.Current.Resources["…"]` hands out the
/// brush of the theme Nexus started in, and nothing swaps it later, so a card built in the light theme stayed
/// light after Windows went dark. Here each key gets one brush of its own, and a theme change repaints it with
/// the colour of the new theme, so every element that holds it follows without being built again.
public static class ThemeBrush
{
    static readonly Dictionary<string, SolidColorBrush> brushes = new(StringComparer.Ordinal);
    static readonly Dictionary<string, Brush> others = new(StringComparer.Ordinal);
    static ElementTheme theme = ElementTheme.Default;

    /// The brush for a theme resource key, such as `TextFillColorSecondaryBrush`. Call it on the window's thread.
    public static Brush Get(string key)
    {
        if (brushes.TryGetValue(key, out var kept))
        {
            return kept;
        }

        if (others.TryGetValue(key, out var other))
        {
            return other;
        }

        switch (Find(key, theme))
        {
            case SolidColorBrush solid:
                var brush = new SolidColorBrush(solid.Color) { Opacity = solid.Opacity };
                brushes[key] = brush;
                return brush;
            case Brush found:
                others[key] = found;
                return found;
            default:
                return new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        }
    }

    /// The window's theme changed: repaint every brush handed out so far with the colours of the new one.
    public static void Apply(ElementTheme next)
    {
        if (next == theme)
        {
            return;
        }

        theme = next;
        foreach (var (key, brush) in brushes)
        {
            if (Find(key, next) is SolidColorBrush solid)
            {
                brush.Color = solid.Color;
                brush.Opacity = solid.Opacity;
            }
        }
    }

    /// The resource of `key` in the theme dictionary of `wanted`, searching the app's dictionaries and the
    /// WinUI ones merged into them. The dark dictionary of WinUI is called "Default". In high contrast, or when
    /// nothing is found, the plain lookup answers.
    static object? Find(string key, ElementTheme wanted)
    {
        var resources = Application.Current.Resources;
        if (wanted != ElementTheme.Default && !HighContrast())
        {
            var names = wanted == ElementTheme.Light ? new[] { "Light" } : new[] { "Dark", "Default" };
            if (Search(resources, key, names, 0) is { } themed)
            {
                return themed;
            }
        }

        return resources.TryGetValue(key, out var plain) ? plain : null;
    }

    static object? Search(ResourceDictionary dictionary, string key, string[] names, int depth)
    {
        foreach (var name in names)
        {
            if (dictionary.ThemeDictionaries.TryGetValue(name, out var entry) && entry is ResourceDictionary themed && themed.TryGetValue(key, out var value))
            {
                return value;
            }
        }

        if (depth > 4)
        {
            return null;
        }

        foreach (var merged in dictionary.MergedDictionaries)
        {
            if (Search(merged, key, names, depth + 1) is { } found)
            {
                return found;
            }
        }

        return null;
    }

    static bool HighContrast()
    {
        try
        {
            return new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast;
        }
        catch (Exception)
        {
            return false;
        }
    }
}
