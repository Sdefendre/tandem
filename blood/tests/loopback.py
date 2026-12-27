"""End-to-end planner tests using the real executable and an ephemeral loopback server."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Event, Thread
import json
import subprocess
import sys

completed = Event()
requests = []
mode = ""


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, obj):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        requests.append((self.path, body))
        if mode == "redirect":
            self.send_response(307)
            self.send_header("Location", "/should-not-follow")
            self.end_headers()
            return
        if mode == "fallback" and len(requests) == 1:
            self.reply(400, {"message": "streaming is not supported"})
            return
        if mode == "http":
            self.reply(401, {"message": "private-provider-nonce"})
            return
        first = body["tool_choice"] == "required"
        name = "wait" if first else "done"
        args = {"milliseconds": 1} if first else {"message": "private-answer-nonce"}
        if mode == "consent":
            name, args = "type_text", {"text": "private-text-nonce"}
        call = dict(type="function", id="a" if first else "b",
                    function=dict(name=name, arguments=json.dumps(args)))
        if mode == "stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for obj in [dict(delta=dict(tool_calls=[dict(call, index=0)])),
                        dict(delta={}, finish_reason="tool_calls")]:
                self.wfile.write(b"data: " + json.dumps(dict(choices=[obj])).encode() + b"\r\n\r\n")
                self.wfile.flush()
            if first:
                completed.wait(6)
            else:
                completed.set()
            return
        self.reply(200, dict(choices=[dict(message=dict(role="assistant",
                                                       tool_calls=[call] * (2 if mode == "parallel" else 1)),
                                           finish_reason="tool_calls")]))


with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    for mode in ["stream", "fallback", "parallel", "redirect", "http", "consent"]:
        requests.clear()
        tools = "type_text" if mode == "consent" else "wait"
        proc = subprocess.run([sys.argv[1], "--tools", tools, "--timeout", "4",
                               "--base-url", f"http://127.0.0.1:{server.server_port}/v1/",
                               "Test fixture 111-22-3333"], input="y\n", text=True, capture_output=True, timeout=8)
        assert requests and all(path == "/v1/chat/completions" for path, _ in requests), mode
        assert "111-22-3333" not in json.dumps(requests)
        assert "private-" not in proc.stdout + proc.stderr, mode
        events = [json.loads(line) for line in proc.stdout.splitlines()]
        assert requests[0][1]["parallel_tool_calls"] is False
        if mode in ("stream", "fallback"):
            assert proc.returncode == 0 and events[-1]["event"] == "finished", (mode, events)
            assert [e["tool"] for e in events if e["event"] == "call"] == ["wait", "done"]
            assert requests[-1][1]["messages"][-1]["content"] == "Waited."
            if mode == "stream":
                assert completed.is_set() and len(requests) == 2
            else:
                assert len(requests) == 3 and not any(b.get("stream") for _, b in requests[1:])
        else:
            assert proc.returncode == 1 and events[-1]["event"] == "stopped", mode
            assert not any(e.get("status") == "ok" for e in events)
            assert len(requests) == 1, mode
        print("PASS", mode, len(requests), "requests")
    server.shutdown()
