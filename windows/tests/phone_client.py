"""A protocol 2 phone using the client role for desktop transport tests."""
import base64
import hashlib
import hmac
import json
import secrets
import uuid

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from secure_session import PairingExchange, SecureDeckSession


class PhoneClient:
    def __init__(self, websocket, client_id=None):
        self.websocket = websocket
        self.client_id = client_id or str(uuid.uuid4())
        self.client_nonce = secrets.token_bytes(32)

    async def join(self, name="Android", rows=2, reuse_icons=False, reports_page=False, compare=False):
        extra = {}
        if compare:
            self.exchange = PairingExchange()
            extra["supportsSharedDock"] = True
            extra["pairingCommitment"] = base64.b64encode(hashlib.sha256(self.exchange.public).digest()).decode()
        await self.websocket.send(json.dumps({
            "command": "HELLO", "protocolVersion": 2, "clientID": self.client_id,
            "deviceName": name, "gridRows": rows,
            **({"supportsIconReuse": True} if reuse_icons else {}),
            **({"reportsPage": True} if reports_page else {}),
            **extra, "nonce": base64.b64encode(self.client_nonce).decode(),
        }))
        assert json.loads(await self.websocket.recv())["type"] == "pairingPending"

    async def compare(self):
        challenge = json.loads(await self.websocket.recv())
        host = base64.b64decode(challenge["comparisonKey"])
        nonce = base64.b64decode(challenge["nonce"])
        shared = self.exchange.key.exchange(ec.ECDH(), serialization.load_der_public_key(host))
        data = b"MacDeck/2/compare" + self.client_nonce + nonce + self.exchange.public + host
        material = hmac.digest(shared, data, "sha256")
        self.session = SecureDeckSession(material[:16], self.client_nonce, nonce)
        self.session.incoming, self.session.outgoing = self.session.outgoing, self.session.incoming
        await self.websocket.send(self.exchange.public)
        return f"{int.from_bytes(material[-4:], 'big') % 1000000:06d}"

    async def confirm(self):
        await self.websocket.send(self.session.seal(b"pair"))

    async def authenticate(self, code):
        challenge = json.loads(await self.websocket.recv())
        assert challenge["type"] == "secureChallenge"
        self.session = SecureDeckSession(bytes.fromhex(code), self.client_nonce, base64.b64decode(challenge["nonce"]))
        self.session.incoming, self.session.outgoing = self.session.outgoing, self.session.incoming
        await self.websocket.send(self.session.seal(b"pair"))

    async def recv(self):
        return json.loads(self.session.open(await self.websocket.recv()))

    async def send(self, **command):
        await self.websocket.send(self.session.seal(json.dumps(command).encode()))
