"""Serve a single inert local answer. Never read or display model or user data."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import subprocess
import sys
import threading


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        assert self.path == "/chat/completions" and "Authorization" not in self.headers
        assert self.rfile.read(int(self.headers["Content-Length"])) == b"{}"
        self.send_response(200)
        self.end_headers()
        try:
            self.wfile.write(b"fixture")
        except (BrokenPipeError, ConnectionResetError):
            pass


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}/chat/completions"],
                   check=True, timeout=10)
    server.shutdown()
