using System.Net;

namespace Sidenotes.Core;

/// <summary>Ce que l'écran du PC affiche pour un appareil.</summary>
public sealed record DeviceState(string Id, string Name, string Kind, bool Online, bool Paired, bool NeedsPairing,
                                 bool Busy, DateTime? LastCopy, string Message, IPEndPoint? Endpoint);

/// <summary>
/// Cherche les appareils toutes les 10 s et copie les carnets des appareils jumelés en ligne toutes les 60 s :
/// seulement les carnets modifiés, en PDF et en .sidenotes, sans jamais rien supprimer sur le PC.
/// </summary>
public sealed class SyncService
{
    public static readonly TimeSpan BrowseInterval = TimeSpan.FromSeconds(10);
    public static readonly TimeSpan CopyInterval = TimeSpan.FromSeconds(60);
    /// <summary>Un appareil non revu depuis ce délai est « hors ligne ».</summary>
    public static readonly TimeSpan OnlineFor = TimeSpan.FromSeconds(35);

    readonly ShareStore _store;
    readonly Func<CancellationToken, Task<List<DiscoveredDevice>>> _browse;
    readonly Func<DateTime> _now;
    readonly object _lock = new();
    readonly Dictionary<string, (DiscoveredDevice Device, DateTime Seen)> _seen = new();
    readonly Dictionary<string, string> _messages = new();
    readonly Dictionary<string, DateTime> _lastAttempt = new();
    readonly HashSet<string> _busy = new();
    readonly HashSet<string> _needsPairing = new();
    readonly SemaphoreSlim _copyGate = new(1, 1);

    public event Action? Changed;
    public string Status { get; private set; } = "Recherche de tes iPad, iPhone et Mac sur le Wi-Fi…";

    public SyncService(ShareStore store, Func<CancellationToken, Task<List<DiscoveredDevice>>>? browse = null, Func<DateTime>? now = null)
    {
        _store = store;
        _browse = browse ?? (ct => MdnsBrowser.BrowseAsync(TimeSpan.FromSeconds(1.5), ct));
        _now = now ?? (() => DateTime.Now);
    }

    void Notify() => Changed?.Invoke();

    public List<DeviceState> Devices()
    {
        var now = _now();
        var paired = _store.Devices;
        lock (_lock)
        {
            var list = new List<DeviceState>();
            foreach (var p in paired)
            {
                var online = _seen.TryGetValue(p.Id, out var s) && now - s.Seen < OnlineFor;
                list.Add(new DeviceState(p.Id, online ? s.Device.Name : p.Name, p.Kind, online, true, _needsPairing.Contains(p.Id),
                                         _busy.Contains(p.Id), p.LastCopy, _messages.GetValueOrDefault(p.Id, ""), online ? s.Device.Endpoint : null));
            }
            foreach (var (id, s) in _seen)
            {
                if (paired.Any(p => p.Id == id) || now - s.Seen >= OnlineFor) continue;
                list.Add(new DeviceState(id, s.Device.Name, s.Device.Kind, true, false, false, _busy.Contains(id), null,
                                         _messages.GetValueOrDefault(id, ""), s.Device.Endpoint));
            }
            return list.OrderByDescending(d => d.Online).ThenBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        }
    }

    public async Task RunAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            await BrowseOnceAsync(ct);
            foreach (var device in Devices().Where(d => d.Paired && d.Online && !d.NeedsPairing && !d.Busy))
            {
                var due = !_lastAttempt.TryGetValue(device.Id, out var last) || _now() - last >= CopyInterval;
                if (due) await CopyAsync(device.Id, ct);
            }
            try { await Task.Delay(BrowseInterval, ct); } catch (OperationCanceledException) { break; }
        }
    }

    public async Task BrowseOnceAsync(CancellationToken ct)
    {
        List<DiscoveredDevice> found;
        try { found = await _browse(ct); }
        catch (OperationCanceledException) { throw; }
        catch (Exception) { found = []; }
        var now = _now();
        lock (_lock) foreach (var d in found) _seen[d.Id] = (d, now);
        var online = Devices().Count(d => d.Online);
        Status = online switch
        {
            0 => "Aucun appareil trouvé : ouvre Sidenotes sur ton iPad, iPhone ou Mac (Réglages › Données › Partage avec ton PC), sur le même Wi-Fi.",
            1 => "1 appareil trouvé sur le Wi-Fi.",
            _ => $"{online} appareils trouvés sur le Wi-Fi.",
        };
        Notify();
    }

    public async Task<PairingResult> PairAsync(string deviceId, Action<string> showCode, CancellationToken ct)
    {
        var device = Devices().FirstOrDefault(d => d.Id == deviceId && d.Endpoint != null) ?? throw new ShareException("Appareil hors ligne");
        SetBusy(deviceId, true, "Jumelage en cours…");
        try
        {
            var result = await ShareClient.PairAsync(device.Endpoint!, _store.PcId, _store.PcName, showCode, ct);
            _store.AddPairing(result, device.Kind);
            lock (_lock) { _needsPairing.Remove(deviceId); _lastAttempt.Remove(deviceId); }
            SetBusy(deviceId, false, "Jumelé ✓");
            return result;
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            SetBusy(deviceId, false, e is ShareException ? e.Message : "Jumelage impossible");
            throw;
        }
        catch (OperationCanceledException)
        {
            SetBusy(deviceId, false, "");
            throw;
        }
    }

    public void Forget(string deviceId)
    {
        _store.Forget(deviceId);
        lock (_lock) { _needsPairing.Remove(deviceId); _messages.Remove(deviceId); }
        Notify();
    }

    void SetBusy(string id, bool busy, string message)
    {
        lock (_lock)
        {
            if (busy) _busy.Add(id); else _busy.Remove(id);
            _messages[id] = message;
        }
        Notify();
    }

    /// <summary>Copie les carnets modifiés d'un appareil jumelé en ligne. Renvoie le nombre de carnets copiés.</summary>
    public async Task<int> CopyAsync(string deviceId, CancellationToken ct)
    {
        var device = Devices().FirstOrDefault(d => d.Id == deviceId);
        var key = _store.KeyFor(deviceId);
        if (device?.Endpoint == null || key == null) return 0;
        await _copyGate.WaitAsync(ct);
        lock (_lock) _lastAttempt[deviceId] = _now();
        SetBusy(deviceId, true, "Copie en cours…");
        var copied = 0;
        try
        {
            await using var connection = await ShareClient.OpenSessionAsync(device.Endpoint, _store.PcId, _store.PcName, key, ct);
            var notebooks = await ShareClient.ListAsync(connection, ct);
            var folder = Path.Combine(_store.Destination, FileNames.Safe(_store.Device(deviceId)?.Name ?? device.Name));
            Directory.CreateDirectory(folder);
            var skipped = 0;
            foreach (var notebook in notebooks)
            {
                ct.ThrowIfCancellationRequested();
                var previous = _store.Copy(deviceId, notebook.Id);
                if (previous != null && previous.Updated == notebook.Updated && File.Exists(previous.PdfPath) && File.Exists(previous.ArchivePath))
                    continue;
                SetBusy(deviceId, true, $"Copie de « {notebook.Title} »…");
                if (await CopyNotebookAsync(connection, deviceId, folder, notebook, previous, ct)) copied++;
                else skipped++;
            }
            await ShareClient.ByeAsync(connection, ct);
            _store.Update(deviceId, d => d.LastCopy = _now());
            var summary = copied switch { 0 => "À jour", 1 => "1 carnet copié", _ => $"{copied} carnets copiés" };
            if (skipped > 0) summary += $" · {skipped} à recopier (fichier ouvert sur le PC ?)";
            SetBusy(deviceId, false, summary);
        }
        catch (UnknownPcException e)
        {
            lock (_lock) _needsPairing.Add(deviceId);
            SetBusy(deviceId, false, e.Message);
        }
        catch (OperationCanceledException)
        {
            SetBusy(deviceId, false, "");
            throw;
        }
        catch (Exception e)
        {
            SetBusy(deviceId, false, e is ShareException ? e.Message : "Copie interrompue : " + e.Message);
        }
        finally
        {
            _copyGate.Release();
        }
        return copied;
    }

    async Task<bool> CopyNotebookAsync(DeviceConnection connection, string deviceId, string folder, NotebookInfo notebook,
                                       CopiedNotebook? previous, CancellationToken ct)
    {
        var others = _store.Copied.Where(c => c.DeviceId == deviceId && c.NotebookId != notebook.Id)
                                  .Select(c => Path.GetFileNameWithoutExtension(c.PdfPath)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var previousName = previous == null ? null : Path.GetFileNameWithoutExtension(previous.PdfPath);
        var wanted = FileNames.Safe(notebook.Title);
        var name = previousName != null && FileNames.Safe(previous!.Title) == wanted
            ? previousName
            : FileNames.Unique(wanted, n => others.Contains(n)
                || (!string.Equals(n, previousName, StringComparison.OrdinalIgnoreCase)
                    && (File.Exists(Path.Combine(folder, n + ".pdf")) || File.Exists(Path.Combine(folder, n + ".sidenotes")))));
        var pdf = Path.Combine(folder, name + ".pdf");
        var archive = Path.Combine(folder, name + ".sidenotes");

        // Téléchargement complet dans des fichiers temporaires, vérifiés, avant de toucher aux fichiers existants.
        var pdfPart = pdf + ".part";
        var archivePart = archive + ".part";
        try
        {
            await using (var output = File.Create(pdfPart)) await ShareClient.DownloadAsync(connection, notebook.Id, "pdf", output, ct);
            await using (var output = File.Create(archivePart)) await ShareClient.DownloadAsync(connection, notebook.Id, "sidenotes", output, ct);
        }
        catch
        {
            TryDelete(pdfPart);
            TryDelete(archivePart);
            throw;
        }

        try
        {
            var now = _now();
            if (previous != null && !string.Equals(previous.PdfPath, pdf, StringComparison.OrdinalIgnoreCase))
            {
                // Titre changé : l'ancienne copie part dans les versions, rien n'est perdu.
                FileNames.KeepPrevious(previous.PdfPath, now);
                FileNames.KeepPrevious(previous.ArchivePath, now);
            }
            FileNames.KeepPrevious(pdf, now);
            FileNames.KeepPrevious(archive, now);
            File.Move(pdfPart, pdf);
            File.Move(archivePart, archive);
        }
        catch (IOException)
        {
            TryDelete(pdfPart);
            TryDelete(archivePart);
            return false;                // fichier ouvert dans un lecteur PDF : nouvel essai au prochain passage
        }
        catch (UnauthorizedAccessException)
        {
            TryDelete(pdfPart);
            TryDelete(archivePart);
            return false;
        }

        _store.Record(new CopiedNotebook
        {
            DeviceId = deviceId, NotebookId = notebook.Id, Title = notebook.Title, Updated = notebook.Updated,
            Pages = notebook.Pages, PdfPath = pdf, ArchivePath = archive, CopiedAt = _now(),
        });
        return true;
    }

    static void TryDelete(string file)
    {
        try { File.Delete(file); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }
}
