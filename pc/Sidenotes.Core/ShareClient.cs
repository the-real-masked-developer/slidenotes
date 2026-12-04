using System.Net;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace Sidenotes.Core;

public sealed record PairingResult(string DeviceId, string DeviceName, byte[] Key);

/// <summary>Côté PC du protocole (docs/design/PARTAGE_PC.md).</summary>
public static class ShareClient
{
    static string B64(byte[] data) => Convert.ToBase64String(data);

    static byte[] FromB64(JsonObject message, string key)
    {
        try { return Convert.FromBase64String((string?)message[key] ?? throw new ShareException("Réponse incomplète")); }
        catch (FormatException) { throw new ShareException("Réponse illisible"); }
    }

    static string Type(JsonObject message) => (string?)message["t"] ?? "";

    /// <summary>
    /// Jumelage : <paramref name="showCode"/> reçoit le code à comparer pendant que l'utilisateur répond sur l'appareil
    /// (jusqu'à 2 minutes).
    /// </summary>
    public static async Task<PairingResult> PairAsync(IPEndPoint endpoint, string pcId, string pcName,
                                                      Action<string> showCode, CancellationToken ct)
    {
        await using var connection = await DeviceConnection.ConnectAsync(endpoint, ct);
        using var key = ShareCrypto.NewKey();
        var pcPublic = ShareCrypto.PublicX963(key);
        await connection.SendJsonAsync(new JsonObject
        {
            ["t"] = "hello", ["v"] = 1, ["mode"] = "pair", ["pc"] = pcId, ["name"] = pcName, ["pub"] = B64(pcPublic),
        }, ct);

        var commit = await connection.ReadJsonAsync(ct);
        if (Type(commit) != "commit") throw new ShareException("L'appareil a refusé le jumelage");
        var deviceId = (string?)commit["dev"] ?? throw new ShareException("Réponse incomplète");
        var deviceName = (string?)commit["name"] ?? "Appareil";
        var devicePublic = FromB64(commit, "pub");
        var commitment = FromB64(commit, "c");

        var pcNonce = ShareCrypto.Random32();
        await connection.SendJsonAsync(new JsonObject { ["t"] = "nonce", ["n"] = B64(pcNonce) }, ct);
        var reveal = await connection.ReadJsonAsync(ct);
        if (Type(reveal) == "refused") throw new ShareException("L'appareil affiche déjà une autre demande : réessaie dans un instant");
        if (Type(reveal) != "reveal") throw new ShareException("Réponse inattendue");
        var deviceNonce = FromB64(reveal, "n");
        if (!ShareCrypto.Same(commitment, ShareCrypto.Commitment(devicePublic, pcPublic, deviceNonce)))
            throw new ShareException("Le code de l'appareil n'est pas authentique : jumelage annulé");

        byte[] pairingKey;
        try { pairingKey = ShareCrypto.PairingKey(key, devicePublic, pcNonce, deviceNonce); }
        catch (CryptographicException) { throw new ShareException("Clé de l'appareil invalide"); }
        showCode(ShareCrypto.CodeText(ShareCrypto.Code(pcPublic, devicePublic, pcNonce, deviceNonce)));

        var answer = await connection.ReadJsonAsync(ct, TimeSpan.FromSeconds(125));
        if (Type(answer) == "refused") throw new ShareException("Jumelage refusé sur l'appareil");
        if (Type(answer) != "paired" || !ShareCrypto.Same(FromB64(answer, "proof"), ShareCrypto.DeviceProof(pairingKey)))
            throw new ShareException("Jumelage non confirmé");
        await connection.SendJsonAsync(new JsonObject { ["t"] = "ack", ["proof"] = B64(ShareCrypto.PcProof(pairingKey)) }, ct);
        return new PairingResult(deviceId, deviceName, pairingKey);
    }

    /// <summary>Ouvre une session chiffrée. <see cref="UnknownPcException"/> si l'appareil ne connaît plus ce PC.</summary>
    public static async Task<DeviceConnection> OpenSessionAsync(IPEndPoint endpoint, string pcId, string pcName,
                                                                byte[] pairingKey, CancellationToken ct)
    {
        var connection = await DeviceConnection.ConnectAsync(endpoint, ct);
        try
        {
            var pcNonce = ShareCrypto.Random32();
            await connection.SendJsonAsync(new JsonObject
            {
                ["t"] = "hello", ["v"] = 1, ["mode"] = "session", ["pc"] = pcId, ["name"] = pcName, ["n"] = B64(pcNonce),
            }, ct);
            var welcome = await connection.ReadJsonAsync(ct);
            if (Type(welcome) == "unknown") throw new UnknownPcException();
            if (Type(welcome) != "welcome") throw new ShareException("Réponse inattendue");
            connection.StartSession(ShareCrypto.SessionKey(pairingKey, pcNonce, FromB64(welcome, "n")));
            return connection;
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }
    }

    public static async Task<List<NotebookInfo>> ListAsync(DeviceConnection connection, CancellationToken ct)
    {
        await connection.SendSealedJsonAsync(new JsonObject { ["t"] = "list" }, ct);
        var reply = await connection.ReadSealedJsonAsync(ct);
        if (Type(reply) != "list" || reply["notebooks"] is not JsonArray items) throw new ShareException("Liste illisible");
        var result = new List<NotebookInfo>();
        foreach (var item in items.OfType<JsonObject>())
        {
            var id = (string?)item["id"];
            if (string.IsNullOrEmpty(id)) continue;
            result.Add(new NotebookInfo(id, (string?)item["title"] ?? "Sans titre",
                                        item["updated"]?.GetValue<double>() ?? 0, item["pages"]?.GetValue<int>() ?? 0));
        }
        return result;
    }

    /// <summary>Télécharge un carnet (« pdf » ou « sidenotes ») dans <paramref name="destination"/> ; vérifie taille et empreinte.</summary>
    public static async Task DownloadAsync(DeviceConnection connection, string notebookId, string format,
                                           Stream destination, CancellationToken ct)
    {
        await connection.SendSealedJsonAsync(new JsonObject { ["t"] = "get", ["id"] = notebookId, ["format"] = format }, ct);
        var header = await connection.ReadSealedJsonAsync(ct);
        if (Type(header) == "error") throw new ShareException((string?)header["message"] ?? "Copie impossible");
        if (Type(header) != "file") throw new ShareException("Réponse inattendue");
        var size = header["size"]?.GetValue<long>() ?? -1;
        if (size < 0) throw new ShareException("Taille inconnue");
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        long received = 0;
        while (received < size)
        {
            var (kind, payload) = await connection.ReadSealedAsync(ct);
            if (kind != 1) throw new ShareException("Copie interrompue par l'appareil");
            received += payload.Length;
            if (received > size) throw new ShareException("Fichier plus grand qu'annoncé");
            hash.AppendData(payload);
            await destination.WriteAsync(payload, ct);
        }
        var end = await connection.ReadSealedJsonAsync(ct);
        var expected = (string?)end["sha256"] ?? "";
        if (Type(end) != "end" || !string.Equals(expected, Convert.ToHexString(hash.GetHashAndReset()), StringComparison.OrdinalIgnoreCase))
            throw new ShareException("Fichier abîmé pendant la copie");
    }

    public static Task ByeAsync(DeviceConnection connection, CancellationToken ct) =>
        connection.SendSealedJsonAsync(new JsonObject { ["t"] = "bye" }, ct);
}

public sealed class UnknownPcException() : ShareException("Cet appareil ne connaît plus ce PC : jumelage à refaire");
