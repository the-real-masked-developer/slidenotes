using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;

namespace Sidenotes.Core;

/// <summary>
/// Calculs du partage (docs/design/PARTAGE_PC.md), identiques à ShareCrypto.swift :
/// vérifiés avec les mêmes vecteurs (tests/vectors/share-v1.json).
/// </summary>
public static class ShareCrypto
{
    public const byte FromPc = 1;
    public const byte FromDevice = 2;
    public const int MaxFrame = 8 * 1024 * 1024;

    static byte[] Label(string text) => Encoding.UTF8.GetBytes(text);

    public static byte[] Concat(params byte[][] parts)
    {
        var result = new byte[parts.Sum(p => p.Length)];
        var offset = 0;
        foreach (var part in parts) { part.CopyTo(result, offset); offset += part.Length; }
        return result;
    }

    public static byte[] Sha256(params byte[][] parts) => SHA256.HashData(Concat(parts));

    public static byte[] Hmac(byte[] key, params byte[][] parts) => HMACSHA256.HashData(key, Concat(parts));

    public static byte[] Random32() => RandomNumberGenerator.GetBytes(32);

    public static byte[] Commitment(byte[] devicePublic, byte[] pcPublic, byte[] deviceNonce) =>
        Sha256(Label("SNv1-commit"), devicePublic, pcPublic, deviceNonce);

    /// <summary>Code à comparer sur les deux écrans (0…999 999).</summary>
    public static int Code(byte[] pcPublic, byte[] devicePublic, byte[] pcNonce, byte[] deviceNonce)
    {
        var digest = Sha256(Label("SNv1-sas"), pcPublic, devicePublic, pcNonce, deviceNonce);
        return (int)(BinaryPrimitives.ReadUInt32BigEndian(digest) % 1_000_000);
    }

    /// <summary>« 707 019 »</summary>
    public static string CodeText(int code) => $"{code / 1000:000} {code % 1000:000}";

    public static ECDiffieHellman NewKey() => ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);

    /// <summary>Clé privée P-256 brute (32 octets) : seulement pour les vecteurs de test.</summary>
    public static ECDiffieHellman ImportPrivate(byte[] d, byte[] publicX963)
    {
        var (x, y) = SplitPublic(publicX963);
        return ECDiffieHellman.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, D = d, Q = new ECPoint { X = x, Y = y } });
    }

    /// <summary>Format X9.63 non compressé : 04 ‖ X ‖ Y (65 octets), comme CryptoKit.</summary>
    public static byte[] PublicX963(ECDiffieHellman key)
    {
        var q = key.ExportParameters(false).Q;
        return Concat(new byte[] { 4 }, q.X!, q.Y!);
    }

    static (byte[] X, byte[] Y) SplitPublic(byte[] x963)
    {
        if (x963.Length != 65 || x963[0] != 4) throw new CryptographicException("Clé publique invalide");
        return (x963[1..33], x963[33..65]);
    }

    /// <summary>K = SHA256("SNv1-key" ‖ Z ‖ nonce du PC ‖ nonce de l'appareil).</summary>
    public static byte[] PairingKey(ECDiffieHellman mine, byte[] peerPublicX963, byte[] pcNonce, byte[] deviceNonce)
    {
        var (x, y) = SplitPublic(peerPublicX963);
        using var peer = ECDiffieHellman.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = x, Y = y } });
        return mine.DeriveKeyFromHash(peer.PublicKey, HashAlgorithmName.SHA256, Label("SNv1-key"), Concat(pcNonce, deviceNonce));
    }

    public static byte[] DeviceProof(byte[] key) => Hmac(key, Label("SNv1-device-ok"));
    public static byte[] PcProof(byte[] key) => Hmac(key, Label("SNv1-pc-ok"));
    public static bool Same(byte[] a, byte[] b) => CryptographicOperations.FixedTimeEquals(a, b);

    public static byte[] SessionKey(byte[] pairingKey, byte[] pcNonce, byte[] deviceNonce) =>
        Hmac(pairingKey, Label("SNv1-session"), pcNonce, deviceNonce);

    public static byte[] Nonce(byte direction, ulong counter)
    {
        var nonce = new byte[12];
        nonce[0] = direction;
        BinaryPrimitives.WriteUInt64BigEndian(nonce.AsSpan(4), counter);
        return nonce;
    }

    /// <summary>nonce ‖ chiffré ‖ étiquette.</summary>
    public static byte[] Seal(byte[] plain, byte[] key, byte direction, ulong counter)
    {
        var nonce = Nonce(direction, counter);
        var frame = new byte[12 + plain.Length + 16];
        nonce.CopyTo(frame, 0);
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, plain, frame.AsSpan(12, plain.Length), frame.AsSpan(12 + plain.Length, 16));
        return frame;
    }

    /// <summary>Refuse une trame au mauvais nonce (rejeu, désordre) ou qui ne se déchiffre pas.</summary>
    public static byte[] Open(byte[] frame, byte[] key, byte direction, ulong counter)
    {
        if (frame.Length < 28 || !frame.AsSpan(0, 12).SequenceEqual(Nonce(direction, counter)))
            throw new CryptographicException("Trame inattendue");
        var plain = new byte[frame.Length - 28];
        using var aes = new AesGcm(key, 16);
        aes.Decrypt(frame.AsSpan(0, 12), frame.AsSpan(12, plain.Length), frame.AsSpan(frame.Length - 16), plain);
        return plain;
    }
}
