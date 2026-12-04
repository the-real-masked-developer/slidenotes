using System.Text;
using System.Text.RegularExpressions;

namespace Sidenotes.Core;

/// <summary>Noms de fichiers Windows sûrs, et anciennes versions gardées (5 dernières).</summary>
public static class FileNames
{
    static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    };
    // Interdits sous Windows, même quand le PC de test tourne sous Linux.
    static readonly char[] Invalid = "<>:\"/\\|?*".ToCharArray().Concat(Enumerable.Range(0, 32).Select(i => (char)i)).ToArray();

    public const int KeptVersions = 5;

    public static string Safe(string title)
    {
        var builder = new StringBuilder();
        foreach (var c in title.Trim()) builder.Append(Invalid.Contains(c) ? '-' : c);
        var name = builder.ToString().Trim().TrimEnd('.', ' ');
        if (name.Length > 80) name = name[..80].TrimEnd('.', ' ');
        if (name.Length == 0) name = "Sans titre";
        if (Reserved.Contains(name)) name += "_";
        return name;
    }

    /// <summary>Nom libre dans le dossier : « Titre », sinon « Titre (2) », « Titre (3) »…</summary>
    public static string Unique(string baseName, Func<string, bool> taken)
    {
        if (!taken(baseName)) return baseName;
        for (var i = 2; ; i++)
        {
            var candidate = $"{baseName} ({i})";
            if (!taken(candidate)) return candidate;
        }
    }

    /// <summary>Range l'ancienne version dans « .versions » (avant remplacement) et n'en garde que 5.</summary>
    public static void KeepPrevious(string file, DateTime now)
    {
        if (!File.Exists(file)) return;
        var folder = Path.Combine(Path.GetDirectoryName(file)!, ".versions");
        Directory.CreateDirectory(folder);
        var name = Path.GetFileNameWithoutExtension(file);
        var extension = Path.GetExtension(file);
        var stamp = now.ToString("yyyy-MM-dd HH-mm-ss");
        var target = Path.Combine(folder, $"{name} ({stamp}){extension}");
        for (var i = 2; File.Exists(target); i++) target = Path.Combine(folder, $"{name} ({stamp}-{i}){extension}");
        File.Move(file, target);

        var pattern = new Regex("^" + Regex.Escape(name) + @" \(\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}(-\d+)?\)" + Regex.Escape(extension) + "$");
        var versions = Directory.GetFiles(folder).Where(f => pattern.IsMatch(Path.GetFileName(f)))
                                .OrderByDescending(f => Path.GetFileName(f), StringComparer.Ordinal).ToList();
        foreach (var old in versions.Skip(KeptVersions)) File.Delete(old);
    }
}
