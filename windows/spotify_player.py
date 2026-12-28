"""Control Spotify's own Windows media session, never the global player."""
import asyncio
import base64
from datetime import datetime, timezone
from io import BytesIO
from deck_tools import ActionError


def progress(timeline, playing):
    start = timeline.start_time.total_seconds()
    seconds = timeline.position.total_seconds() - start
    duration = timeline.end_time.total_seconds() - start
    if playing and timeline.last_updated_time:
        stamp = timeline.last_updated_time.astimezone(timezone.utc)
        seconds += max(0, (datetime.now(timezone.utc) - stamp).total_seconds())
    return max(0, min(100, round(100 * seconds / duration))) if duration > 0 else 0


def resize_cover(data):
    from PIL import Image
    with Image.open(BytesIO(data)) as source:
        if source.width * source.height > 16_000_000:
            return None
        source.thumbnail((128, 128))
        result = BytesIO()
        source.convert("RGB").save(result, "PNG")
        return base64.b64encode(result.getvalue()).decode("ascii")


async def cover(thumbnail):
    from winrt.windows.storage.streams import DataReader
    stream = await thumbnail.open_read_async()
    try:
        size = stream.size
        if not 0 < size <= 3_000_000:
            return None
        reader = DataReader(stream.get_input_stream_at(0))
        try:
            if await reader.load_async(size) != size:
                return None
            data = bytearray(size)
            reader.read_bytes(data)
        finally:
            reader.close()
        return await asyncio.to_thread(resize_cover, data)
    finally:
        stream.close()


class Spotify:
    manager = None
    last_song = None
    artwork = None

    async def session(self):
        if self.manager is None:
            from winrt.windows.media.control import GlobalSystemMediaTransportControlsSessionManager
            self.manager = await GlobalSystemMediaTransportControlsSessionManager.request_async()
        return next((s for s in self.manager.get_sessions()
                     if s.source_app_user_model_id.casefold() in ("spotify.exe", "spotify")
                     or s.source_app_user_model_id.casefold().startswith("spotifyab.spotifymusic_")), None)

    async def press(self, option):
        session = await self.session()
        if not session:
            raise ActionError("Open Spotify and start playback first.")
        if option == "playPause":
            result = await session.try_toggle_play_pause_async()
        elif option == "next":
            result = await session.try_skip_next_async()
        elif option == "previous":
            result = await session.try_skip_previous_async()
        elif option == "shuffle":
            result = await session.try_change_shuffle_active_async(not session.get_playback_info().is_shuffle_active)
        elif option == "repeat":
            from winrt.windows.media import MediaPlaybackAutoRepeatMode as Repeat
            current = session.get_playback_info().auto_repeat_mode
            result = await session.try_change_auto_repeat_mode_async(Repeat.NONE if current else Repeat.LIST)
        else:
            result = False
        if not result:
            raise ActionError("Spotify doesn’t support that action in this session.")

    async def snapshot(self, include_track=True):
        session = await self.session()
        if not session:
            return {}
        info = session.get_playback_info()
        result = {}
        for key, value in (("shuffle", info.is_shuffle_active), ("repeat", info.auto_repeat_mode)):
            if value is not None:
                result[key] = dict(detail="On" if value else "Off", isActive=bool(value))
        if not include_track:
            return result
        song = await session.try_get_media_properties_async()
        if song:
            playing = info.playback_status.name == "PLAYING"
            title = " · ".join(s for s in (song.title, song.artist) if s)[:128]
            if title != self.last_song:
                self.last_song = title
                self.artwork = None
                if song.thumbnail:
                    try:
                        self.artwork = await asyncio.wait_for(cover(song.thumbnail), 1.5)
                    except Exception:
                        pass
            face = dict(detail=title or "Spotify", isActive=playing,
                        progress=progress(session.get_timeline_properties(), playing))
            if self.artwork:
                face["iconData"] = self.artwork
            result["playPause"] = face
        return result
