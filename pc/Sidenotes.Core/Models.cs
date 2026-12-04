using System.Net;

namespace Sidenotes.Core;

/// <summary>Appareil Apple annoncé sur le Wi-Fi (service Bonjour _sidenotes._tcp).</summary>
public sealed record DiscoveredDevice(string Id, string Name, string Kind, IPEndPoint Endpoint);

/// <summary>Carnet annoncé par l'appareil.</summary>
public sealed record NotebookInfo(string Id, string Title, double Updated, int Pages);

/// <summary>Appareil jumelé (la clé est protégée par Windows, voir IKeyProtector).</summary>
public sealed class PairedDevice
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Kind { get; set; } = "";
    public string ProtectedKey { get; set; } = "";
    public DateTime PairedAt { get; set; }
    public DateTime? LastCopy { get; set; }
    public string? LastAddress { get; set; }
    public int LastPort { get; set; }
}

/// <summary>Carnet déjà copié sur le PC.</summary>
public sealed class CopiedNotebook
{
    public string DeviceId { get; set; } = "";
    public string NotebookId { get; set; } = "";
    public string Title { get; set; } = "";
    public double Updated { get; set; }
    public int Pages { get; set; }
    public string PdfPath { get; set; } = "";
    public string ArchivePath { get; set; } = "";
    public DateTime CopiedAt { get; set; }
}

/// <summary>Protection de la clé de jumelage au repos (Windows : DPAPI, utilisateur courant).</summary>
public interface IKeyProtector
{
    byte[] Protect(byte[] data);
    byte[] Unprotect(byte[] data);
}
