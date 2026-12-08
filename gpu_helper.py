#!/usr/bin/env python3
"""
GPU helper for the llama-server monitor.

A web page cannot run nvidia-smi, so this tiny script does it for the page.
It only listens on 127.0.0.1 and uses nothing but the Python standard library.

  GET /gpu   -> JSON with VRAM, temperature, power, clock, utilisation
  GET /      -> the dashboard (index.html next to this file)

Run:  python gpu_helper.py        (or double-click start-dashboard.bat)
Then open http://127.0.0.1:8081
"""
import csv
import io
import json
import os
import shutil
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("GPU_HELPER_PORT", "8081"))
HERE = os.path.dirname(os.path.abspath(__file__))

FIELDS = [
    "name", "memory.used", "memory.total", "temperature.gpu", "power.draw",
    "power.limit", "clocks.gr", "clocks.max.gr", "utilization.gpu", "fan.speed",
    "clocks.mem", "clocks.max.mem", "utilization.memory",
]
KEYS = [
    "name", "mem_used_mib", "mem_total_mib", "temp_c", "power_w",
    "power_limit_w", "clock_mhz", "clock_max_mhz", "util_pct", "fan_pct",
    "mem_clock_mhz", "mem_clock_max_mhz", "mem_util_pct",
]
FALLBACKS = [
    r"C:\Windows\System32\nvidia-smi.exe",
    r"C:\Program Files\NVIDIA Corporation\NVSMI\nvidia-smi.exe",
]

_lock = threading.Lock()
_cache = {"at": 0.0, "data": None}


def find_smi():
    found = shutil.which("nvidia-smi")
    if found:
        return found
    for path in FALLBACKS:
        if os.path.exists(path):
            return path
    return None


def num(text):
    try:
        return float(text)
    except (TypeError, ValueError):
        return None  # "[N/A]" and similar


def read_gpus():
    smi = find_smi()
    if not smi:
        return {"ok": False, "error": "nvidia-smi was not found"}
    try:
        out = subprocess.run(
            [smi, "--query-gpu=" + ",".join(FIELDS), "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "error": "nvidia-smi failed: %s" % exc}
    if out.returncode != 0:
        return {"ok": False, "error": (out.stderr or out.stdout or "nvidia-smi error").strip()[:300]}
    gpus = []
    for row in csv.reader(io.StringIO(out.stdout), skipinitialspace=True):
        if len(row) != len(KEYS):
            continue
        gpu = {}
        for key, value in zip(KEYS, row):
            gpu[key] = value.strip() if key == "name" else num(value.strip())
        gpus.append(gpu)
    if not gpus:
        return {"ok": False, "error": "nvidia-smi returned no GPUs"}
    return {"ok": True, "time": time.time(), "gpus": gpus}


def snapshot():
    with _lock:  # several tabs polling should not spawn many nvidia-smi processes
        now = time.time()
        if _cache["data"] is None or now - _cache["at"] > 0.5:
            _cache["data"] = read_gpus()
            _cache["at"] = now
        return _cache["data"]


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, OPTIONS")
        self.end_headers()

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/gpu":
            self._send(200, json.dumps(snapshot()).encode(), "application/json")
        elif path in ("/", "/index.html"):
            try:
                with open(os.path.join(HERE, "index.html"), "rb") as fh:
                    self._send(200, fh.read(), "text/html; charset=utf-8")
            except OSError:
                self._send(404, b"index.html not found next to gpu_helper.py", "text/plain")
        else:
            self._send(404, b"not found", "text/plain")

    def log_message(self, *args):
        pass  # keep the console quiet


def main():
    if not find_smi():
        print("Warning: nvidia-smi was not found. The page will run, but GPU panels stay empty.")
    try:
        server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError as exc:
        print("Could not start on port %d: %s" % (PORT, exc))
        print("Is the helper already running? Set GPU_HELPER_PORT to use another port.")
        sys.exit(1)
    print("GPU helper running.  Dashboard: http://127.0.0.1:%d   (Ctrl+C to stop)" % PORT)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
