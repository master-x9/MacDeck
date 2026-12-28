"""The connection is host-wide. Keys contain only an entity and a fixed service."""
from http.client import HTTPConnection, HTTPSConnection
from ipaddress import ip_address, ip_network
from urllib.parse import urlsplit
import json
import re
import sys
from deck_tools import ActionError


def valid(entity, service):
    return (len(entity) <= 255 and bool(re.fullmatch(r"(light|fan|switch|input_boolean|scene)\.[a-z0-9_]+", entity))
            and (service == "turn_on" or (not entity.startswith("scene.") and service in ("toggle", "turn_off"))))


def local(host):
    if host == "localhost" or host.endswith(".local"):
        return True
    try:
        ip = ip_address(host)
        return ip.is_loopback or any(ip in ip_network(cidr) for cidr in ("192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12"))
    except ValueError:
        return False


class HomeServer:
    credential_name = "WinDeck/HomeAssistant"

    def __init__(self, address, token):
        if not isinstance(address, str) or not isinstance(token, str):
            raise ValueError("Expected URL and token.")
        parsed = urlsplit(address)
        if (not parsed.hostname or parsed.port == 0 or parsed.path not in ("", "/")
                or parsed.username is not None or parsed.password is not None or parsed.query or parsed.fragment
                or not (parsed.scheme == "https" or parsed.scheme == "http" and local(parsed.hostname))
                or not re.fullmatch("[!-~]{1,8192}", token)):
            raise ValueError("Invalid server address or token.")
        self.address = address
        self.token = token

    def call(self, path, entity=None):
        parsed = urlsplit(self.address)
        connection = (HTTPSConnection if parsed.scheme == "https" else HTTPConnection)(parsed.hostname, parsed.port, timeout=4)
        try:
            headers = {"Authorization": "Bearer " + self.token, "Content-Type": "application/json"}
            body = None if entity is None else json.dumps({"entity_id": entity})
            connection.request("POST" if entity else "GET", "/api/" + path, body=body, headers=headers)
            response = connection.getresponse()
            if response.status != 200:
                raise ActionError("Home Assistant rejected the request. Check server, token and entity ID.")
            payload = response.read(2_000_001)
            if len(payload) > 2_000_000:
                raise ActionError("Unexpected response from Home Assistant.")
            return json.loads(payload)
        finally:
            connection.close()

    def verify(self):
        if self.call("").get("message") != "API running.":
            raise ActionError("Check the Home Assistant server URL.")

    def state(self, entity):
        if not valid(entity, "turn_on"):
            raise ActionError("Invalid entity.")
        state = self.call("states/" + entity)["state"]
        return {"detail": "Activate" if entity.startswith("scene.") else state.title()[:24], "isActive": state == "on"}

    def perform(self, action):
        entity, service = action["target"], action["option"]
        if not valid(entity, service):
            raise ActionError("Check the entity and service.")
        self.call(f"services/{entity.split('.')[0]}/{service}", entity)

    def save(self):
        import win32cred
        self.verify()
        secret = json.dumps(dict(address=self.address, token=self.token)).encode("utf-16-le")
        win32cred.CredWrite({"Type": win32cred.CRED_TYPE_GENERIC, "TargetName": self.credential_name,
                             "CredentialBlob": secret, "Persist": win32cred.CRED_PERSIST_LOCAL_MACHINE}, 0)

    @classmethod
    def load(cls):
        if sys.platform != "win32":
            return None
        import win32cred
        import pywintypes
        try:
            data = win32cred.CredRead(cls.credential_name, win32cred.CRED_TYPE_GENERIC)
            return cls(**json.loads(data["CredentialBlob"].decode("utf-16-le")))
        except (pywintypes.error, KeyError, TypeError, ValueError):
            return None

    @classmethod
    def remove(cls):
        import win32cred
        win32cred.CredDelete(cls.credential_name, win32cred.CRED_TYPE_GENERIC, 0)
