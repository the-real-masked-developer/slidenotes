using System.Windows;
using System.Windows.Media;
using Sidenotes.Core;

namespace Sidenotes.PC;

/// <summary>Jumelage : le même code s'affiche ici et sur l'appareil ; l'utilisateur accepte sur l'appareil.</summary>
public partial class PairWindow : Window
{
    readonly CancellationTokenSource _cancel = new();

    public PairWindow(SyncService service, DeviceState device)
    {
        InitializeComponent();
        var kind = string.IsNullOrEmpty(device.Kind) ? "appareil" : device.Kind;
        Heading.Text = $"Jumeler « {device.Name} »";
        Steps.Text = $"1. Sur ton {kind}, Sidenotes affiche une demande.\n"
                   + "2. Vérifie que le code est le même des deux côtés.\n"
                   + $"3. Sur ton {kind}, touche « Le code est le même ».";
        Loaded += async (_, _) =>
        {
            try
            {
                await service.PairAsync(device.Id, code => Dispatcher.Invoke(() =>
                {
                    CodeText.Text = code;
                    Result.Text = $"En attente de ta réponse sur ton {kind} (2 minutes au plus)…";
                }), _cancel.Token);
                Result.Text = "Jumelé ✓ La copie de tes carnets commence.";
                Result.Foreground = (Brush)FindResource("Online");
                CloseButton.Content = "Terminer";
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                Result.Text = ex is ShareException ? ex.Message : "Jumelage impossible : " + ex.Message;
                CloseButton.Content = "Fermer";
            }
        };
        Closing += (_, _) => _cancel.Cancel();
    }

    void Close_Click(object sender, RoutedEventArgs e) => Close();
}
