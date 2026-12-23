using Microsoft.UI.Xaml.Controls;
using Nexus.Localization;

namespace Nexus.App;

public sealed partial class MainWindow
{
    private ToggleSwitch quietShare = null!;
    private ToggleSwitch quietLocal = null!;
    private TextBlock quietStatus = null!;
    private bool renderingQuiet;

    private void BuildQuietSettings()
    {
        quietShare = RowSwitch(L.T("Share Do Not Disturb"), hub.Quiet.Enabled);
        quietLocal = RowSwitch(L.T("Do not disturb"), false);
        quietStatus = Small("");
        NotificationsQuiet.Children.Add(GroupTitle(L.T("Quiet mode")));
        NotificationsQuiet.Children.Add(SettingRow("Share Do Not Disturb", "Keep Do Not Disturb in sync with trusted devices.", quietShare));
        NotificationsQuiet.Children.Add(SettingRow("Do not disturb", "Silence notifications on this PC.", quietLocal));
        NotificationsQuiet.Children.Add(quietStatus);
        quietShare.Toggled += (_, _) => { if (!renderingQuiet) hub.Quiet.SetEnabled(quietShare.IsOn); };
        quietLocal.Toggled += (_, _) => { if (!renderingQuiet) hub.Quiet.SetLocal(quietLocal.IsOn); };
        UiText.Translate(NotificationsQuiet);
        RenderQuietSettings();
    }

    private void RenderQuietSettings()
    {
        renderingQuiet = true;
        quietShare.IsOn = hub.Quiet.Enabled;
        quietLocal.IsEnabled = hub.Quiet.Enabled && hub.Quiet.Current.HasValue;
        quietLocal.IsOn = hub.Quiet.Current == true;
        quietStatus.Text = hub.Quiet.ApplyFailed ? L.T("Could not change Do Not Disturb.")
            : hub.Quiet.Enabled && hub.Quiet.Current is null ? L.T("Windows does not report its Do Not Disturb state.") : "";
        renderingQuiet = false;
    }
}
