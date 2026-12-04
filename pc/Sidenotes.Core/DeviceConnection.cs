using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Sidenotes.Core;

public class ShareException(string message) : Exception(message);

/// <summary>Connexion TCP vers un appareil : trames « longueur sur 4 octets + contenu », JSON en clair puis chiffré.</summary>
public sealed class DeviceConnection : IAsyncDisposable
{
    readonly TcpClient _client;
    readonly NetworkStream _stream;
    byte[]? _sessionKey;
    ulong _tx, _rx;

    DeviceConnection(TcpClient client)
    {
        _client = client;
        _stream = client.GetStream();
    }

    public static async Task<DeviceConnection> ConnectAsync(IPEndPoint endpoint, CancellationToken ct)
    {
        var client = new TcpClient(endpoint.AddressFamily) { NoDelay = true };
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(8));
        try { await client.ConnectAsync(endpoint, timeout.Token); }
        catch (Exception) { client.Dispose(); throw new ShareException("Appareil injoignable"); }
        return new DeviceConnection(client);
    }

    public void StartSession(byte[] sessionKey) { _sessionKey = sessionKey; _tx = 0; _rx = 0; }

    public async Task SendFrameAsync(byte[] body, CancellationToken ct)
    {
        var header = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(header, (uint)body.Length);
        await _stream.WriteAsync(header, ct);
        await _stream.WriteAsync(body, ct);
        await _stream.FlushAsync(ct);
    }

    public async Task<byte[]> ReadFrameAsync(CancellationToken ct, TimeSpan? wait = null)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(wait ?? TimeSpan.FromSeconds(60));
        try
        {
            var header = new byte[4];
            await _stream.ReadExactlyAsync(header, timeout.Token);
            var length = BinaryPrimitives.ReadUInt32BigEndian(header);
            if (length > ShareCrypto.MaxFrame) throw new ShareException("Réponse trop grande");
            var body = new byte[length];
            await _stream.ReadExactlyAsync(body, timeout.Token);
            return body;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new ShareException("L'appareil ne répond plus"); }
        catch (EndOfStreamException) { throw new ShareException("L'appareil a fermé la connexion"); }
        catch (IOException) { throw new ShareException("Connexion interrompue"); }
    }

    public Task SendJsonAsync(JsonObject message, CancellationToken ct) =>
        SendFrameAsync(JsonSerializer.SerializeToUtf8Bytes(message), ct);

    public async Task<JsonObject> ReadJsonAsync(CancellationToken ct, TimeSpan? wait = null) =>
        Parse(await ReadFrameAsync(ct, wait));

    static JsonObject Parse(ReadOnlySpan<byte> data)
    {
        try { return JsonNode.Parse(data) as JsonObject ?? throw new ShareException("Réponse illisible"); }
        catch (JsonException) { throw new ShareException("Réponse illisible"); }
    }

    public async Task SendSealedJsonAsync(JsonObject message, CancellationToken ct)
    {
        var key = _sessionKey ?? throw new InvalidOperationException("Pas de session");
        var plain = ShareCrypto.Concat(new byte[] { 0 }, JsonSerializer.SerializeToUtf8Bytes(message));
        await SendFrameAsync(ShareCrypto.Seal(plain, key, ShareCrypto.FromPc, _tx++), ct);
    }

    /// <summary>Type 0 = JSON, 1 = morceau de fichier.</summary>
    public async Task<(byte Kind, byte[] Payload)> ReadSealedAsync(CancellationToken ct)
    {
        var key = _sessionKey ?? throw new InvalidOperationException("Pas de session");
        var frame = await ReadFrameAsync(ct);
        byte[] plain;
        try { plain = ShareCrypto.Open(frame, key, ShareCrypto.FromDevice, _rx++); }
        catch (System.Security.Cryptography.CryptographicException) { throw new ShareException("Réponse non authentique : jumelage à refaire"); }
        if (plain.Length == 0) throw new ShareException("Réponse vide");
        return (plain[0], plain[1..]);
    }

    public async Task<JsonObject> ReadSealedJsonAsync(CancellationToken ct)
    {
        var (kind, payload) = await ReadSealedAsync(ct);
        if (kind != 0) throw new ShareException("Réponse inattendue");
        return Parse(payload);
    }

    public ValueTask DisposeAsync()
    {
        _client.Dispose();
        return ValueTask.CompletedTask;
    }
}
