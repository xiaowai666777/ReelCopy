using System.Windows;

namespace ReelCopy.Desktop;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (MainWindow == null) new MainWindow().Show();
    }
}
