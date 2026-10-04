using Microsoft.UI.Xaml;

namespace Nexus.App;

public partial class App : Microsoft.UI.Xaml.Application
{
    private Window? window;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, args) => args.Handled = false;
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new MainWindow();
        window.Activate();
    }
}
