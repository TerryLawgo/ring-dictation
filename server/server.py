"""Receives Pebble Index 01 recordings, transcribes them locally with Qwen3-ASR, writes JSON lines to stdout.

Started by RingDictation.app; exits when the parent does (stdin closes). Audio is deleted once transcribed,
and the log never contains what was said.
"""
import collections, difflib, glob, hmac, html, ipaddress, json, os, queue, re, subprocess, sys, tempfile, threading, time, urllib.parse
from email.parser import BytesParser
from email.policy import HTTP
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
BASE = Path(__file__).resolve().parent.parent
PORT = int(os.environ.get("RING_PORT", "8765"))
TOKEN = (BASE / "token.txt").read_text().strip()
SETUP = BASE / "setup_code.txt"
HEADER = "X-Ring-Token"
MAX_BODY = 30 * 1024 * 1024
MAX_AGE = 30          # recordings that arrive later than this (seconds) are not typed
MODEL = "~/.cache/huggingface/hub/models--mlx-community--Qwen3-ASR-1.7B-8bit/snapshots/*"
LANGUAGE = ((BASE / "language.txt").read_text().strip() if (BASE / "language.txt").exists() else "") or "en"
LANGUAGE = None if LANGUAGE == "auto" else LANGUAGE     # en, zh, ja, ... or auto
jobs = queue.Queue()
seen = collections.deque(maxlen=200)
seen_lock = threading.Lock()
live = {}             # live session id -> {start, end, seen, state}; state: active / handover / typed / dropped
live_lock = threading.Lock()


def emit(**kw):
    sys.__stdout__.write(json.dumps(kw, ensure_ascii=False) + "\n")
    sys.__stdout__.flush()


def log(msg):
    path = BASE / "ring.log"
    if path.exists() and path.stat().st_size > 1_000_000:
        path.replace(BASE / "ring.log.old")
    with path.open("a") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")


def words(name="words.txt"):
    try:
        return [w.strip() for w in (BASE / name).read_text().splitlines() if w.strip()]
    except OSError:
        return []


def setup_page():
    zh = LANGUAGE == "zh"
    name = subprocess.run(["/usr/sbin/scutil", "--get", "LocalHostName"], capture_output=True, text=True).stdout.strip()
    labels = ("Webhook 网址", "请求头名称", "请求头的值") if zh else ("Webhook URL", "Header name", "Header value")
    copy, copied, manual, title, last = (
        ("复制", "已复制 ✓", "请长按上面的文字复制", "戒指设置", "发送内容选：录音 / Recording only") if zh else
        ("Copy", "Copied ✓", "Press and hold the text above to copy", "Ring setup", "What to send: Recording only"))
    rows = "".join(
        f'<p>{n}. {label}</p><input readonly value="{html.escape(value)}"><button onclick="c(this)">{copy}</button>'
        for n, (label, value) in enumerate(zip(labels, (f"http://{name}.local:{PORT}/ring", HEADER, TOKEN)), 1))
    return (f"<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><title>{title}</title>"
            "<style>body{font:18px system-ui;padding:20px}input,button{width:100%;box-sizing:border-box;font-size:18px;"
            "padding:14px;margin:4px 0;border-radius:10px;border:1px solid #999}button{background:#0a62d0;color:#fff}</style>"
            f"{rows}<p>4. {last}</p>"
            "<script>function c(b){var i=b.previousElementSibling;i.focus();i.setSelectionRange(0,999);"
            f"b.textContent=document.execCommand('copy')?'{copied}':'{manual}'}}</script>")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60

    def reply(self, code, text, ctype="text/plain"):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Type", f"{ctype}; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def read_body(self):
        if "chunked" in self.headers.get("Transfer-Encoding", "").lower():
            data = bytearray()
            while True:
                size = int(self.rfile.readline(100).split(b";")[0], 16)
                if size < 0 or len(data) + size > MAX_BODY:
                    return None
                if size == 0:
                    while self.rfile.readline(1000).strip():
                        pass
                    return bytes(data)
                data += self.rfile.read(size)
                self.rfile.readline(10)
        size = int(self.headers.get("Content-Length", 0))
        return self.rfile.read(size) if 0 <= size <= MAX_BODY else None

    def local(self):
        return ipaddress.ip_address(self.client_address[0]).is_private

    def do_GET(self):
        code = SETUP.read_text().strip() if SETUP.exists() else ""
        if self.local() and code and self.path == f"/setup/{code}" and time.time() - SETUP.stat().st_mtime < 1800:
            return self.reply(200, setup_page(), "text/html")
        self.reply(200, "ring receiver OK\n")

    def do_live(self):
        """The live app on this Mac posts all audio so far (16 kHz mono s16le) each time and gets the text back."""
        q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(self.path).query))
        body = self.read_body()
        if body is None or len(body) % 2 or not q.get("id") or not q.get("start", "").isdigit():
            return self.reply(400, "bad request\n")
        sid, start, final = q["id"], int(q["start"]) / 1000, q.get("final") == "1"
        with live_lock:
            for k in [k for k, v in live.items() if time.time() - v["seen"] > 300]:
                del live[k]
            s = live.setdefault(sid, {"start": start, "state": "active", "direct": q.get("direct") == "1"})
            s.update(end=start + len(body) / 32000, seen=time.time())
            result = live_reply(s)
        if result is None:
            box = queue.Queue()
            jobs.put(("live", sid, body, final, box))
            try:
                result = box.get(timeout=20)
            except queue.Empty:
                return self.reply(503, "busy\n")
        self.reply(200, json.dumps(result, ensure_ascii=False), "application/json")

    def do_POST(self):
        token = self.headers.get(HEADER, "").strip().encode()
        if not self.local() or not hmac.compare_digest(token, TOKEN.encode()):
            log(f"rejected {self.client_address[0]}: bad token")
            return self.reply(401, "bad token\n")
        try:
            if self.path.startswith("/live?"):
                if not ipaddress.ip_address(self.client_address[0]).is_loopback:
                    return self.reply(403, "local only\n")
                return self.do_live()
            body = self.read_body()
        except ValueError:
            return self.reply(400, "bad length\n")
        if body is None:
            return self.reply(413, "too large\n")
        received = time.time()
        ctype = self.headers.get("Content-Type", "").encode()
        msg = BytesParser(policy=HTTP).parsebytes(b"Content-Type: " + ctype + b"\r\n\r\n" + body)
        if not msg.is_multipart():
            return self.reply(400, "expected multipart\n")
        parts = {p.get_param("name", header="content-disposition"): p.get_payload(decode=True) or b""
                 for p in msg.iter_parts()}
        self.reply(200, "ok\n")
        delivery = self.headers.get("X-Index-Delivery")
        with seen_lock:
            if delivery and delivery in seen:
                return
            seen.append(delivery)
        if self.headers.get("X-Index-Test") == "true":
            log("test event received")
            return emit(status="Test event received")
        if parts.get("audio"):
            when = parts.get("recordedAt", b"").decode("ascii", "ignore").strip()
            jobs.put(("ring", received, int(when) / 1000 if when.isdigit() else None, parts["audio"]))

    def log_message(self, fmt, *args):
        pass


def keep_sample(audio, text):
    """Opt-in samples for tuning: only while samples/ENABLED exists and is under an hour old, at most 10."""
    flag = BASE / "samples/ENABLED"
    if not flag.exists() or time.time() - flag.stat().st_mtime > 3600:
        return
    n = len(list(flag.parent.glob("*.m4a"))) + 1
    if n <= 10:
        (flag.parent / f"{n:02d}.m4a").write_bytes(audio)
        (flag.parent / f"{n:02d}.txt").write_text(text)
        log(f"sampled {n}/10")
    if n >= 10:
        flag.unlink()


def duration(path):
    out = subprocess.run(["/usr/bin/afinfo", path], capture_output=True, text=True, timeout=10).stdout
    m = re.search(r"estimated duration: ([\d.]+)", out)
    return float(m.group(1)) if m else 0.0


def sound(text):
    """Possible toneless pinyin readings per Chinese character, with common accent differences (zh/z, ng/n, n/l) merged."""
    from pypinyin import Style, pinyin
    def flat(p):
        return re.sub(r"ng$", "n", re.sub(r"^n", "l", re.sub(r"^([zcs])h", r"\1", p)))
    return [{flat(p) for p in ps} for ps in pinyin(text, style=Style.NORMAL, heteronym=True)]


names_cache = (None, [])


def names():
    """Names from names.txt, longest first; re-read when the file changes."""
    global names_cache
    path = BASE / "names.txt"
    stamp = path.stat().st_mtime if path.exists() else None
    if stamp != names_cache[0]:
        rows = sorted(words("names.txt"), key=len, reverse=True)
        names_cache = (stamp, [(n, None if n.isascii() else sound(n)) for n in rows])
    return names_cache[1]


def fix_name(m):
    """Text after @: keep a known name, otherwise replace it with the listed name that sounds the same."""
    rest = m.group(1)
    known = names()
    heard = sound(re.match(r"[\u4e00-\u9fff]*", rest)[0][:6])
    for size in sorted({len(n) for n, _ in known}, reverse=True):      # longest first; exact spelling beats sound
        group = [(n, py) for n, py in known if len(n) == size]
        after = rest[size:size + 1]
        for n, py in group:
            if rest[:size].lower() == n.lower() and not (py is None and after.isascii() and after.isalnum()):
                return "@" + n + rest[size:]
        for n, py in group:
            if py and len(heard) >= size and all(x & y for x, y in zip(heard, py)):
                return "@" + n + rest[size:]
    word = re.match(r"[A-Za-z]{4,}", rest)
    if word:
        near = difflib.get_close_matches(word[0].lower(), [n.lower() for n, py in known if py is None], 1, 0.8)
        if near:
            return "@" + next(n for n, _ in known if n.lower() == near[0]) + rest[word.end():]
    return m.group(0)


def at_sign(text):
    """Turn a spoken "at sign Kevin" (or Chinese 艾特 / at + name) into @Kevin; a plain English "at" is left alone."""
    gap = r"[\s，,、]*(?:一下[\s，,、]*)?"
    text = re.sub(r"\s*\bat[- ]sign[\s,]+(?=\w)", " @", text, flags=re.I)
    text = re.sub(r"\s*(?:艾特|爱特|哎特|埃特)" + gap, " @", text)
    if re.search(r"[\u4e00-\u9fff]", text):
        # in Chinese text, "at" counts as @ only when no English word precedes it and a name-like word follows
        latin = [re.escape(n) for n, py in names() if py is None]
        known = r"|(?i:" + "|".join(latin) + r")\b" if latin else ""
        text = re.sub(r"(?<![A-Za-z0-9])(?<![A-Za-z0-9] )(?<![A-Za-z0-9][,.] )[Aa][Tt]" + gap + r"(?=[A-Z\u4e00-\u9fff]" + known + ")", " @", text)
        # "at" is often heard as "add"; accept that only before a listed name
        text = re.sub(r"(?<![A-Za-z0-9])(?<![A-Za-z0-9] )(?:add|ad|ed)" + gap + r"([^@\s，。,.]+)",
                      lambda m: " @" + m[1] if fix_name(m) != m[0] else m[0], text, flags=re.I)
    text = re.sub(r"\s+@", " @", text)
    return re.sub(r"([，。！？、；：（“])\s@", r"\1@", text).strip()


def clean(text, vocab, hints=()):
    # newlines and control characters become spaces, so nothing gets executed in a terminal
    text = re.sub(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]+", " ", text).strip()
    bare = re.sub(r"\W+", "", text).lower()
    if not bare or (len(bare) > 30 and bare in re.sub(r"\W+", "", "".join(hints or vocab)).lower()):
        return ""        # with no speech the model may parrot the word list
    for line in words("aliases.txt"):
        wrong, eq, right = (x.strip() for x in line.partition("="))
        if eq and wrong and not line.startswith("#"):
            edge = (r"(?<![A-Za-z0-9])", r"(?![A-Za-z0-9])") if wrong.isascii() else ("", "")
            text = re.sub(edge[0] + re.escape(wrong) + edge[1], lambda _: right, text, flags=re.I)
    text = re.sub(r"([二三四五六])\s*G(?![A-Za-z])", lambda m: str("二三四五六".index(m[1]) + 2) + "G", text)
    for w in vocab:      # use the casing from the word list
        if w.isascii():
            text = re.sub(rf"(?<![A-Za-z0-9]){re.escape(w)}(?![A-Za-z0-9])", lambda _: w, text, flags=re.I)
    text = re.sub(r"(?<=[\u4e00-\u9fff])(?=[2-6]G(?![A-Za-z]))", " ", text)
    # put a space between Chinese and Latin text
    text = re.sub(r"(?<=[\u4e00-\u9fff])(?=[A-Za-z])|(?<=[A-Za-z])(?=[\u4e00-\u9fff])", " ", text)
    return re.sub(r"@([^@]+)", fix_name, at_sign(text))


def live_reply(s):
    """Reply for a session that is already settled, or None while it is active."""
    if s is None or s["state"] == "dropped":
        return {"cancel": True}
    if "result" in s:       # the ring's own recording finished first; let the live app end with it
        s["taken"] = True
        return {"text": s["result"], "done": True}
    return None


def hand_over(text):
    """Let a session that is typing into the field correct itself with this text; if not picked up in 3 s, type it as usual."""
    with live_lock:
        s = next((s for s in live.values() if s["state"] == "handover"), None)
        if s is None:
            return False
        s.update(state="typed", result=text)

    def check():
        with live_lock:
            late = not s.get("taken")
            if late:
                s.pop("result")
                s["state"] = "dropped"
        if late and text:
            emit(text=text)
    threading.Timer(3, check).start()
    return True


def match_live(start, end):
    """Find live sessions for the ring recording [start, end]. Active ones are taken over (the ring has the full audio);
    if one was already typed, return when it ended. None if there is no match."""
    done = None
    with live_lock:
        for s in live.values():
            # live always starts after the press, so a start time inside this recording means the same press
            if not start - 0.7 <= s["start"] <= end + 0.3:
                continue
            log(f"live started {s['start'] - start:.1f}s after the press, {s['state']}")
            if s["state"] == "active":
                s["state"] = "handover" if s["direct"] and time.time() - s["seen"] < 3 else "dropped"
            elif s["state"] == "typed":
                done = max(done or 0, s["end"])     # one press can be split into several sessions
    return done


def watch_parent():
    sys.stdin.buffer.read()
    os._exit(0)


def main():
    sys.stdout = sys.stderr      # keep library prints out of the JSON channel
    threading.Thread(target=watch_parent, daemon=True).start()
    try:
        server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    except OSError as e:
        emit(error="Port is in use")
        sys.exit(f"bind: {e}")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    emit(status="Loading model…")
    from mlx_audio.stt.utils import load_audio, load_model
    found = glob.glob(os.path.expanduser(MODEL))
    if not found:
        emit(error="Speech model not found")
        sys.exit("model missing")
    model = load_model(found[0])
    import numpy as np
    model.generate(np.zeros(16000, dtype=np.float32), language=LANGUAGE)   # warm up so the first sentence is not slow
    emit(status="Ready")
    log("ready")

    def recognize(audio):
        vocab = words()
        # common_words.txt only hints the model; its casing is not enforced
        hints = vocab + words("common_words.txt")
        return clean(model.generate(audio, language=LANGUAGE, system_prompt=" ".join(hints)).text, vocab, hints)

    def spaced(text):
        """Leave a space after a sentence, so the next one does not stick to it."""
        return text + " " if text and LANGUAGE != "zh" and text[-1].isascii() else text

    def run_live(sid, body, final, box):
        try:
            start = time.time()
            text = recognize(np.frombuffer(body, dtype="<i2").astype(np.float32) / 32768)
            with live_lock:
                s = live.get(sid)
                ready = live_reply(s)
                ok = ready is None and s["state"] == "active"
                if ok and final:
                    # nothing heard: drop it and wait for the ring's own recording
                    s["state"] = "typed" if text else "dropped"
            if ok and final:
                log(f"live audio={len(body) / 32000:.1f}s asr={time.time() - start:.2f}s chars={len(text)}")
                if text and not s["direct"]:
                    emit(text=spaced(text))
            if final and not text and ok and s["direct"]:
                ready = {"cancel": True}
            box.put(ready or {"text": spaced(text) if final else text})
        except Exception as e:
            log(f"live recognition failed: {type(e).__name__}: {e}")
            with live_lock:
                if sid in live:
                    live[sid]["state"] = "dropped"
            box.put({"cancel": True})

    def run_ring(received, when, audio):
        with tempfile.NamedTemporaryFile(suffix=".m4a") as f:
            f.write(audio)
            f.flush()
            try:
                seconds = duration(f.name)
                age = received - when - seconds if when else 0
                if age > MAX_AGE:
                    log(f"skipped old recording: {age:.0f}s ago")
                    return emit(status="Skipped an old recording")
                if seconds < 0.4:
                    return log("skipped: too short")
                start, source, note = time.time(), f.name, ""
                done = match_live(when, when + seconds) if when else None
                if done:
                    rest = when + seconds - done
                    if rest < 1.0:
                        return log(f"audio={seconds:.1f}s transfer≈{age:.1f}s already typed live, skipped")
                    # live ended early: only add the part that was not typed
                    source = np.array(load_audio(f.name))[-int((rest + 0.2) * 16000):]
                    note = f" rest={rest:.1f}s"
                text = spaced(recognize(source))
                log(f"audio={seconds:.1f}s transfer≈{age:.1f}s asr={time.time() - start:.2f}s chars={len(text.strip())}{note}")
                keep_sample(audio, text)
                if text and hand_over(text):
                    return
                emit(text=text) if text else emit(status="Nothing heard")
            except Exception as e:
                log(f"recognition failed: {type(e).__name__}: {e}")
                emit(error="Recognition failed, see log")
            finally:
                with live_lock:      # not handed over (nothing heard or an error): let the live app finish on its own
                    for s in live.values():
                        if s["state"] == "handover":
                            s["state"] = "active"

    while True:
        kind, *job = jobs.get()
        run_live(*job) if kind == "live" else run_ring(*job)


if __name__ == "__main__":
    main()
