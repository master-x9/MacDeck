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
import deck_tools
from spotify_player import Spotify
from qrcode.image.pil import PilImage
from dataclasses import dataclass
from concurrent.futures import ThreadPoolExecutor
from cryptography.exceptions import InvalidTag
from websockets.exceptions import ConnectionClosed
import logging
from typing import Optional, Callable
try:
    from .secure_session import PairingExchange, SecureDeckSession
    from .models import (
        ServerMessage, ClientCommand, TileType
    )
    from .page_store import (
        PageStore, RUNNING_APPS_PAGE_ID, supported, supported_options
    )
    from .action_engine import ActionEngine
except ImportError:
    from secure_session import PairingExchange, SecureDeckSession
    from models import (
        ServerMessage, ClientCommand, TileType
    )
    from page_store import (
        PageStore, RUNNING_APPS_PAGE_ID, supported, supported_options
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
    reuse_icons: bool = False
    reports_page: bool = False
    shared_dock: bool = False
    secret: bytes | None = None
    session: SecureDeckSession | None = None
    commitment: bytes | None = None
    exchange: PairingExchange | None = None
    phone_confirmed: bool = False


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
        self.dock_address = None
        self.open_sockets = set()
        self.preferred_phone = page_store.trusted_devices.preferred

        self.loop = None
        self.sent_keys = {}
        self.sent_icons = {}
        self.sent_pages = {}
        self.visible_page = None
        self.last_phone_page = None
        self.workflows = {}
        self.second_side = set()
        self.live_revision = 0
        self.levels = {}
        self.sounds = deck_tools.Soundboard()
        self.spotify = Spotify()
        self.home_server = None
        self.home = {}
        self.home_refresh = asyncio.Event()
        self.player = {}
        self.playing = frozenset()
        self.metrics = deck_tools.Metrics()
        self.readings = {}
        self.dashboard_seen = 0.0
        self.dashboard_rows = 2
        self.action_error = None
        # Serialize simulated key presses so simultaneous commands cannot mix modifiers.
        self.actions = ThreadPoolExecutor(max_workers=1)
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

    @staticmethod
    def local_addresses():
        import ipaddress
        import psutil
        local = [ipaddress.ip_network(cidr) for cidr in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16")]
        try:
            interfaces = psutil.net_if_addrs()
            status = psutil.net_if_stats()
        except (OSError, psutil.Error):
            return []
        return sorted({item.address for name, items in interfaces.items() if name in status and status[name].isup
                       for item in items if item.family == socket.AF_INET and
                       any(ipaddress.ip_address(item.address) in network for network in local)})

    def _get_local_ip(self) -> str:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
        except OSError:
            ip = next(iter(self.local_addresses()), "127.0.0.1")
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
        tasks = [task for task, _ in self.workflows.values()]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if self.sounds.playing:
            try:
                await asyncio.get_running_loop().run_in_executor(
                    self.actions, self.sounds.press, dict(kind="sound", target="all", option="stop"))
            except deck_tools.ActionError:
                pass
        self.actions.shutdown(wait=False, cancel_futures=True)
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
                                rows if type(rows) is int and 2 <= rows <= 4 else 2, nonce,
                                reuse_icons=message.get("supportsIconReuse") is True,
                                shared_dock=message.get("supportsSharedDock") is True,
                                reports_page=message.get("reportsPage") is True)
            if message.get("pairingCommitment") is not None:
                phone.commitment = base64.b64decode(message["pairingCommitment"], validate=True)
                if len(phone.commitment) != 32:
                    return
            self.peers[phone.id] = phone
            self._refresh_phones()
            await websocket.send(ServerMessage.pairing_pending())
            await self._resume_preferred(client_id)

            async for frame in websocket:
                if phone.id not in self.peers or not isinstance(frame, bytes):
                    return
                if phone.exchange:
                    if not self.pairing or self.pairing["id"] != phone.id:
                        return
                    phone.secret, digits = phone.exchange.finish(frame, phone.commitment, phone.nonce)
                    phone.session = SecureDeckSession(phone.secret, phone.nonce, phone.exchange.nonce)
                    phone.exchange = None
                    self.pairing = {**self.pairing, "digits": digits, "confirmed": False}
                    continue
                if not phone.session:
                    return
                plain = phone.session.open(frame)
                if self.pairing and self.pairing["id"] == phone.id:
                    if plain != b"pair" or phone.phone_confirmed:
                        return
                    phone.phone_confirmed = True
                    if not self.pairing.get("digits") or self.pairing.get("confirmed"):
                        await self._activate(phone)
                elif self.active_phone is phone:
                    command = ClientCommand.parse(plain.decode())
                    if command.command == "REQUEST_SYNC":
                        await self._send_full_sync(websocket)
                    elif command.command in ("TRIGGER_SLOT", "SET_LEVEL", "KEY_INPUT"):
                        await self._handle_trigger_slot(command)
                    elif command.command == "SET_GRID" and phone.commitment:
                        await self.set_grid_rows(command.gridRows)
                    elif command.command == "PAGE_VISIBLE":
                        if phone.reports_page and type(command.dockOnline) is bool:
                            self.dock_address = websocket.remote_address[0] if command.dockOnline else None
                            continue
                        page_id = command.pageID
                        if page_id == self.visible_page:
                            continue
                        if ((page_id is None and phone.reports_page)
                                or (isinstance(page_id, str) and page_id in self.sent_pages)):
                            self.visible_page = page_id
                            if page_id is not None and self.sent_pages[page_id]["pageNumber"] > 0:
                                self.last_phone_page = (phone.client_id, page_id)
                            self.home_refresh.set()
                            if page_id is not None:
                                await self._send_full_sync(websocket, force=False, live=True)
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
                # A reconnect can send HELLO before the old socket finishes closing.
                resume = self.active_phone is phone or (
                    self.pairing is not None and self.pairing["id"] == phone.id and self.pairing["code"] is None
                    and not phone.exchange and not self.pairing.get("digits"))
                self._remove_phone(phone)
                if resume:
                    await self._resume_preferred(phone.client_id)

    async def _resume_preferred(self, client_id):
        if self.active_phone or self.pairing or client_id != self.preferred_phone:
            return
        waiting = next((p for p in reversed(self.peers.values())
                        if p.client_id == client_id and p.session is None), None)
        if waiting and self.page_store.trusted_devices.secret(client_id):
            try:
                await self.select_phone(waiting.id)
            except (ConnectionClosed, OSError):
                pass  # The waiting socket's handler performs its own cleanup.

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
            self.dock_address = None
            self.sent_keys.clear()
            self.sent_icons.clear()
            self.sent_pages.clear()
            self.visible_page = None
            for task, source in self.workflows.values():
                if source is phone:
                    task.cancel()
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
        if phone is None or phone.session is not None or phone.exchange:
            return False
        if self.pairing:
            previous = self.peers.get(self.pairing["id"])
            if previous:
                self._remove_phone(previous)
                asyncio.create_task(previous.socket.close())
        remembered = None if pair_again else self.page_store.trusted_devices.secret(phone.client_id)
        self.pairing = {"id": phone.id, "name": phone.name, "code": None}
        extra = {}
        if remembered is None and phone.commitment:
            phone.exchange = PairingExchange()
            host_nonce = phone.exchange.nonce
            extra["comparisonKey"] = base64.b64encode(phone.exchange.public).decode()
        else:
            phone.secret = remembered or secrets.token_bytes(16)
            host_nonce = secrets.token_bytes(32)
            phone.session = SecureDeckSession(phone.secret, phone.nonce, host_nonce)
        if remembered is None and not phone.exchange:
            self.pairing["code"] = phone.secret.hex(" ", 4).upper()
            image = qrcode.make("MACDECK:2:" + phone.secret.hex().upper(), image_factory=PilImage)
            png = BytesIO()
            image.save(png, format="PNG")
            self.pairing["qr"] = "data:image/png;base64," + base64.b64encode(png.getvalue()).decode("ascii")
        asyncio.get_running_loop().call_later(
            120, lambda: asyncio.create_task(self._expire_challenge(phone))
        )
        await phone.socket.send(json.dumps({
            "type": "secureChallenge", "nonce": base64.b64encode(host_nonce).decode(),
            "needsCode": remembered is None, "hostId": self.host_id, **extra,
        }))
        return True

    async def confirm_pairing(self, phone_id, digits):
        if not self.pairing or self.pairing["id"] != phone_id or not digits or self.pairing.get("digits") != digits:
            return False
        phone = self.peers[phone_id]
        self.pairing = {**self.pairing, "confirmed": True}
        if phone.phone_confirmed:
            await self._activate(phone)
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
        if phone.commitment and self.page_store.preferred_rows:
            phone.rows = self.page_store.preferred_rows
        self.page_store.grid_rows = phone.rows
        self.set_status("connected", phone.name)
        self._refresh_phones()
        await self._send(phone.socket, ServerMessage.pairing_approved())
        if phone.commitment:
            await self._send_grid(phone)
        await self._send_full_sync(phone.socket)
        if self.last_phone_page:
            client, page_id = self.last_phone_page
            if client == phone.client_id and page_id in self.sent_pages:
                await self._send(phone.socket, ServerMessage.switch_to_page(page_id))

    async def _send_grid(self, phone):
        layout = {"type": "gridLayout", "gridRows": phone.rows}
        if phone.shared_dock:
            layout["dockSuffix"] = self.page_store.trusted_devices.dock_suffix
        await self._send(phone.socket, json.dumps(layout))

    async def set_grid_rows(self, rows):
        if type(rows) is not int or not 2 <= rows <= 4:
            return False
        store = self.page_store
        store.preferred_rows = store.grid_rows = rows
        store.save(settings_only=True)
        phone = self.active_phone
        if phone and phone.commitment:
            phone.rows = rows
            self.home_refresh.set()
            await self._send_grid(phone)
            await self._send_full_sync(phone.socket)
        return True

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
    @staticmethod
    def channel(target):
        if target.type == "tool" and target.action["kind"] == "volume":
            return target.action["target"].casefold()
        if target.type == "systemControl" and target.action in ("mute", "volumeUp", "volumeDown"):
            return "system"
        return None

    def display(self, tile):
        target = tile.tileType
        if target.type == "tool" and target.action["kind"] == "home":
            return self.home.get(target.action["target"], {"detail": "Set up" if not self.home_server else "…"})
        if target.type == "tool" and target.action["kind"] == "spotify":
            option = target.action["option"]
            face = self.player.get(option, {"detail": "Open Spotify"} if option == "playPause" else {}).copy()
            if tile.customIcon:
                face.pop("iconData", None)
            return face
        if target.type == "tool" and target.action["kind"] == "widget":
            return self.readings.get(target.action["target"], {"detail": "…"})
        channel = self.channel(target)
        if channel:
            status = self.levels.get(channel, {})
            if target.type == "systemControl":
                return {"detail": status["detail"]} if status else {}
            face = {"detail": status.get("detail", "No audio")}
            if target.action["option"] != "mute":
                face["control"] = target.action["option"]
                if status:
                    face["level"] = status["level"]
            return face
        face = {}
        if tile.id in self.workflows:
            face["detail"] = "Running"
        if target.alternate and tile.id in self.second_side:
            face["displayLabel"] = target.alternate["label"]
        return face

    def update_live(self, **updates):
        if any(getattr(self, name) != value for name, value in updates.items()):
            for name, value in updates.items():
                setattr(self, name, value)
            self.live_revision += 1
            self.broadcast_page_update(live=True)

    def has_live_display(self):
        if self.active_phone and (self.visible_page is not None or not self.active_phone.reports_page):
            return True
        return asyncio.get_running_loop().time() - self.dashboard_seen < 6

    def observed_keys(self):
        preview = asyncio.get_running_loop().time() - self.dashboard_seen < 6
        phone = self.active_phone
        legacy = phone and not phone.reports_page and self.visible_page is None
        for page in self.page_store.pages:
            preview_rows = self.dashboard_rows if preview and page.id == self.page_store.selected_page_id else 0
            phone_rows = phone.rows if phone and (legacy or self.visible_page == page.id) else 0
            if preview_rows or phone_rows:
                yield from filter(None, page.tiles[:max(preview_rows, phone_rows) * 5])

    async def monitor_home(self):
        limit = asyncio.Semaphore(4)
        while True:
            self.home_refresh.clear()
            server = self.home_server
            if server and self.has_live_display() and deck_tools.interactive_desktop():
                entities = {key.tileType.action["target"] for key in self.observed_keys()
                            if key.tileType.type == "tool" and key.tileType.action["kind"] == "home"}

                async def read(entity):
                    async with limit:
                        if self.home_refresh.is_set():
                            return entity, {}
                        try:
                            return entity, await asyncio.to_thread(server.state, entity)
                        except Exception:
                            return entity, {"detail": "Unavailable"}

                states = await asyncio.gather(*(read(entity) for entity in entities))
                if self.home_server is server and not self.home_refresh.is_set():
                    self.update_live(home=dict(states))
            try:
                await asyncio.wait_for(self.home_refresh.wait(), timeout=5)
            except TimeoutError:
                pass

    async def monitor_spotify(self):
        # Reading artwork from an unresponsive player must not stall meters or sound buttons.
        while True:
            if self.has_live_display():
                options = {key.tileType.action["option"] for key in self.observed_keys()
                           if key.tileType.type == "tool" and key.tileType.action["kind"] == "spotify"}
                if options.intersection(("playPause", "repeat", "shuffle")) and deck_tools.interactive_desktop():
                    try:
                        player = await asyncio.wait_for(self.spotify.snapshot("playPause" in options), timeout=3)
                    except Exception:
                        self.spotify.manager = None
                        player = {}
                    self.update_live(player=player)
            await asyncio.sleep(1)

    async def monitor_keys(self):
        loop = asyncio.get_running_loop()
        next_sample = 0
        while True:
            if loop.time() >= next_sample and self.has_live_display() and deck_tools.interactive_desktop():
                next_sample = loop.time() + 1
                keys = list(self.observed_keys())
                if self.second_side:
                    self.second_side.intersection_update(key.id for page in self.page_store.pages for key in page.tiles if key)
                targets = {target for key in keys if (target := self.channel(key.tileType))}
                metrics = {key.tileType.action["target"] for key in keys
                           if key.tileType.type == "tool" and key.tileType.action["kind"] == "widget"}
                updates = {}
                if targets:
                    try:
                        updates["levels"] = await loop.run_in_executor(self.actions, deck_tools.mixer_snapshot, targets)
                    except Exception:
                        updates["levels"] = {}
                if metrics:
                    try:
                        updates["readings"] = await loop.run_in_executor(self.actions, self.metrics.read, metrics)
                    except Exception:
                        updates["readings"] = {name: {"detail": "—"} for name in metrics}
                self.update_live(**updates)
            if self.playing:
                try:
                    self.update_live(playing=await loop.run_in_executor(self.actions, self.sounds.active))
                except deck_tools.ActionError:
                    self.update_live(playing=frozenset(self.sounds.playing))
            await asyncio.sleep(0.35 if self.playing else 1)

    def is_active(self, tile):
        if tile.tileType.type == "tool" and tile.tileType.action["kind"] == "home":
            return self.home.get(tile.tileType.action["target"], {}).get("isActive", False)
        if tile.tileType.type == "tool" and tile.tileType.action["kind"] == "spotify":
            return self.player.get(tile.tileType.action["option"], {}).get("isActive", False)
        if tile.tileType.type == "tool" and tile.tileType.action["kind"] == "sound":
            return tile.tileType.action["target"] in self.playing
        channel = self.channel(tile.tileType)
        if channel and (tile.tileType.type == "tool" or tile.tileType.action == "mute"):
            return self.levels.get(channel, {}).get("isActive", False)
        return (tile.isActive or tile.id in self.workflows or tile.id in self.second_side or
                (tile.tileType.action == "keepAwake" and getattr(self.action_engine, "is_keep_awake_active", False) is True))

    async def _handle_trigger_slot(self, cmd):
        if type(cmd.slotIndex) is not int or not isinstance(cmd.pageID, str):
            return
        last_id = self.sent_keys.get((cmd.pageID, cmd.slotIndex))
        if not last_id or (cmd.tileID is not None and cmd.tileID != last_id):
            return
        page = next((p for p in self.page_store.all_pages if p.id == cmd.pageID), None)
        if cmd.command == "KEY_INPUT":
            if cmd.tileID and isinstance(cmd.input, dict):
                await self.execute_slot(page, cmd.slotIndex, last_id, self.active_phone, key_input=cmd.input)
        elif cmd.command == "SET_LEVEL":
            if cmd.tileID and type(cmd.value) is int:
                await self.execute_slot(page, cmd.slotIndex, last_id, self.active_phone, level=cmd.value)
        else:
            await self.execute_slot(page, cmd.slotIndex, last_id, self.active_phone)

    async def execute_slot(self, page, slot, tile_id=None, phone=None, *, level=None, key_input=None):
        if not page or type(slot) is not int or not 0 <= slot < len(page.tiles) or not deck_tools.interactive_desktop():
            return False
        tile = page.tiles[slot]
        if not tile or (tile_id is not None and tile.id != tile_id):
            return False
        target = tile.tileType
        if key_input is not None:
            if (not tile_id or not isinstance(key_input, dict) or not isinstance(key_input.get("kind"), str)
                    or not supported_options(tile)):
                return False
            step = (tile.bindings or {}).get(key_input["kind"])
            if step and key_input == {"kind": key_input["kind"], "dx": 0, "dy": 0} and all(
                    type(key_input[n]) is int for n in ("dx", "dy")):
                return await self._press(tile.id, TileType.from_dict(step["action"]), phone)
            if (phone is None or target.type != "tool" or target.action["kind"] != "trackpad"
                    or not deck_tools.valid_pointer(key_input)):
                return False
            try:
                return await asyncio.get_running_loop().run_in_executor(self.actions, self.action_engine.pointer, key_input)
            except Exception as error:
                logger.warning("Pointer unavailable (%s)", type(error).__name__)
                return False
        if level is not None:
            if (type(level) is not int or not 0 <= level <= 100 or not tile_id or target.type != "tool"
                    or target.action["kind"] != "volume" or target.action["option"] not in ("dial", "slider")):
                return False
            return await self._execute(target, phone, level=level)
        if target.type == "pageLink":
            destination = self.page_store.user_page(target.pageID)
            if not destination:
                return False
            if phone is None:
                self.page_store.selected_page_id = target.pageID
            elif destination.has_keys(phone.rows):
                self.switch_to_page(target.pageID)
            else:
                await self._send(phone.socket, ServerMessage.error("This page has no keys in your phone layout."))
                return False
            return True
        if target.type == "multiAction":
            if not supported(target):
                return False
            if tile.id in self.workflows:
                self.workflows[tile.id][0].cancel()
            else:
                self._start(tile.id, phone, self._run_steps(page.id, slot, tile, phone))
            return True
        return await self._press(tile.id, target, phone, page.id == RUNNING_APPS_PAGE_ID)

    async def _press(self, tile_id, target, phone, focus=False):
        if target.type == "tool" and target.action["kind"] == "developer":
            if tile_id not in self.workflows:
                self._start(tile_id, phone, self._execute(target, phone))
            return True
        return await self._execute(target, phone, focus)

    def _start(self, tile_id, phone, action):
        task = asyncio.create_task(action)
        self.workflows[tile_id] = (task, phone)
        task.add_done_callback(lambda _: self._finished(tile_id))
        self.broadcast_page_update()

    async def _run_steps(self, page_id, slot, tile, phone):
        alternate = tile.tileType.alternate
        steps = alternate["steps"] if alternate and tile.id in self.second_side else tile.tileType.steps

        def valid():
            page = self.page_store.user_page(page_id)
            return (page and page.tiles[slot] is tile and (phone is None or self.active_phone is phone)
                    and deck_tools.interactive_desktop())

        for step in steps:
            if step["delayMs"]:
                await asyncio.sleep(step["delayMs"] / 1000)
            if not valid():
                return
            if not await self._execute(TileType.from_dict(step["action"]), phone):
                return
        if alternate and valid():
            self.second_side.symmetric_difference_update({tile.id})
            self.live_revision += 1

    def _finished(self, tile_id):
        self.workflows.pop(tile_id, None)
        self.broadcast_page_update()

    async def _execute(self, target, phone, focus=False, *, level=None):
        try:
            if target.type == "tool" and target.action["kind"] == "home":
                if not self.home_server:
                    raise deck_tools.ActionError("Connect Home Assistant in the key editor.")
                await asyncio.to_thread(self.home_server.perform, target.action)
                self.home_refresh.set()
            elif target.type == "tool" and target.action["kind"] == "developer":
                import local_tasks
                await local_tasks.execute(self.page_store.storage_dir, target.action)
            elif target.type == "tool" and target.action["kind"] == "spotify":
                await asyncio.wait_for(self.spotify.press(target.action["option"]), timeout=4)
            elif target.type == "tool" and target.action["kind"] == "sound":
                playing = await asyncio.get_running_loop().run_in_executor(self.actions, self.sounds.press, target.action)
                self.update_live(playing=playing)
            elif target.type == "tool" and target.action["kind"] == "widget":
                metric = target.action["target"]
                values = await asyncio.get_running_loop().run_in_executor(self.actions, self.metrics.read, {metric})
                self.update_live(readings={**self.readings, **values})
            elif target.type == "tool" and target.action["kind"] == "volume":
                state = await asyncio.get_running_loop().run_in_executor(
                    self.actions, deck_tools.change_volume, target.action, level)
                self.update_live(levels={**self.levels, self.channel(target): state})
            elif target.type == "discordControl":
                from integrations import discord_call
                if not self.page_store.show_discord:
                    return False
                await asyncio.to_thread(discord_call, target.action)
            elif target.type == "obsControl":
                if not self.page_store.show_obs or not supported(target):
                    return False
                await asyncio.to_thread(self.obs.execute, target)
            elif focus:
                self.action_engine.focus_window(target.bundleIdentifier)
            elif target.action in ("keepAwake", "kbBrightnessUp", "kbBrightnessDown"):
                # Execution-state assertions and WinRT lighting belong to the host loop thread.
                self.action_engine.execute(target)
                if target.action == "keepAwake":
                    self.broadcast_page_update()
            else:
                await asyncio.get_running_loop().run_in_executor(self.actions, self.action_engine.execute, target)
            return True
        except Exception as error:
            logger.warning("Deck action failed (%s)", type(error).__name__)
            message = str(error) if isinstance(error, deck_tools.ActionError) else "Action unavailable. Check the desktop app."
            self.action_error = {"id": uuid.uuid4().hex, "message": message}
            if phone and self.active_phone is phone:
                await self._send(phone.socket, ServerMessage.error(message))
            return False

    async def _send_full_sync(self, websocket, force=True, *, live=False):
        if websocket is not self.active_ws or not self.active_phone:
            return
        if live and self.active_phone.reports_page and self.visible_page is None:
            return
        rows = self.active_phone.rows
        pages = [page for page in self.page_store.all_pages if page.has_keys(rows)]
        if self.visible_page and not any(p.id == self.visible_page for p in pages):
            self.visible_page = None
        single = self.visible_page if live and not force and [p.id for p in pages] == list(self.sent_pages) else None
        if single is None:
            self.sent_keys = {(p.id, slot): tile.id for p in pages
                              for slot, tile in enumerate(p.tiles[:rows * 5]) if tile}
        if force:
            self.sent_icons.clear()
            self.sent_pages.clear()
        icons = self.sent_icons if self.active_phone.reuse_icons else None
        message = ServerMessage.page_sync(pages, rows, icons, self.is_active, self.display,
                                          self.sent_pages, partial=self.visible_page is not None, live_page=single)
        if message:
            await self._send(websocket, message)

    def broadcast_page_update(self, force=False, *, live=False):
        if self.active_ws and self.loop and self.loop.is_running():
            asyncio.run_coroutine_threadsafe(self._send_full_sync(self.active_ws, force, live=live), self.loop)

    def switch_to_page(self, page_id: str, *, force=False):
        socket = self.active_ws
        if not socket or not self.loop or not self.loop.is_running():
            return

        async def show():
            if force or page_id not in self.sent_pages:
                await self._send_full_sync(socket, force=force)
            if page_id in self.sent_pages:
                await self._send(socket, ServerMessage.switch_to_page(page_id))

        pending = show()
        try:
            asyncio.run_coroutine_threadsafe(pending, self.loop)
        except RuntimeError as error:
            pending.close()
            logger.debug("Page switch unavailable: %s", error)
