using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Sidenotes.Core;

namespace Sidenotes.Core.Checks;

/// <summary>
/// Test réel (CI macOS) : l'app Mac compilée, lancée avec « -SidenotesShareTest &lt;fichier&gt; », contre ce client PC.
/// Vérifie le serveur Swift (LocalShareServer) : jumelage, liste, PDF, .sidenotes, PC inconnu et mauvaise clé refusés.
/// </summary>
static class LiveCheck
{
    static void Require(bool condition, string message)
    {
        if (condition) return;
        Console.Error.WriteLine("FAIL: " + message);
        Environment.Exit(1);
    }

    public static async Task RunAsync(string portFile)
    {
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(150));
        var ct = cts.Token;

        var port = 0;
        for (var i = 0; i < 90 && port == 0; i++)
        {
            if (File.Exists(portFile) && int.TryParse(File.ReadAllText(portFile).Trim(), out var p)) port = p;
            else await Task.Delay(1000, ct);
        }
        Require(port > 0, "l'app Mac écoute (port écrit)");
        Console.WriteLine($"App Mac à l'écoute sur le port {port}");

        // Découverte réelle par Bonjour (informatif : le réseau du runner peut filtrer le multicast).
        var found = await MdnsBrowser.BrowseAsync(TimeSpan.FromSeconds(3), ct, log: m => Console.WriteLine("MDNS · " + m));
        var mac = found.FirstOrDefault(d => d.Name == "Mac de test");
        Console.WriteLine(mac != null
            ? $"MDNS OK : « {mac.Name} » ({mac.Kind}) trouvé à {mac.Endpoint}"
            : $"MDNS : « Mac de test » non trouvé ({found.Count} appareil(s) : {string.Join(", ", found.Select(d => d.Name))})");

        var endpoint = new IPEndPoint(IPAddress.Loopback, port);
        string? code = null;
        var pairing = await ShareClient.PairAsync(endpoint, "pc-ci", "PC de test", c => code = c, ct);
        Require(code != null && pairing.Key.Length == 32 && pairing.DeviceName == "Mac de test", "jumelage avec l'app Mac");

        await using (var session = await ShareClient.OpenSessionAsync(endpoint, "pc-ci", "PC de test", pairing.Key, ct))
        {
            var list = await ShareClient.ListAsync(session, ct);
            var notebook = list.FirstOrDefault(n => n.Title == "Carnet de test PC");
            Require(notebook != null, $"carnet de test listé ({list.Count} carnet(s))");
            var pdf = new MemoryStream();
            await ShareClient.DownloadAsync(session, notebook!.Id, "pdf", pdf, ct);
            Require(pdf.Length > 100 && Encoding.ASCII.GetString(pdf.ToArray(), 0, 5) == "%PDF-", "PDF reçu de l'app Mac");
            var archive = new MemoryStream();
            await ShareClient.DownloadAsync(session, notebook.Id, "sidenotes", archive, ct);
            var json = JsonNode.Parse(archive.ToArray()) as JsonObject;
            Require((string?)json?["format"] == "sidenotes-notebook", ".sidenotes reçu de l'app Mac");
            var unknownNotebook = false;
            try { await ShareClient.DownloadAsync(session, Guid.NewGuid().ToString(), "pdf", new MemoryStream(), ct); }
            catch (ShareException) { unknownNotebook = true; }
            Require(unknownNotebook, "carnet inconnu : erreur propre");
            await ShareClient.ByeAsync(session, ct);
            Console.WriteLine($"Reçu : PDF {pdf.Length} o, .sidenotes {archive.Length} o (code de jumelage {code})");
        }

        var unknown = false;
        try { await using var s = await ShareClient.OpenSessionAsync(endpoint, "pc-inconnu", "Intrus", new byte[32], ct); }
        catch (UnknownPcException) { unknown = true; }
        Require(unknown, "PC non jumelé refusé");

        var rejected = false;
        try
        {
            await using var s = await ShareClient.OpenSessionAsync(endpoint, "pc-ci", "PC de test", new byte[32], ct);
            await ShareClient.ListAsync(s, ct);
        }
        catch (ShareException) { rejected = true; }
        Require(rejected, "mauvaise clé refusée");

        Console.WriteLine("PASS: app Mac réelle ↔ client PC (jumelage, liste, PDF, .sidenotes, intrus refusés)");
    }
}
