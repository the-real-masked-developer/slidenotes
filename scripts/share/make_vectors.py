#!/usr/bin/env python3
"""Vecteurs de test du protocole de partage avec le PC (docs/design/PARTAGE_PC.md).

Usage : python3 scripts/share/make_vectors.py > tests/vectors/share-v1.json
Les mêmes valeurs sont vérifiées côté Swift (tests/ShareChecks) et C# (pc/Sidenotes.Core.Tests).
"""
import base64, hashlib, hmac, json
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551

def h(*parts: bytes) -> bytes:
    return hashlib.sha256(b"".join(parts)).digest()

def scalar(label: str) -> int:
    return int.from_bytes(h(label.encode()), "big") % (N - 1) + 1

def key(label: str):
    priv = ec.derive_private_key(scalar(label), ec.SECP256R1())
    pub = priv.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    return priv, pub

b64 = lambda b: base64.b64encode(b).decode()

pc_priv, pc_pub = key("sidenotes pc test key")
dev_priv, dev_pub = key("sidenotes device test key")
pc_nonce = h(b"pc nonce")
dev_nonce = h(b"device nonce")

commit = h(b"SNv1-commit", dev_pub, pc_pub, dev_nonce)
sas = int.from_bytes(h(b"SNv1-sas", pc_pub, dev_pub, pc_nonce, dev_nonce)[:4], "big") % 1_000_000
z = pc_priv.exchange(ec.ECDH(), dev_priv.public_key())
assert z == dev_priv.exchange(ec.ECDH(), pc_priv.public_key())
k = h(b"SNv1-key", z, pc_nonce, dev_nonce)
dev_proof = hmac.new(k, b"SNv1-device-ok", hashlib.sha256).digest()
pc_proof = hmac.new(k, b"SNv1-pc-ok", hashlib.sha256).digest()

n_pc = h(b"session pc nonce")
n_dev = h(b"session device nonce")
sk = hmac.new(k, b"SNv1-session" + n_pc + n_dev, hashlib.sha256).digest()

def nonce(direction: int, counter: int) -> bytes:
    return bytes([direction, 0, 0, 0]) + counter.to_bytes(8, "big")

def seal(plain: bytes, direction: int, counter: int) -> bytes:
    n = nonce(direction, counter)
    return n + AESGCM(sk).encrypt(n, plain, None)

req_plain = b"\x00" + b'{"t":"list"}'
resp_plain = b"\x01" + bytes(range(256)) * 3

print(json.dumps({
    "pcPrivate": b64(pc_priv.private_numbers().private_value.to_bytes(32, "big")),
    "devicePrivate": b64(dev_priv.private_numbers().private_value.to_bytes(32, "big")),
    "pcPublic": b64(pc_pub),
    "devicePublic": b64(dev_pub),
    "pcNonce": b64(pc_nonce),
    "deviceNonce": b64(dev_nonce),
    "commitment": b64(commit),
    "code": sas,
    "codeText": f"{sas // 1000:03d} {sas % 1000:03d}",
    "pairingKey": b64(k),
    "deviceProof": b64(dev_proof),
    "pcProof": b64(pc_proof),
    "sessionPcNonce": b64(n_pc),
    "sessionDeviceNonce": b64(n_dev),
    "sessionKey": b64(sk),
    "requestPlain": b64(req_plain),
    "requestFrame": b64(seal(req_plain, 1, 0)),
    "responsePlain": b64(resp_plain),
    "responseFrame": b64(seal(resp_plain, 2, 5)),
}, indent=2))
