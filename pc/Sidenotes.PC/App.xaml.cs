using System.Windows;

namespace Sidenotes.PC;

public partial class App : Application
{
    Mutex? _single;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        _single = new Mutex(true, "Sidenotes.PC.UneSeuleFois", out var first);
        if (!first)
        {
            MessageBox.Show("Sidenotes pour PC est déjà ouvert (regarde dans la barre des tâches).", "Sidenotes",
                            MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }
        var window = new MainWindow();
        if (e.Args.Contains("--reduit")) window.WindowState = WindowState.Minimized;
        MainWindow = window;
        window.Show();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _single?.Dispose();
        base.OnExit(e);
    }
}
