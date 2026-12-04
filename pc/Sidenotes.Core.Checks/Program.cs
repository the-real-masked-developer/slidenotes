using System.Net;
using System.Text.Json.Nodes;
using Sidenotes.Core;
using Sidenotes.Core.Checks;

// Vérifications de Sidenotes pour PC : vecteurs communs avec Swift, mDNS, jumelage et copie de bout en bout.
// « --live <fichier> » : test contre la vraie app Mac (CI macOS), voir LiveCheck.
// « --browse » : recherche réelle sur le réseau, avec le diagnostic (dépannage).
if (args.Length >= 1 && args[0] == "--browse")
{
    var devices = await MdnsBrowser.BrowseAsync(TimeSpan.FromSeconds(3), CancellationToken.None, log: m => Console.WriteLine("MDNS · " + m));
    foreach (var d in devices) Console.WriteLine($"Trouvé : « {d.Name} » ({d.Kind}) {d.Endpoint} id={d.Id}");
    // « --browse <nom> » : échec si cet appareil n'est pas trouvé (CI : annonce Avahi).
    if (args.Length >= 2 && !devices.Any(d => d.Name == args[1])) { Console.Error.WriteLine($"FAIL: « {args[1]} » non trouvé"); Environment.Exit(1); }
    if (args.Length >= 2) Console.WriteLine($"PASS: découverte réelle de « {args[1]} » (Bonjour)");
    return;
}
if (args.Length >= 2 && args[0] == "--live")
{
    await LiveCheck.RunAsync(args[1]);
    return;
}

static void Require(bool condition, string message)
{
    if (condition) return;
    Console.Error.WriteLine("FAIL: " + message);
    Environment.Exit(1);
}

var root = AppContext.BaseDirectory;
while (!File.Exists(Path.Combine(root, "tests", "vectors", "share-v1.json"))) root = Path.GetDirectoryName(root) ?? throw new Exception("vecteurs introuvables");
var v = (JsonObject)JsonNode.Parse(File.ReadAllText(Path.Combine(root, "tests", "vectors", "share-v1.json")))!;
byte[] B(string k) => Convert.FromBase64String((string)v[k]!);

// 1. Vecteurs : mêmes valeurs que CryptoKit (tests/ShareChecks).
using var pcKey = ShareCrypto.ImportPrivate(B("pcPrivate"), B("pcPublic"));
using var devKey = ShareCrypto.ImportPrivate(B("devicePrivate"), B("devicePublic"));
Require(ShareCrypto.PublicX963(pcKey).SequenceEqual(B("pcPublic")), "clé publique du PC");
Require(ShareCrypto.Commitment(B("devicePublic"), B("pcPublic"), B("deviceNonce")).SequenceEqual(B("commitment")), "engagement");
var code = ShareCrypto.Code(B("pcPublic"), B("devicePublic"), B("pcNonce"), B("deviceNonce"));
Require(code == (int)v["code"]!, "code à comparer");
Require(ShareCrypto.CodeText(code) == (string)v["codeText"]!, "code affiché");
Require(ShareCrypto.CodeText(42) == "000 042", "code avec zéros");
var kPc = ShareCrypto.PairingKey(pcKey, B("devicePublic"), B("pcNonce"), B("deviceNonce"));
var kDev = ShareCrypto.PairingKey(devKey, B("pcPublic"), B("pcNonce"), B("deviceNonce"));
Require(kPc.SequenceEqual(B("pairingKey")) && kDev.SequenceEqual(kPc), "clé de jumelage");
Require(ShareCrypto.DeviceProof(kPc).SequenceEqual(B("deviceProof")) && ShareCrypto.PcProof(kPc).SequenceEqual(B("pcProof")), "preuves");
var sk = ShareCrypto.SessionKey(kPc, B("sessionPcNonce"), B("sessionDeviceNonce"));
Require(sk.SequenceEqual(B("sessionKey")), "clé de session");
Require(ShareCrypto.Seal(B("requestPlain"), sk, ShareCrypto.FromPc, 0).SequenceEqual(B("requestFrame")), "trame du PC");
Require(ShareCrypto.Open(B("responseFrame"), sk, ShareCrypto.FromDevice, 5).SequenceEqual(B("responsePlain")), "trame de l'appareil");
bool Fails(Action a) { try { a(); return false; } catch (System.Security.Cryptography.CryptographicException) { return true; } }
Require(Fails(() => ShareCrypto.Open(B("requestFrame"), sk, ShareCrypto.FromPc, 1)), "rejeu refusé");
var tampered = B("requestFrame"); tampered[20] ^= 1;
Require(Fails(() => ShareCrypto.Open(tampered, sk, ShareCrypto.FromPc, 0)), "trame modifiée refusée");
Require(Fails(() => ShareCrypto.PairingKey(pcKey, new byte[] { 4, 1, 2 }, B("pcNonce"), B("deviceNonce"))), "clé publique invalide refusée");
Console.WriteLine("PASS: vecteurs communs Swift/C#");

// 2. Messages DNS.
var q = DnsMessage.Query(7, (MdnsBrowser.Service, DnsMessage.Ptr));
Require(q.Length == 12 + 1 + 10 + 1 + 4 + 1 + 5 + 1 + 4 && q[5] == 1, "requête PTR");
var answer = DnsMessage.Response(7, new[]
{
    (MdnsBrowser.Service, DnsMessage.Ptr, DnsMessage.NameData("iPad de Léa\\. 2." + MdnsBrowser.Service)),
    ("iPad de Léa\\. 2." + MdnsBrowser.Service, DnsMessage.Srv, DnsMessage.SrvData(51234, "Lea-iPad.local")),
    ("Lea-iPad.local", DnsMessage.A, new byte[] { 192, 168, 1, 20 }),
});
var records = DnsMessage.Parse(answer);
Require(records.Count == 3, "réponse lue");
Require(DnsMessage.FirstLabel(records[0].Target!) == "iPad de Léa. 2", "nom avec accents et point");
Require(records[1].Port == 51234 && records[1].Target == "Lea-iPad.local", "SRV");
Require(records[2].Address!.ToString() == "192.168.1.20", "adresse A");
Require(DnsMessage.Parse(new byte[] { 0, 1, 2 }).Count == 0 && DnsMessage.Parse(answer[..40]).Count <= 3, "message tronqué sans plantage");
var loop = new byte[] { 0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 1, 0, 2, 0xC0, 12 };
Require(DnsMessage.Parse(loop).Count <= 1, "pointeur en boucle sans plantage");
Console.WriteLine("PASS: messages mDNS");

// 3. Noms de fichiers et versions.
Require(FileNames.Safe("Bio: cellule/ADN?") == "Bio- cellule-ADN-", "caractères interdits");
Require(FileNames.Safe("CON") == "CON_" && FileNames.Safe("  ") == "Sans titre" && FileNames.Safe("Cours.") == "Cours", "noms réservés");
Require(FileNames.Unique("A", n => n is "A" or "A (2)") == "A (3)", "nom libre");
var temp = Path.Combine(Path.GetTempPath(), "sidenotes-checks-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(temp);
var file = Path.Combine(temp, "Cours.pdf");
for (var i = 0; i < 8; i++)
{
    File.WriteAllText(file, "v" + i);
    FileNames.KeepPrevious(file, new DateTime(2026, 12, 4, 10, i, 0));
}
var kept = Directory.GetFiles(Path.Combine(temp, ".versions")).Select(Path.GetFileName).OrderBy(n => n).ToList();
Require(kept.Count == FileNames.KeptVersions && kept[0] == "Cours (2026-12-04 10-03-00).pdf", "5 dernières versions gardées");
Console.WriteLine("PASS: noms de fichiers et versions");

// 4. De bout en bout avec un faux iPad.
using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(60));
var ct = cts.Token;
await using var device = new FakeDevice();
var found = await MdnsBrowser.BrowseAsync(TimeSpan.FromMilliseconds(600), ct, device.MdnsEndpoint);
Require(found.Count == 1 && found[0].Id == device.Id && found[0].Name == "iPad de test" && found[0].Endpoint.Port == device.Port && found[0].Kind == "iPad", "appareil découvert");
device.IncludeAddress = false;
found = await MdnsBrowser.BrowseAsync(TimeSpan.FromMilliseconds(600), ct, device.MdnsEndpoint);
Require(found.Count == 1 && found[0].Endpoint.Address.Equals(IPAddress.Loopback), "adresse déduite de la réponse");

var bigPdf = new byte[1_300_000]; Random.Shared.NextBytes(bigPdf);
device.Notebooks.Add(new("nb-1", "Biologie: cellule", 1000, bigPdf, "archive-1"u8.ToArray()));
device.Notebooks.Add(new("nb-2", "Chimie", 1000, "pdf-2"u8.ToArray(), "archive-2"u8.ToArray()));
device.Notebooks.Add(new("nb-3", "Chimie", 1000, "pdf-3"u8.ToArray(), "archive-3"u8.ToArray()));

var data = Path.Combine(temp, "data");
var store = new ShareStore(data, new PlainProtector());
store.Destination = Path.Combine(temp, "Documents", "Sidenotes");
var now = new DateTime(2026, 12, 4, 12, 0, 0);
var service = new SyncService(store, c => MdnsBrowser.BrowseAsync(TimeSpan.FromMilliseconds(400), c, device.MdnsEndpoint), () => now);
await service.BrowseOnceAsync(ct);
var state = service.Devices().Single();
Require(state.Online && !state.Paired, "appareil en ligne, pas encore jumelé");
Require(await service.CopyAsync(device.Id, ct) == 0, "rien n'est copié sans jumelage");

device.AcceptPairing = false;
var refused = false;
try { await service.PairAsync(device.Id, _ => { }, ct); } catch (ShareException) { refused = true; }
Require(refused && !service.Devices().Single().Paired, "jumelage refusé sur l'appareil");

device.AcceptPairing = true;
string? shown = null;
await service.PairAsync(device.Id, c => shown = c, ct);
Require(shown != null && shown == device.LastCode, "même code sur le PC et l'appareil");
Require(service.Devices().Single().Paired && store.KeyFor(device.Id) != null, "appareil jumelé, clé gardée");
Require(new ShareStore(data, new PlainProtector()).KeyFor(device.Id)!.Length == 32, "jumelage retrouvé au redémarrage du PC");

Require(await service.CopyAsync(device.Id, ct) == 3, "3 carnets copiés");
var folder = Path.Combine(store.Destination, "iPad de test");
Require(File.ReadAllBytes(Path.Combine(folder, "Biologie- cellule.pdf")).SequenceEqual(bigPdf), "PDF de plusieurs morceaux identique");
Require(File.ReadAllText(Path.Combine(folder, "Biologie- cellule.sidenotes")) == "archive-1", "sauvegarde .sidenotes");
Require(File.Exists(Path.Combine(folder, "Chimie.pdf")) && File.Exists(Path.Combine(folder, "Chimie (2).pdf")), "deux carnets de même titre gardés");
Require(Directory.GetFiles(folder, "*.part").Length == 0, "pas de fichier temporaire");
Require(await service.CopyAsync(device.Id, ct) == 0, "carnets inchangés : rien recopié");

device.Notebooks[1] = device.Notebooks[1] with { Updated = 2000, Pdf = "pdf-2b"u8.ToArray() };
device.Notebooks[2] = device.Notebooks[2] with { Title = "Chimie organique", Updated = 2000 };
device.Notebooks.RemoveAt(0);
now = now.AddMinutes(5);
Require(await service.CopyAsync(device.Id, ct) == 0, "appareil non revu depuis 5 min : hors ligne, rien n'est tenté");
await service.BrowseOnceAsync(ct);
var recopied = await service.CopyAsync(device.Id, ct);
Require(recopied == 2, $"carnets modifiés recopiés ({recopied} : {service.Devices().Single().Message})");
Require(File.ReadAllText(Path.Combine(folder, "Chimie.pdf")) == "pdf-2b", "nouvelle version");
Require(Directory.GetFiles(Path.Combine(folder, ".versions"), "Chimie (2026-12-04 12-05-00).pdf").Length == 1, "ancienne version gardée");
Require(File.Exists(Path.Combine(folder, "Chimie organique.pdf")) && !File.Exists(Path.Combine(folder, "Chimie (2).pdf")), "titre changé : fichier renommé");
Require(File.Exists(Path.Combine(folder, "Biologie- cellule.pdf")), "carnet supprimé sur l'iPad : gardé sur le PC");

device.ForgetAllPcs();
await service.CopyAsync(device.Id, ct);
var after = service.Devices().Single();
Require(after.NeedsPairing && after.Message.Contains("jumelage à refaire"), "iPad qui a oublié le PC : jumelage à refaire");
service.Forget(device.Id);
Require(!service.Devices().Single().Paired && File.Exists(Path.Combine(folder, "Chimie.pdf")), "oublier l'appareil garde les carnets copiés");

Directory.Delete(temp, true);
Console.WriteLine("PASS: découverte, jumelage, copie automatique, versions (faux iPad)");
