"""A loopback-only Home Assistant test server shared by both hosts."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import threading


@contextmanager
def home_server():
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            self.server.calls.append(self.path)
            if self.headers.get("Authorization") != "Bearer fixture":
                return self.send_error(401)
            if self.path == "/api/":
                return self.reply({"message": "API running."})
            if self.path == "/api/states/light.desk":
                return self.reply({"state": "on" if self.server.light else "off"})
            if self.path == "/api/states/switch.large":
                self.send_response(200)
                self.send_header("Content-Length", "2000001")
                self.end_headers()
                return
            if self.path == "/api/states/switch.redirect":
                self.send_response(302)
                self.send_header("Location", "/do-not-follow")
                self.end_headers()
                return
            self.send_error(404)

        def do_POST(self):
            self.server.calls.append(self.path)
            data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if (self.path != "/api/services/light/toggle" or data != {"entity_id": "light.desk"}
                    or self.headers.get("Authorization") != "Bearer fixture"):
                return self.send_error(400)
            self.server.light = not self.server.light
            self.reply([])

        def reply(self, data):
            payload = json.dumps(data).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        server.calls = []
        server.light = False
        thread = threading.Thread(target=server.serve_forever, args=(0.03,), daemon=True)
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join()
        assert "/do-not-follow" not in server.calls
        assert server.light
