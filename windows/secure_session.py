"""MacDeck protocol 2 session framing, shared with the Apple and Android apps."""
import hashlib
import hmac
import secrets
import struct

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


class PairingExchange:
    def __init__(self):
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.public = self.key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        self.nonce = secrets.token_bytes(32)

    def finish(self, remote, commitment, client_nonce):
        if len(remote) != 91 or hashlib.sha256(remote).digest() != commitment:
            raise ValueError("Invalid pairing key")
        phone = serialization.load_der_public_key(remote)
        if not isinstance(phone, ec.EllipticCurvePublicKey) or not isinstance(phone.curve, ec.SECP256R1):
            raise ValueError("Invalid phone key")
        shared = self.key.exchange(ec.ECDH(), phone)
        material = hmac.digest(shared, b"MacDeck/2/compare" + client_nonce + self.nonce + remote + self.public, "sha256")
        return material[:16], f"{int.from_bytes(material[-4:], 'big') % 1000000:06d}"


class SecureDeckSession:
    def __init__(self, secret: bytes, client_nonce: bytes, host_nonce: bytes):
        def derive(direction):
            return AESGCM(hmac.digest(
                secret, b"MacDeck/2/" + direction + client_nonce + host_nonce, "sha256"
            ))

        self.incoming = derive(b"phone")
        self.outgoing = derive(b"host")
        self.received = 0
        self.sent = 0

    def open(self, frame: bytes) -> bytes:
        plain = self.incoming.decrypt(struct.pack(">IQ", 0, self.received), frame, None)
        self.received += 1
        return plain

    def seal(self, plain: bytes) -> bytes:
        frame = self.outgoing.encrypt(struct.pack(">IQ", 0, self.sent), plain, None)
        self.sent += 1
        return frame
