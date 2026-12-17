# Loopback stand-in for a Chat Completions provider: saves the request body, then ends the run.
# Usage: python3 -I capture_server.py PORT OUTPUT.json
import http.server, json, sys

port, output = int(sys.argv[1]), sys.argv[2]
reply = {"choices": [{"finish_reason": "tool_calls", "message": {"role": "assistant", "tool_calls": [
    {"type": "function", "id": "2", "function": {"name": "done", "arguments": "{\"message\":\"captured\"}"}}]}}]}

class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        with open(output, "wb") as f:
            f.write(body)
        data = json.dumps(reply).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass

http.server.HTTPServer(("127.0.0.1", port), Handler).handle_request()
