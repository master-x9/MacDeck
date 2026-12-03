"""MacDeck protocol 2 session framing, shared with the Apple and Android apps."""
import hmac
import struct

from cryptography.hazmat.primitives.ciphers.aead import AESGCM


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
