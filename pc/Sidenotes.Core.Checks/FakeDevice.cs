using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Sidenotes.Core;

namespace Sidenotes.Core.Checks;

/// <summary>Faux iPad pour les tests : même protocole que LocalShareServer.swift, sur 127.0.0.1.</summary>
sealed class FakeDevice : IAsyncDisposable
{
    public sealed record Notebook(string Id, string Title, double Updated, byte[] Pdf, byte[] Archive);

    readonly TcpListener _tcp = new(IPAddress.Loopback, 0);
    readonly UdpClient _mdns = new(new IPEndPoint(IPAddress.Loopback, 0));
    readonly CancellationTokenSource _stop = new();
    readonly Dictionary<string, byte[]> _keys = new();
    public readonly List<Notebook> Notebooks = new();
    public string Id { get; } = "device-" + Guid.NewGuid().ToString("N")[..8];
    public string Name { get; set; } = "iPad de test";
    public bool AcceptPairing { get; set; } = true;
    public string? LastCode { get; private set; }
    public bool IncludeAddress { get; set; } = true;
    public int Port => ((IPEndPoint)_tcp.LocalEndpoint).Port;
    public IPEndPoint MdnsEndpoint => (IPEndPoint)_mdns.Client.LocalEndPoint!;

    public FakeDevice()
    {
        _tcp.Start();
        _ = AcceptLoop();
        _ = MdnsLoop();
    }

    public void ForgetAllPcs() { lock (_keys) _keys.Clear(); }

    async Task MdnsLoop()
    {
        while (!_stop.IsCancellationRequested)
        {
            UdpReceiveResult query;
            try { query = await _mdns.ReceiveAsync(_stop.Token); } catch { return; }
            var id = (ushort)((query.Buffer[0] << 8) | query.Buffer[1]);
            var instance = $"{Name.Replace(".", "\\.")}.{MdnsBrowser.Service}";
            var answers = new List<(string, ushort, byte[])>
            {
                (MdnsBrowser.Service, DnsMessage.Ptr, DnsMessage.NameData(instance)),
                (instance, DnsMessage.Srv, DnsMessage.SrvData((ushort)Port, "ipad-test.local")),
                (instance, DnsMessage.Txt, DnsMessage.TxtData(new[] { ("id", Id), ("v", "1"), ("kind", "iPad") })),
            };
            if (IncludeAddress) answers.Add(("ipad-test.local", DnsMessage.A, IPAddress.Loopback.GetAddressBytes()));
            await _mdns.SendAsync(DnsMessage.Response(id, answers), query.RemoteEndPoint);
        }
    }

    async Task AcceptLoop()
    {
        while (!_stop.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _tcp.AcceptTcpClientAsync(_stop.Token); } catch { return; }
            _ = Task.Run(async () => { try { await Serve(client); } catch { } finally { client.Dispose(); } });
        }
    }

    static async Task Send(Stream s, byte[] body)
    {
        var header = new byte[4];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(header, (uint)body.Length);
        await s.WriteAsync(header);
        await s.WriteAsync(body);
    }

    static async Task<byte[]> Read(Stream s)
    {
        var header = new byte[4];
        await s.ReadExactlyAsync(header);
        var body = new byte[System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(header)];
        await s.ReadExactlyAsync(body);
        return body;
    }

    static Task SendJson(Stream s, JsonObject o) => Send(s, JsonSerializer.SerializeToUtf8Bytes(o));
    static async Task<JsonObject> ReadJson(Stream s) => (JsonObject)JsonNode.Parse(await Read(s))!;
    static string B64(byte[] b) => Convert.ToBase64String(b);
    static byte[] Bytes(JsonObject o, string k) => Convert.FromBase64String((string)o[k]!);

    async Task Serve(TcpClient client)
    {
        var s = client.GetStream();
        var hello = await ReadJson(s);
        var pc = (string)hello["pc"]!;
        if ((string?)hello["mode"] == "pair")
        {
            var pcPublic = Bytes(hello, "pub");
            using var key = ShareCrypto.NewKey();
            var devicePublic = ShareCrypto.PublicX963(key);
            var deviceNonce = ShareCrypto.Random32();
            await SendJson(s, new JsonObject { ["t"] = "commit", ["dev"] = Id, ["name"] = Name, ["pub"] = B64(devicePublic),
                                               ["c"] = B64(ShareCrypto.Commitment(devicePublic, pcPublic, deviceNonce)) });
            var nonce = await ReadJson(s);
            var pcNonce = Bytes(nonce, "n");
            await SendJson(s, new JsonObject { ["t"] = "reveal", ["n"] = B64(deviceNonce) });
            LastCode = ShareCrypto.CodeText(ShareCrypto.Code(pcPublic, devicePublic, pcNonce, deviceNonce));
            if (!AcceptPairing) { await SendJson(s, new JsonObject { ["t"] = "refused" }); return; }
            var k = ShareCrypto.PairingKey(key, pcPublic, pcNonce, deviceNonce);
            await SendJson(s, new JsonObject { ["t"] = "paired", ["proof"] = B64(ShareCrypto.DeviceProof(k)) });
            var ack = await ReadJson(s);
            if (ShareCrypto.Same(Bytes(ack, "proof"), ShareCrypto.PcProof(k))) lock (_keys) _keys[pc] = k;
            return;
        }

        byte[]? pairing;
        lock (_keys) pairing = _keys.GetValueOrDefault(pc);
        if (pairing == null) { await SendJson(s, new JsonObject { ["t"] = "unknown" }); return; }
        var nDev = ShareCrypto.Random32();
        await SendJson(s, new JsonObject { ["t"] = "welcome", ["dev"] = Id, ["n"] = B64(nDev) });
        var sk = ShareCrypto.SessionKey(pairing, Bytes(hello, "n"), nDev);
        ulong rx = 0, tx = 0;
        async Task Reply(byte kind, byte[] payload) => await Send(s, ShareCrypto.Seal(ShareCrypto.Concat(new[] { kind }, payload), sk, ShareCrypto.FromDevice, tx++));
        Task ReplyJson(JsonObject o) => Reply(0, JsonSerializer.SerializeToUtf8Bytes(o));
        while (true)
        {
            byte[] plain;
            try { plain = ShareCrypto.Open(await Read(s), sk, ShareCrypto.FromPc, rx++); } catch { return; }
            var request = (JsonObject)JsonNode.Parse(plain.AsSpan(1))!;
            switch ((string?)request["t"])
            {
                case "list":
                    var items = new JsonArray();
                    foreach (var n in Notebooks) items.Add(new JsonObject { ["id"] = n.Id, ["title"] = n.Title, ["updated"] = n.Updated, ["pages"] = 3 });
                    await ReplyJson(new JsonObject { ["t"] = "list", ["notebooks"] = items });
                    break;
                case "get":
                    var nb = Notebooks.FirstOrDefault(n => n.Id == (string?)request["id"]);
                    if (nb == null) { await ReplyJson(new JsonObject { ["t"] = "error", ["message"] = "Carnet inconnu" }); break; }
                    var data = (string?)request["format"] == "sidenotes" ? nb.Archive : nb.Pdf;
                    await ReplyJson(new JsonObject { ["t"] = "file", ["name"] = nb.Title + ".pdf", ["size"] = data.Length });
                    for (var i = 0; i < data.Length; i += 512 * 1024) await Reply(1, data[i..Math.Min(data.Length, i + 512 * 1024)]);
                    await ReplyJson(new JsonObject { ["t"] = "end", ["sha256"] = Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant() });
                    break;
                default:
                    return;
            }
        }
    }

    public ValueTask DisposeAsync()
    {
        _stop.Cancel();
        _tcp.Stop();
        _mdns.Dispose();
        return ValueTask.CompletedTask;
    }
}

/// <summary>Protection « sans effet » pour les tests (Windows : DPAPI).</summary>
sealed class PlainProtector : IKeyProtector
{
    public byte[] Protect(byte[] data) => data.Reverse().ToArray();
    public byte[] Unprotect(byte[] data) => data.Reverse().ToArray();
}
