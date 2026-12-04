using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace Sidenotes.Core;

/// <summary>Enregistrement DNS lu dans une réponse mDNS.</summary>
public sealed record DnsRecord(string Name, ushort Type, byte[] Data, string? Target = null, ushort Port = 0,
                               IPAddress? Address = null, IReadOnlyDictionary<string, string>? Txt = null);

/// <summary>Messages DNS (RFC 1035) tels qu'utilisés par mDNS (RFC 6762) : questions et réponses, noms compressés.</summary>
public static class DnsMessage
{
    public const ushort A = 1, Ptr = 12, Txt = 16, Aaaa = 28, Srv = 33;

    public static void WriteName(List<byte> output, string name)
    {
        foreach (var label in SplitLabels(name))
        {
            var bytes = Encoding.UTF8.GetBytes(label);
            if (bytes.Length is 0 or > 63) throw new ArgumentException("Nom DNS invalide", nameof(name));
            output.Add((byte)bytes.Length);
            output.AddRange(bytes);
        }
        output.Add(0);
    }

    /// <summary>Le premier libellé (nom de l'appareil) peut contenir des points : « \. ».</summary>
    public static List<string> SplitLabels(string name)
    {
        var labels = new List<string>();
        var current = new StringBuilder();
        for (var i = 0; i < name.Length; i++)
        {
            if (name[i] == '\\' && i + 1 < name.Length) { current.Append(name[++i]); continue; }
            if (name[i] == '.') { if (current.Length > 0) labels.Add(current.ToString()); current.Clear(); continue; }
            current.Append(name[i]);
        }
        if (current.Length > 0) labels.Add(current.ToString());
        return labels;
    }

    static string JoinLabels(IEnumerable<string> labels) =>
        string.Join(".", labels.Select(l => l.Replace("\\", "\\\\").Replace(".", "\\.")));

    public static byte[] Query(ushort id, params (string Name, ushort Type)[] questions)
    {
        var output = new List<byte>();
        void U16(ushort v) { output.Add((byte)(v >> 8)); output.Add((byte)v); }
        U16(id); U16(0); U16((ushort)questions.Length); U16(0); U16(0); U16(0);
        foreach (var (name, type) in questions) { WriteName(output, name); U16(type); U16(1); }
        return output.ToArray();
    }

    /// <summary>Réponse complète (utilisée par les tests pour imiter un iPad).</summary>
    public static byte[] Response(ushort id, IEnumerable<(string Name, ushort Type, byte[] Data)> answers)
    {
        var list = answers.ToList();
        var output = new List<byte>();
        void U16(ushort v) { output.Add((byte)(v >> 8)); output.Add((byte)v); }
        U16(id); U16(0x8400); U16(0); U16((ushort)list.Count); U16(0); U16(0);
        foreach (var (name, type, data) in list)
        {
            WriteName(output, name); U16(type); U16(1);
            output.AddRange(new byte[] { 0, 0, 0x11, 0x94 });   // TTL 4500 s
            U16((ushort)data.Length); output.AddRange(data);
        }
        return output.ToArray();
    }

    public static byte[] NameData(string name) { var o = new List<byte>(); WriteName(o, name); return o.ToArray(); }

    public static byte[] SrvData(ushort port, string target)
    {
        var o = new List<byte> { 0, 0, 0, 0, (byte)(port >> 8), (byte)port };
        WriteName(o, target);
        return o.ToArray();
    }

    public static byte[] TxtData(IEnumerable<(string Key, string Value)> pairs)
    {
        var o = new List<byte>();
        foreach (var (k, v) in pairs)
        {
            var bytes = Encoding.UTF8.GetBytes($"{k}={v}");
            o.Add((byte)Math.Min(bytes.Length, 255));
            o.AddRange(bytes.Take(255));
        }
        return o.ToArray();
    }

    /// <summary>Lit toutes les réponses (réponses, autorité, additionnelles). Message invalide : liste vide.</summary>
    public static List<DnsRecord> Parse(byte[] message)
    {
        var records = new List<DnsRecord>();
        try
        {
            if (message.Length < 12) return records;
            var qd = BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(4));
            var total = BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(6))
                      + BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(8))
                      + BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(10));
            var offset = 12;
            for (var i = 0; i < qd; i++) { ReadName(message, ref offset); offset += 4; }
            for (var i = 0; i < total; i++)
            {
                var name = ReadName(message, ref offset);
                if (offset + 10 > message.Length) break;
                var type = BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(offset));
                var length = BinaryPrimitives.ReadUInt16BigEndian(message.AsSpan(offset + 8));
                offset += 10;
                if (offset + length > message.Length) break;
                var data = message[offset..(offset + length)];
                var start = offset;
                offset += length;
                switch (type)
                {
                    case Ptr:
                        var p = start;
                        records.Add(new DnsRecord(name, type, data, Target: ReadName(message, ref p)));
                        break;
                    case Srv when length >= 7:
                        var s = start + 6;
                        records.Add(new DnsRecord(name, type, data, Target: ReadName(message, ref s),
                                                  Port: BinaryPrimitives.ReadUInt16BigEndian(data.AsSpan(4))));
                        break;
                    case A when length == 4:
                    case Aaaa when length == 16:
                        records.Add(new DnsRecord(name, type, data, Address: new IPAddress(data)));
                        break;
                    case Txt:
                        records.Add(new DnsRecord(name, type, data, Txt: ParseTxt(data)));
                        break;
                }
            }
        }
        catch (Exception e) when (e is IndexOutOfRangeException or ArgumentOutOfRangeException or ArgumentException) { }
        return records;
    }

    static Dictionary<string, string> ParseTxt(byte[] data)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var i = 0;
        while (i < data.Length)
        {
            int length = data[i++];
            if (i + length > data.Length) break;
            var entry = Encoding.UTF8.GetString(data, i, length);
            i += length;
            var eq = entry.IndexOf('=');
            if (eq > 0) result[entry[..eq]] = entry[(eq + 1)..];
            else if (entry.Length > 0) result[entry] = "";
        }
        return result;
    }

    public static string ReadName(byte[] message, ref int offset)
    {
        var labels = new List<string>();
        var position = offset;
        var jumped = false;
        for (var guard = 0; guard < 128; guard++)
        {
            int length = message[position];
            if (length == 0) { position++; break; }
            if ((length & 0xC0) == 0xC0)
            {
                var pointer = ((length & 0x3F) << 8) | message[position + 1];
                if (!jumped) offset = position + 2;
                jumped = true;
                position = pointer;
                continue;
            }
            labels.Add(Encoding.UTF8.GetString(message, position + 1, length));
            position += 1 + length;
        }
        if (!jumped) offset = position;
        return JoinLabels(labels);
    }

    /// <summary>Premier libellé d'un nom (le nom de l'appareil, sans les « \ »).</summary>
    public static string FirstLabel(string name) => SplitLabels(name).FirstOrDefault() ?? name;
}

/// <summary>
/// Recherche des appareils Sidenotes sur le Wi-Fi, de deux façons complémentaires :
/// 1. requête « ponctuelle » depuis un port quelconque sur chaque carte réseau : l'appareil répond directement
///    au PC (aucune règle de pare-feu entrante nécessaire) ;
/// 2. si le port Bonjour (5353) peut être partagé : requête et réponses multicast classiques.
/// </summary>
public static class MdnsBrowser
{
    public const string Service = "_sidenotes._tcp.local";
    static readonly IPAddress Group = IPAddress.Parse("224.0.0.251");
    static readonly IPEndPoint Multicast = new(Group, 5353);

    /// <param name="target">Tests : un faux appareil local au lieu du multicast.</param>
    /// <param name="log">Diagnostic (cartes réseau utilisées, erreurs d'envoi, paquets reçus).</param>
    public static async Task<List<DiscoveredDevice>> BrowseAsync(TimeSpan wait, CancellationToken ct, IPEndPoint? target = null,
                                                                 Action<string>? log = null)
    {
        var interfaces = target == null ? LocalAddresses() : [];
        var sockets = new List<(UdpClient Socket, IPAddress? Interface)>();
        if (target != null) sockets.Add((new UdpClient(new IPEndPoint(target.Address, 0)), null));
        foreach (var address in interfaces)
        {
            try
            {
                var udp = new UdpClient(new IPEndPoint(address, 0));
                udp.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                udp.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
                sockets.Add((udp, address));
            }
            catch (SocketException e) { log?.Invoke($"carte {address} : {e.SocketErrorCode}"); }
        }
        var shared = target == null ? OpenShared(interfaces, log) : null;
        if (shared != null) sockets.Add((shared, null));
        log?.Invoke($"cartes : {string.Join(", ", interfaces)} ; port 5353 partagé : {(shared != null ? "oui" : "non")}");
        try
        {
            var pool = new List<(DnsRecord Record, IPAddress From)>();
            var id = (ushort)Random.Shared.Next(1, 0xFFFF);
            await SendAsync(sockets, interfaces, DnsMessage.Query(id, (Service, DnsMessage.Ptr)), target, log, ct);
            var packets = await CollectAsync(sockets, pool, wait, ct);

            // Réponses incomplètes : on redemande l'adresse et le port de chaque appareil.
            var missing = Resolve(pool).Missing;
            if (missing.Count > 0)
            {
                await SendAsync(sockets, interfaces, DnsMessage.Query(id, missing.ToArray()), target, log, ct);
                packets += await CollectAsync(sockets, pool, wait / 2, ct);
            }
            var devices = Resolve(pool).Devices;
            log?.Invoke($"{packets} paquet(s) reçu(s), {pool.Count} enregistrement(s), {devices.Count} appareil(s)");
            return devices;
        }
        finally
        {
            foreach (var (s, _) in sockets) s.Dispose();
        }
    }

    static List<IPAddress> LocalAddresses()
    {
        var result = new List<IPAddress>();
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up || !nic.SupportsMulticast
                || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            foreach (var address in nic.GetIPProperties().UnicastAddresses)
                if (address.Address.AddressFamily == AddressFamily.InterNetwork) result.Add(address.Address);
        }
        return result;
    }

    /// <summary>Port 5353 partagé avec le service Bonjour du système (s'il le permet), abonné au groupe mDNS.</summary>
    static UdpClient? OpenShared(List<IPAddress> interfaces, Action<string>? log)
    {
        if (interfaces.Count == 0) return null;
        UdpClient? udp = null;
        try
        {
            udp = new UdpClient(AddressFamily.InterNetwork) { ExclusiveAddressUse = false };
            udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            udp.Client.Bind(new IPEndPoint(IPAddress.Any, 5353));
            udp.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
            foreach (var address in interfaces)
            {
                try { udp.JoinMulticastGroup(Group, address); }
                catch (SocketException e) { log?.Invoke($"groupe mDNS sur {address} : {e.SocketErrorCode}"); }
            }
            return udp;
        }
        catch (SocketException e)
        {
            log?.Invoke($"port 5353 : {e.SocketErrorCode}");
            udp?.Dispose();
            return null;
        }
    }

    static async Task SendAsync(List<(UdpClient Socket, IPAddress? Interface)> sockets, List<IPAddress> interfaces, byte[] query,
                                IPEndPoint? target, Action<string>? log, CancellationToken ct)
    {
        foreach (var (s, address) in sockets)
        {
            // Le port partagé envoie une fois par carte réseau ; les autres, une fois sur leur propre carte.
            var routes = address != null || target != null ? new List<IPAddress?> { address } : interfaces.Select(a => (IPAddress?)a).ToList();
            foreach (var route in routes)
            {
                try
                {
                    if (address == null && route != null)
                        s.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, route.GetAddressBytes());
                    await s.SendAsync(query, target ?? Multicast, ct);
                }
                catch (SocketException e) { log?.Invoke($"envoi via {route?.ToString() ?? "port partagé"} : {e.SocketErrorCode}"); }
            }
        }
    }

    static async Task<int> CollectAsync(List<(UdpClient Socket, IPAddress? Interface)> sockets, List<(DnsRecord, IPAddress)> pool,
                                        TimeSpan wait, CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(wait);
        var packets = 0;
        await Task.WhenAll(sockets.Select(async pair =>
        {
            while (!timeout.IsCancellationRequested)
            {
                try
                {
                    var result = await pair.Socket.ReceiveAsync(timeout.Token);
                    var records = DnsMessage.Parse(result.Buffer);
                    lock (pool)
                    {
                        packets++;
                        foreach (var r in records) pool.Add((r, result.RemoteEndPoint.Address));
                    }
                }
                catch (OperationCanceledException) { break; }
                catch (SocketException) { }
            }
        }));
        ct.ThrowIfCancellationRequested();
        return packets;
    }

    static (List<DiscoveredDevice> Devices, List<(string, ushort)> Missing) Resolve(List<(DnsRecord Record, IPAddress From)> pool)
    {
        var devices = new List<DiscoveredDevice>();
        var missing = new List<(string, ushort)>();
        static bool Same(string a, string b) => string.Equals(a.TrimEnd('.'), b.TrimEnd('.'), StringComparison.OrdinalIgnoreCase);
        var instances = pool.Where(p => p.Record.Type == DnsMessage.Ptr && Same(p.Record.Name, Service) && p.Record.Target != null)
                            .Select(p => p.Record.Target!).Distinct(StringComparer.OrdinalIgnoreCase);
        foreach (var instance in instances)
        {
            var srv = pool.FirstOrDefault(p => p.Record.Type == DnsMessage.Srv && Same(p.Record.Name, instance));
            if (srv.Record == null) { missing.Add((instance, DnsMessage.Srv)); missing.Add((instance, DnsMessage.Txt)); continue; }
            var txt = pool.FirstOrDefault(p => p.Record.Type == DnsMessage.Txt && Same(p.Record.Name, instance)).Record?.Txt;
            var address = pool.FirstOrDefault(p => p.Record.Type == DnsMessage.A && Same(p.Record.Name, srv.Record.Target!)).Record?.Address;
            if (address == null) missing.Add((srv.Record.Target!, DnsMessage.A));
            address ??= srv.From;                                       // l'appareil répond depuis sa propre adresse
            var name = DnsMessage.FirstLabel(instance);
            var id = txt != null && txt.TryGetValue("id", out var v) && v.Length > 0 ? v : name;
            var kind = txt != null && txt.TryGetValue("kind", out var k) ? k : "";
            if (devices.All(d => d.Id != id)) devices.Add(new DiscoveredDevice(id, name, kind, new IPEndPoint(address, srv.Record.Port)));
        }
        return (devices, missing);
    }
}
