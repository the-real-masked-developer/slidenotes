using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;
using Sidenotes.Core;

namespace Sidenotes.PC;

public partial class MainWindow : Window
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string RunValue = "Sidenotes";
    static readonly CultureInfo French = CultureInfo.GetCultureInfo("fr-FR");

    readonly ShareStore _store;
    readonly SyncService _service;
    readonly CancellationTokenSource _stop = new();
    bool _settingStartup;
    string _notebookSignature = "";

    public sealed record DeviceRow(string Id, string Name, string Glyph, string Detail, Brush DetailBrush,
                                   Visibility PairVisibility, Visibility CopyVisibility, Visibility ForgetVisibility, bool Idle);
    public sealed record NotebookRow(string Title, string Device, int Pages, string Copied, string Pdf);

    public MainWindow()
    {
        InitializeComponent();
        var data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Sidenotes");
        _store = new ShareStore(data, new DpapiProtector());
        _service = new SyncService(_store);
        _service.Changed += () => Dispatcher.InvokeAsync(Refresh);
        Loaded += (_, _) =>
        {
            SetUpStartup();
            Refresh();
            _ = Task.Run(() => _service.RunAsync(_stop.Token));
        };
        Closing += (_, _) => _stop.Cancel();
    }

    // MARK: Affichage

    void Refresh()
    {
        StatusText.Text = _service.Status;
        var devices = _service.Devices();
        NoDeviceHelp.Visibility = devices.Any(d => d.Online) ? Visibility.Collapsed : Visibility.Visible;
        DeviceList.ItemsSource = devices.Select(Row).ToList();
        FolderText.Text = _store.Destination + " ";
        RefreshNotebooks(force: false);
    }

    DeviceRow Row(DeviceState d)
    {
        var glyph = d.Kind switch { "iPhone" => "", "Mac" => "", _ => "" };
        static string Then(string message) => string.IsNullOrEmpty(message) ? "" : " · " + message;
        string detail;
        if (d.Busy || d.NeedsPairing) detail = d.Message;
        else if (!d.Paired) detail = "En ligne · pas encore jumelé" + Then(d.Message);
        else if (d.Online) detail = "En ligne · jumelé" + (d.LastCopy is DateTime t ? " · dernière copie " + When(t) : "") + Then(d.Message);
        else detail = "Hors ligne · " + (d.LastCopy is DateTime t2 ? "dernière copie " + When(t2) : "pas encore copié")
                      + " · ouvre Sidenotes sur l'appareil pour copier";
        var brush = (Brush)FindResource(d.Online && !d.NeedsPairing ? "Online" : "Muted");
        var canPair = d.Online && (!d.Paired || d.NeedsPairing);
        var canCopy = d.Online && d.Paired && !d.NeedsPairing;
        return new DeviceRow(d.Id, d.Name, glyph, detail, brush,
                             canPair ? Visibility.Visible : Visibility.Collapsed,
                             canCopy ? Visibility.Visible : Visibility.Collapsed,
                             d.Paired ? Visibility.Visible : Visibility.Collapsed, !d.Busy);
    }

    static string When(DateTime t)
    {
        var day = t.Date == DateTime.Today ? "aujourd'hui" : t.Date == DateTime.Today.AddDays(-1) ? "hier" : "le " + t.ToString("d MMM", French);
        return $"{day} à {t.ToString("HH:mm", French)}";
    }

    void RefreshNotebooks(bool force)
    {
        var copied = _store.Copied;
        var query = SearchBox.Text.Trim();
        var signature = $"{copied.Count}|{(copied.Count == 0 ? DateTime.MinValue : copied.Max(c => c.CopiedAt)):O}|{query}";
        if (!force && signature == _notebookSignature) return;      // garde la sélection et le défilement
        _notebookSignature = signature;
        SearchHint.Visibility = query.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        NoNotebookHelp.Visibility = copied.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        NotebookList.Visibility = copied.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        var compare = French.CompareInfo;
        NotebookList.ItemsSource = copied
            .Where(c => query.Length == 0 || compare.IndexOf(c.Title, query, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0)
            .OrderByDescending(c => c.CopiedAt)
            .Select(c => new NotebookRow(c.Title,
                                         _store.Device(c.DeviceId)?.Name ?? Path.GetFileName(Path.GetDirectoryName(c.PdfPath)) ?? "",
                                         c.Pages, When(c.CopiedAt), c.PdfPath))
            .ToList();
    }

    // MARK: Appareils

    static string? IdOf(object sender) => (sender as FrameworkElement)?.Tag as string;

    void Pair_Click(object sender, RoutedEventArgs e)
    {
        var device = _service.Devices().FirstOrDefault(d => d.Id == IdOf(sender));
        if (device == null) return;
        new PairWindow(_service, device) { Owner = this }.ShowDialog();
        Refresh();
        if (_service.Devices().Any(d => d.Id == device.Id && d.Paired && !d.NeedsPairing))
            _ = Task.Run(() => CopyQuietly(device.Id));
    }

    async void Copy_Click(object sender, RoutedEventArgs e)
    {
        if (IdOf(sender) is not string id) return;
        await Task.Run(() => CopyQuietly(id));
    }

    async Task CopyQuietly(string id)
    {
        try { await _service.CopyAsync(id, _stop.Token); }
        catch (OperationCanceledException) { }
    }

    void Forget_Click(object sender, RoutedEventArgs e)
    {
        var device = _service.Devices().FirstOrDefault(d => d.Id == IdOf(sender));
        if (device == null) return;
        var answer = MessageBox.Show(this,
            $"Oublier « {device.Name} » ?\n\nLes carnets déjà copiés restent sur ce PC. Pour copier à nouveau, il faudra rejumeler l'appareil.",
            "Sidenotes", MessageBoxButton.YesNo, MessageBoxImage.Question);
        if (answer == MessageBoxResult.Yes) _service.Forget(device.Id);
    }

    // MARK: Carnets

    void Search_Changed(object sender, System.Windows.Controls.TextChangedEventArgs e) => RefreshNotebooks(force: true);

    void OpenPdf_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is string path) Open(path);
    }

    void Notebook_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (NotebookList.SelectedItem is NotebookRow row) Open(row.Pdf);
    }

    void Open(string path)
    {
        if (!File.Exists(path))
        {
            MessageBox.Show(this, "Ce fichier n'est plus là (déplacé ou supprimé). Il sera recopié à la prochaine modification du carnet.",
                            "Sidenotes", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
    }

    void OpenFolder_Click(object sender, RoutedEventArgs e)
    {
        Directory.CreateDirectory(_store.Destination);
        Process.Start(new ProcessStartInfo("explorer.exe", $"\"{_store.Destination}\"") { UseShellExecute = true });
    }

    void ChangeFolder_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFolderDialog { Title = "Où copier tes carnets ?", InitialDirectory = _store.Destination };
        if (dialog.ShowDialog(this) != true) return;
        _store.Destination = dialog.FolderName;
        Refresh();
    }

    // MARK: Lancement avec Windows

    void SetUpStartup()
    {
        if (!_store.StartupConfigured)
        {
            SetStartup(true);                   // première ouverture : copie automatique dès l'allumage du PC
            _store.StartupConfigured = true;
        }
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        _settingStartup = true;
        StartupBox.IsChecked = key?.GetValue(RunValue) != null;
        _settingStartup = false;
    }

    void Startup_Changed(object sender, RoutedEventArgs e)
    {
        if (!_settingStartup) SetStartup(StartupBox.IsChecked == true);
    }

    static void SetStartup(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on && Environment.ProcessPath is string exe) key.SetValue(RunValue, $"\"{exe}\" --reduit");
        else key.DeleteValue(RunValue, throwOnMissingValue: false);
    }
}
