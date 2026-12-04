using System.Text.Json;

namespace Sidenotes.Core;

/// <summary>Réglages du PC et liste des appareils jumelés et carnets copiés (fichiers JSON dans le dossier de l'app).</summary>
public sealed class ShareStore
{
    sealed class State
    {
        public string PcId { get; set; } = "";
        public string? PcName { get; set; }
        public string? Destination { get; set; }
        public bool StartupConfigured { get; set; }
        public List<PairedDevice> Devices { get; set; } = [];
        public List<CopiedNotebook> Copied { get; set; } = [];
    }

    static readonly JsonSerializerOptions Options = new() { WriteIndented = true };
    readonly string _file;
    readonly IKeyProtector _protector;
    readonly object _lock = new();
    State _state;

    public ShareStore(string dataFolder, IKeyProtector protector)
    {
        Directory.CreateDirectory(dataFolder);
        _file = Path.Combine(dataFolder, "sidenotes-pc.json");
        _protector = protector;
        _state = Load(_file);
        if (string.IsNullOrEmpty(_state.PcId)) { _state.PcId = Guid.NewGuid().ToString(); Save(); }
    }

    static State Load(string file)
    {
        try
        {
            if (File.Exists(file)) return JsonSerializer.Deserialize<State>(File.ReadAllText(file), Options) ?? new State();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            // Fichier illisible : on le garde de côté plutôt que de l'écraser.
            try { File.Copy(file, file + ".illisible-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"), true); } catch (IOException) { }
        }
        return new State();
    }

    public void Save()
    {
        lock (_lock)
        {
            var temp = _file + ".tmp";
            File.WriteAllText(temp, JsonSerializer.Serialize(_state, Options));
            File.Move(temp, _file, true);
        }
    }

    public string PcId => _state.PcId;

    public string PcName
    {
        get => string.IsNullOrWhiteSpace(_state.PcName) ? Environment.MachineName : _state.PcName!;
        set { _state.PcName = value; Save(); }
    }

    public static string DefaultDestination =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Sidenotes");

    public string Destination
    {
        get => string.IsNullOrWhiteSpace(_state.Destination) ? DefaultDestination : _state.Destination!;
        set { _state.Destination = value; Save(); }
    }

    /// <summary>Le lancement avec Windows a déjà été réglé une première fois (ensuite, le choix de l'utilisateur est respecté).</summary>
    public bool StartupConfigured
    {
        get => _state.StartupConfigured;
        set { _state.StartupConfigured = value; Save(); }
    }

    public List<PairedDevice> Devices { get { lock (_lock) return _state.Devices.ToList(); } }
    public List<CopiedNotebook> Copied { get { lock (_lock) return _state.Copied.ToList(); } }

    public PairedDevice? Device(string id) { lock (_lock) return _state.Devices.FirstOrDefault(d => d.Id == id); }

    public byte[]? KeyFor(string deviceId)
    {
        var device = Device(deviceId);
        if (device == null || device.ProtectedKey.Length == 0) return null;
        try { return _protector.Unprotect(Convert.FromBase64String(device.ProtectedKey)); }
        catch (Exception e) when (e is FormatException or System.Security.Cryptography.CryptographicException) { return null; }
    }

    public void AddPairing(PairingResult result, string kind)
    {
        lock (_lock)
        {
            _state.Devices.RemoveAll(d => d.Id == result.DeviceId);
            _state.Devices.Add(new PairedDevice
            {
                Id = result.DeviceId, Name = result.DeviceName, Kind = kind,
                ProtectedKey = Convert.ToBase64String(_protector.Protect(result.Key)), PairedAt = DateTime.Now,
            });
        }
        Save();
    }

    /// <summary>Oublie l'appareil ; les carnets déjà copiés restent sur le PC.</summary>
    public void Forget(string deviceId)
    {
        lock (_lock) _state.Devices.RemoveAll(d => d.Id == deviceId);
        Save();
    }

    public void Update(string deviceId, Action<PairedDevice> change)
    {
        lock (_lock)
        {
            var device = _state.Devices.FirstOrDefault(d => d.Id == deviceId);
            if (device == null) return;
            change(device);
        }
        Save();
    }

    public CopiedNotebook? Copy(string deviceId, string notebookId)
    {
        lock (_lock) return _state.Copied.FirstOrDefault(c => c.DeviceId == deviceId && c.NotebookId == notebookId);
    }

    public void Record(CopiedNotebook copy)
    {
        lock (_lock)
        {
            _state.Copied.RemoveAll(c => c.DeviceId == copy.DeviceId && c.NotebookId == copy.NotebookId);
            _state.Copied.Add(copy);
        }
        Save();
    }
}
