"""Real stdio server termination by signal or EOF. No desktop interaction."""
import json
import signal
import subprocess
import sys
import time

for sig in [signal.SIGINT, signal.SIGTERM, None]:
    with subprocess.Popen([sys.argv[1], "mcp", "--tools", "wait"], text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        def send(method, params, request_id=None):
            frame = dict(jsonrpc="2.0", method=method, params=params)
            if request_id is not None:
                frame["id"] = request_id
            p.stdin.write(json.dumps(frame) + "\n")
            p.stdin.flush()

        try:
            send("initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                    clientInfo=dict(name="test", version="1")), 1)
            assert json.loads(p.stdout.readline())["id"] == 1
            send("notifications/initialized", {})
            send("tools/call", dict(name="wait", arguments=dict(milliseconds=5000)), 2)
            time.sleep(.1)
            if sig is None:
                p.stdin.close()
            else:
                p.send_signal(sig)
            assert p.wait(timeout=3) == 0
            assert not p.stdout.read()
            print("PASS", sig.name if sig else "EOF", "during wait")
        finally:
            if p.poll() is None:
                p.kill()
