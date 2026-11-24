using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.Localization;

namespace Nexus.App;

/// Settings › Log: the event log in a window of its own, with the Verbose switch, as the Mac's log sheet.
public sealed partial class MainWindow
{
    private Window? logWindow;
    private ListView? logList;
    private TextBlock? logEmpty;

    private void ShowLog(object sender, RoutedEventArgs e)
    {
        if (logWindow is not null)
        {
            logWindow.Activate();
            return;
        }

        var verbose = new ToggleSwitch
        {
            Header = L.T("Verbose"),
            IsOn = model.Verbose,
        };
        verbose.Toggled += (_, _) =>
        {
            model.Verbose = verbose.IsOn;
            ShowLogEmpty();
        };
        var title = new TextBlock { Text = L.T("Log"), Style = (Style)Application.Current.Resources["TitleTextBlockStyle"], VerticalAlignment = VerticalAlignment.Center };
        var header = new Grid { ColumnSpacing = 12 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(title);
        Grid.SetColumn(verbose, 1);
        header.Children.Add(verbose);
        logList = new ListView { SelectionMode = ListViewSelectionMode.None, ItemTemplate = LogTemplate(), ItemsSource = model.Lines };
        logEmpty = Small();
        var root = new Grid { Padding = new Thickness(20, 40, 20, 20), RowSpacing = 12 };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.Children.Add(header);
        Grid.SetRow(logList, 1);
        root.Children.Add(logList);
        Grid.SetRow(logEmpty, 1);
        root.Children.Add(logEmpty);
        logWindow = new Window
        {
            Title = L.T("Nexus log"),
            Content = root,
            SystemBackdrop = new Microsoft.UI.Xaml.Media.MicaBackdrop(),
        };
        logWindow.ExtendsContentIntoTitleBar = true;
        logWindow.AppWindow.Resize(new Windows.Graphics.SizeInt32(760, 560));
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.ico");
        if (File.Exists(icon))
        {
            logWindow.AppWindow.SetIcon(icon);
        }

        logWindow.Closed += (_, _) =>
        {
            logWindow = null;
            logList = null;
            logEmpty = null;
        };
        logWindow.Activate();
        ShowLogEmpty();
        ScrollLogToEnd();
    }

    /// An empty log says what fills it, so it does not look broken.
    private void ShowLogEmpty()
    {
        if (logEmpty is null)
        {
            return;
        }

        logEmpty.Text = L.T(model.Verbose
            ? "Nothing logged yet."
            : "Nothing logged yet. Turn on Verbose to see the devices found and lost too.");
        logEmpty.Visibility = model.Lines.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Keeps the open log at its newest line.
    private void RenderLog()
    {
        if (model.Lines.Count == shownLogLines)
        {
            return;
        }

        shownLogLines = model.Lines.Count;
        ShowLogEmpty();
        ScrollLogToEnd();
    }

    private void ScrollLogToEnd()
    {
        if (logList is not null && model.Lines.Count > 0)
        {
            logList.ScrollIntoView(model.Lines[^1]);
        }
    }
}
