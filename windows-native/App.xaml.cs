using Microsoft.UI.Xaml;

namespace Auralis.Standalone;

public partial class App : Application
{
    private LibraryWindow? window;

    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new LibraryWindow();
        window.Activate();
    }
}
