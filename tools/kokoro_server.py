"""A small local text-to-speech service with the Kokoro voice model (free, runs on this computer), for Hailback's
Listen. Hailback forwards POST /api/tts here (config "tts_url"); it never talks to anything outside this computer.

Run it with the Python that has kokoro-onnx installed (tools/kokoro_setup.sh sets that up and keeps it running):
    python tools/kokoro_server.py [model folder] [port]
  model folder: holds kokoro-v1.0.int8.onnx (or kokoro-v1.0.onnx) and voices-v1.0.bin; default ~/.cache/hailback/kokoro
  port: default 8179

  GET  /voices   -> {"voices": ["bf_emma", ...]}  (English voices only)
  POST /tts      {"text": "...", "voice": "bf_emma", "speed": 1.0} -> audio/wav (16-bit mono)
"""
import io, json, os, queue, sys, threading, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
from kokoro_onnx import Kokoro

DIR = os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/.cache/hailback/kokoro")
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8179
model = next((os.path.join(DIR, f) for f in ("kokoro-v1.0.int8.onnx", "kokoro-v1.0.onnx") if os.path.exists(os.path.join(DIR, f))), None)
if not model:
    sys.exit(f"no Kokoro model in {DIR}: run tools/kokoro_setup.sh")
KOKORO = Kokoro(model, os.path.join(DIR, "voices-v1.0.bin"))
JOBS = queue.Queue()  # (arguments of KOKORO.create, box for its result)
# American (a) and British (b) English voices: female (f) and male (m)
VOICES = sorted(v for v in KOKORO.get_voices() if v[:2] in ("af", "am", "bf", "bm"))


def worker():
    """Makes all the speech, one request at a time, in this one thread: onnxruntime takes about 1.6 times as long for
    the same sentence when each request calls it from a new thread (1.2 s against 0.75 s on an M4)."""
    while True:
        args, box = JOBS.get()
        try:
            box.put((KOKORO.create(**args), None))
        except Exception as e:
            box.put((None, e))


def create(**args):
    box = queue.Queue()
    JOBS.put((args, box))
    out, err = box.get()
    if err:
        raise err
    return out


def wav_bytes(samples, rate):
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
    b = io.BytesIO()
    with wave.open(b, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm)
    return b.getvalue()


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/voices":
            return self._send(200, json.dumps({"voices": VOICES}))
        self._send(404, '{"error": "not found"}')

    def do_POST(self):
        if self.path != "/tts":
            return self._send(404, '{"error": "not found"}')
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 64_000)) or b"{}")
            text = str(body.get("text", "")).strip()[:4000]
            voice = body.get("voice") if body.get("voice") in VOICES else "bf_emma"
            speed = min(2.0, max(0.5, float(body.get("speed") or 1.0)))
        except Exception:
            return self._send(400, '{"error": "bad request"}')
        if not text:
            return self._send(400, '{"error": "no text"}')
        try:
            samples, rate = create(text=text, voice=voice, speed=speed, lang="en-gb" if voice[0] == "b" else "en-us")
        except Exception as e:
            return self._send(500, json.dumps({"error": f"{e!r:.200}"}))
        self._send(200, wav_bytes(samples, rate), "audio/wav")


if __name__ == "__main__":
    print(f"Kokoro voices on http://127.0.0.1:{PORT} ({len(VOICES)} English voices, model {os.path.basename(model)})", flush=True)
    threading.Thread(target=worker, daemon=True).start()
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
