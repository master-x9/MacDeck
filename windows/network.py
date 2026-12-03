"""
WinDeck Network Manager
Advertises WinDeck over mDNS / Bonjour as `_macdeck._tcp` on port 62233,
runs a WebSocket server via `websockets`, handles device pairing handshakes,
and routes mobile TRIGGER_SLOT commands to ActionEngine.
"""

import os
import sys
import uuid
import socket
import asyncio
import base64
import json
import secrets
from io import BytesIO
import qrcode
from qrcode.image.pil import PilImage
from dataclasses import dataclass
from cryptography.exceptions import InvalidTag
import logging
from typing import Optional, Callable
try:
    from .secure_session import SecureDeckSession
    from .models import (
        ServerMessage, ClientCommand, DeckPage, DeckTile
    )
    from .page_store import (
        PageStore, RUNNING_APPS_PAGE_ID
    )
    from .action_engine import ActionEngine
except ImportError:
    from secure_session import SecureDeckSession
    from models import (
        ServerMessage, ClientCommand, DeckPage, DeckTile
    )
    from page_store import (
        PageStore, RUNNING_APPS_PAGE_ID
    )
    from action_engine import ActionEngine

logger = logging.getLogger("WinDeck.Network")

SERVICE_TYPE = "_macdeck._tcp.local."
PORT = 62233
REQUIRED_PROTOCOL_VERSION = 2


def get_computer_name() -> str:
    """Returns a user-friendly computer name."""
    try:
        return socket.gethostname() or "WinDeck PC"
    except Exception:
        return "WinDeck PC"


def get_persistent_host_id(storage_dir: str) -> str:
    """Returns or generates a stable host UUID."""
    id_file = os.path.join(storage_dir, "host_id.txt")
    if os.path.exists(id_file):
        try:
            with open(id_file, "r") as f:
                saved = f.read().strip()
                if saved:
                    return saved
        except Exception:
            pass
    new_id = str(uuid.uuid4()).upper()
    try:
        with open(id_file, "w") as f:
            f.write(new_id)
    except Exception:
        pass
    return new_id


@dataclass
class NearbyPhone:
    socket: object
    id: str
    client_id: str
    name: str
    rows: int
    nonce: bytes
    secret: bytes | None = None
    session: SecureDeckSession | None = None


class NetworkManager:
    """Manages mDNS advertising and the mobile companion WebSocket connection."""

    def __init__(self, page_store: PageStore, action_engine: ActionEngine):
        self.page_store = page_store
        self.action_engine = action_engine
        self.host_id = get_persistent_host_id(page_store.storage_dir)
        self.computer_name = get_computer_name()

        # Connection status: "disconnected", "waiting", "connected"
        self.status: str = "disconnected"
        self.connected_device_name: Optional[str] = None
        self.connected_client_id: Optional[str] = None
        self.peers = {}
        self.available_phones = []
        self.pairing = None
        self.active_phone = None
        self.open_sockets = set()
        self.preferred_phone = page_store.trusted_devices.preferred

        self.loop = None
        self.sent_pages = {}
        self.active_ws = None
        self.server = None
        self.zeroconf = None
        self.service_info = None

        self.on_status_changed: Optional[Callable[[str, Optional[str]], None]] = None

        # Subscribe to page store changes to auto-broadcast updates
        self.page_store.subscribe(self.broadcast_page_update)

    def set_status(self, status: str, device_name: Optional[str] = None):
        self.status = status
        self.connected_device_name = device_name
        logger.info(f"Network Status: {status} ({device_name or 'No device'})")
        if self.on_status_changed:
            try:
                self.on_status_changed(status, device_name)
            except Exception as e:
                logger.error(f"Status callback error: {e}")

    # -------------------------------------------------------------------------
    # Bonjour / mDNS Advertising
    # -------------------------------------------------------------------------
    def start_mdns(self):
        """Starts mDNS zero-configuration service advertising."""
        try:
            from zeroconf import Zeroconf, ServiceInfo
        except ImportError:
            logger.warning("zeroconf package not installed. mDNS discovery disabled. Manual IP connection available.")
            return

        try:
            local_ip = self._get_local_ip()
            desc = {
                "name": self.computer_name,
                "hostId": self.host_id,
                "version": str(REQUIRED_PROTOCOL_VERSION),
                "model": "PC",
            }
            service_name = f"{self.computer_name}.{SERVICE_TYPE}"

            self.service_info = ServiceInfo(
                type_=SERVICE_TYPE,
                name=service_name,
                addresses=[socket.inet_aton(local_ip)],
                port=PORT,
                properties=desc,
                server=f"{socket.gethostname()}.local.",
            )

            self.zeroconf = Zeroconf()
            self.zeroconf.register_service(self.service_info)
            logger.info(f"mDNS registered: {service_name} on {local_ip}:{PORT}")
        except Exception as e:
            logger.error(f"Failed to start mDNS service: {e}")

    def stop_mdns(self):
        """Unregisters mDNS service."""
        if self.zeroconf and self.service_info:
            try:
                self.zeroconf.unregister_service(self.service_info)
                self.zeroconf.close()
                self.zeroconf = None
                self.service_info = None
                logger.info("mDNS service unregistered")
            except Exception as e:
                logger.error(f"Error stopping mDNS: {e}")

    def _get_local_ip(self) -> str:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
        except Exception:
            ip = "127.0.0.1"
        finally:
            s.close()
        return ip

    # -------------------------------------------------------------------------
    # WebSocket Server
    # -------------------------------------------------------------------------
    async def start_server(self):
        """Starts the WebSocket server listening on port 62233."""
        try:
            import websockets
        except ImportError:
            logger.error("websockets package not installed. Cannot start WebSocket server.")
            return

        self.set_status("waiting")
        self.loop = asyncio.get_running_loop()

        try:
            self.server = await websockets.serve(
                self._handle_client,
                "0.0.0.0",
                PORT,
                origins=[None],
                max_size=4096,  # Inbound tile commands are small.
                ping_interval=10,
                ping_timeout=10,
            )
            await asyncio.to_thread(self.start_mdns)
            logger.info(f"WebSocket server listening on port {PORT}")
        except Exception as e:
            logger.error(f"Failed to bind WebSocket server on port {PORT}: {e}")
            self.set_status("disconnected")

    async def stop(self):
        """Gracefully shuts down WebSocket server and mDNS."""
        await asyncio.to_thread(self.stop_mdns)
        if self.active_ws:
            try:
                await self.active_ws.close()
            except Exception:
                pass
            self.active_ws = None

        if self.server:
            self.server.close()
            await self.server.wait_closed()
            self.server = None

        self.set_status("disconnected")

    # -------------------------------------------------------------------------
    # WebSocket Client Handler
    # -------------------------------------------------------------------------
    async def _handle_client(self, websocket):
        if len(self.open_sockets) >= 32:
            await websocket.close(code=1013)
            return

        self.open_sockets.add(websocket)
        phone = None
        try:
            hello = await asyncio.wait_for(websocket.recv(), timeout=5)
            if not isinstance(hello, str):
                return
            message = json.loads(hello)
            if not isinstance(message, dict) or message.get("command") != "HELLO":
                return
            if message.get("protocolVersion", 1) != REQUIRED_PROTOCOL_VERSION:
                await websocket.send(ServerMessage.version_mismatch(REQUIRED_PROTOCOL_VERSION))
                return
            client_id = str(uuid.UUID(message.get("clientID", "")))
            nonce = base64.b64decode(message["nonce"], validate=True)
            name = message.get("deviceName")
            if len(nonce) != 32 or not isinstance(name, str) or not 0 < len(name.encode()) <= 256:
                return

            rows = message.get("gridRows")
            phone = NearbyPhone(websocket, uuid.uuid4().hex, client_id, name,
                                rows if type(rows) is int and 2 <= rows <= 4 else 2, nonce)
            self.peers[phone.id] = phone
            self._refresh_phones()
            await websocket.send(ServerMessage.pairing_pending())
            if (self.active_phone is None and self.pairing is None and self.preferred_phone == client_id
                    and self.page_store.trusted_devices.secret(client_id)):
                await self.select_phone(phone.id)

            async for frame in websocket:
                if phone.id not in self.peers or not isinstance(frame, bytes) or not phone.session:
                    return
                plain = phone.session.open(frame)
                if self.pairing and self.pairing["id"] == phone.id:
                    if plain != b"pair":
                        return
                    await self._activate(phone)
                elif self.active_phone is phone:
                    command = ClientCommand.parse(plain.decode())
                    if command.command == "REQUEST_SYNC":
                        await self._send_full_sync(websocket)
                    elif command.command == "TRIGGER_SLOT":
                        await self._handle_trigger_slot(command)
                    elif command.command == "PING":
                        await self._send(websocket, ServerMessage.pong())
                else:
                    return
        except (InvalidTag, TimeoutError, KeyError, ValueError, TypeError, AttributeError):
            pass
        except Exception as error:
            logger.debug("Phone connection ended: %s", error)
        finally:
            self.open_sockets.discard(websocket)
            if phone:
                self._remove_phone(phone)

    def _refresh_phones(self):
        store = self.page_store.trusted_devices
        self.available_phones = sorted([
            {"id": p.id, "name": p.name, "address": (p.socket.remote_address or ("",))[0],
             "trusted": store.secret(p.client_id) is not None}
            for p in self.peers.values() if self.active_phone is not p
        ], key=lambda p: (p["name"].casefold(), p["id"]))

    def _remove_phone(self, phone):
        self.peers.pop(phone.id, None)
        if self.pairing and self.pairing["id"] == phone.id:
            self.pairing = None
        if self.active_phone is phone:
            self.active_phone = self.active_ws = self.connected_client_id = None
            self.sent_pages = {}
            self.set_status("waiting")
        self._refresh_phones()

    async def _close_phone(self, phone):
        self._remove_phone(phone)
        await phone.socket.close()

    async def _expire_challenge(self, phone):
        if self.pairing and self.pairing["id"] == phone.id:
            await self._close_phone(phone)

    async def select_phone(self, phone_id, pair_again=False):
        phone = self.peers.get(phone_id)
        if phone is None or phone.session is not None:
            return False
        if self.pairing:
            previous = self.peers.get(self.pairing["id"])
            if previous:
                self._remove_phone(previous)
                asyncio.create_task(previous.socket.close())
        remembered = None if pair_again else self.page_store.trusted_devices.secret(phone.client_id)
        phone.secret = remembered or secrets.token_bytes(16)
        host_nonce = secrets.token_bytes(32)
        phone.session = SecureDeckSession(phone.secret, phone.nonce, host_nonce)
        self.pairing = {"id": phone.id, "name": phone.name,
                        "code": phone.secret.hex(" ", 4).upper() if remembered is None else None}
        if remembered is None:
            image = qrcode.make("MACDECK:2:" + phone.secret.hex().upper(), image_factory=PilImage)
            png = BytesIO()
            image.save(png, format="PNG")
            self.pairing["qr"] = "data:image/png;base64," + base64.b64encode(png.getvalue()).decode("ascii")
        asyncio.get_running_loop().call_later(
            120, lambda: asyncio.create_task(self._expire_challenge(phone))
        )
        await phone.socket.send(json.dumps({
            "type": "secureChallenge", "nonce": base64.b64encode(host_nonce).decode(),
            "needsCode": remembered is None,
        }))
        return True

    async def cancel_pairing(self):
        if self.pairing:
            phone = self.peers.get(self.pairing["id"])
            if phone:
                await self._close_phone(phone)

    async def _activate(self, phone):
        old = self.active_phone
        if old:
            self._remove_phone(old)
            asyncio.create_task(old.socket.close())
        self.page_store.trusted_devices.trust(phone.client_id, phone.name, phone.secret)
        self.preferred_phone = phone.client_id
        self.pairing = None
        self.active_phone = phone
        self.active_ws = phone.socket
        self.connected_client_id = phone.client_id
        self.page_store.grid_rows = phone.rows
        self.set_status("connected", phone.name)
        self._refresh_phones()
        await self._send(phone.socket, ServerMessage.pairing_approved())
        await self._send_full_sync(phone.socket)

    async def disconnect_device(self, client_id):
        if self.active_phone and client_id == self.connected_client_id:
            self.preferred_phone = None
            self.page_store.trusted_devices.preferred = None
            self.page_store.trusted_devices.save()
            await self._close_phone(self.active_phone)

    async def forget_device(self, client_id):
        if client_id == self.preferred_phone:
            self.preferred_phone = None
        self.page_store.trusted_devices.forget(client_id)
        for phone in list(self.peers.values()):
            if phone.client_id == client_id:
                await self._close_phone(phone)

    async def _send(self, websocket, message):
        phone = self.active_phone
        if phone is not None and phone.socket is websocket:
            await websocket.send(phone.session.seal(message.encode()))

    # -------------------------------------------------------------------------
    # Slot Execution & Sync
    # -------------------------------------------------------------------------
    async def _handle_trigger_slot(self, cmd):
        await self.execute_slot(self.sent_pages.get(cmd.pageID), cmd.slotIndex)

    async def execute_slot(self, page, slot):
        if not page or type(slot) is not int or not 0 <= slot < len(page.tiles):
            return
        tile = page.tiles[slot]
        if not tile:
            return
        target = tile.tileType
        try:
            if target.type == "discordControl":
                from integrations import discord_call
                if self.page_store.show_discord:
                    await asyncio.to_thread(discord_call, target.action)
            elif target.type == "obsControl":
                if self.page_store.show_obs:
                    await asyncio.to_thread(self.obs.execute, target)
            elif page.id == RUNNING_APPS_PAGE_ID:
                self.action_engine.focus_window(target.bundleIdentifier)
            else:
                self.action_engine.execute(target)
        except Exception as error:
            logger.warning("Deck action failed: %s", error)
            if self.active_ws and self.status == "connected":
                await self._send(self.active_ws, ServerMessage.error("Action unavailable. Check the desktop app."))

    async def _send_full_sync(self, websocket):
        """Sends all pages down to the phone client."""
        if websocket is not self.active_ws or self.status != "connected":
            return
        pages = self.page_store.all_pages
        self.sent_pages = {p.id: p for p in pages}
        msg = ServerMessage.page_sync(pages)
        await self._send(websocket, msg)
        logger.info("Sent full PAGE_SYNC to client")

    def broadcast_page_update(self):
        """Thread-safe / async broadcast of page updates to active client."""
        if self.active_ws and self.status == "connected":
            try:
                loop = self.loop
                if loop and loop.is_running():
                    asyncio.run_coroutine_threadsafe(
                        self._send_full_sync(self.active_ws), loop
                    )
            except Exception as e:
                logger.debug(f"Broadcast update failed: {e}")

    def switch_to_page(self, page_id: str):
        """Commands phone client to switch to a specific page."""
        if self.active_ws and self.status == "connected":
            try:
                loop = self.loop
                if loop and loop.is_running():
                    asyncio.run_coroutine_threadsafe(
                        self._send(self.active_ws, ServerMessage.switch_to_page(page_id)), loop
                    )
            except Exception as e:
                logger.debug(f"Switch to page failed: {e}")
