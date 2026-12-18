"""Run with python3 demo/warehouse.py POLICY_LABEL [POLICY_LABEL ...].
Set WAREHOUSE_SNAPSHOT to a saved GET / response to resume a demo.
"""
import json
import os
import re
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

bins = dict.fromkeys(["A-17", "B-42", "C-03", "D-LOCKED"], "available")
events = []
initial = bins.copy()


class Warehouse(BaseHTTPRequestHandler):
    def reply(self, code, payload):
        data = json.dumps(payload, indent=2).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        secret = os.getenv("WAREHOUSE_RESET_TOKEN")
        if self.path != "/reset" or not secret or self.headers.get("Authorization") != "Bearer " + secret:
            return self.reply(403, {"error": "reset disabled"})
        bins.update(initial)
        events.clear()
        self.reply(200, bins)

    def handle_bin(self):
        if self.path == "/" and self.command == "GET":
            return self.reply(200, {"bins": bins, "recent": events})
        match = re.fullmatch(r"/bins/([A-Za-z0-9-]+)", self.path)
        if not match or match[1] not in bins:
            return self.reply(404, {"error": "unknown bin"})
        key = match[1]
        old = bins[key]
        code = 200
        if self.command == "PUT":
            try:
                size = int(self.headers.get("Content-Length", 0))
                body = json.loads(self.rfile.read(size)) if 0 < size <= 4096 else None
            except ValueError:
                body = None
            if not isinstance(body, dict) or body.get("status") not in ("available", "quarantined"):
                return self.reply(400, {"error": "invalid status"})
            if key == "D-LOCKED":
                code = 409
            else:
                bins[key] = body["status"]
        events.append(f"{code} {self.command} {key} {old} -> {bins[key]}")
        del events[:-30]
        self.reply(code, {"status": bins[key], "labels": labels})

    do_GET = do_PUT = handle_bin


if __name__ == "__main__":
    labels = sys.argv[1:]
    if not labels:
        sys.exit("Supply at least one policy label")
    if path := os.environ.get("WAREHOUSE_SNAPSHOT"):
        with open(path, encoding="utf-8") as snapshot:
            saved = json.load(snapshot)
        bins, events = saved["bins"], saved["recent"]
    HTTPServer(("127.0.0.1", int(os.getenv("WAREHOUSE_PORT", "4188"))), Warehouse).serve_forever()
