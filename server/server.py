"""接收 Pebble Index 01 的录音，用本地 Qwen3-ASR 识别，把结果以 JSON 行写到 stdout。

由 RingDictation.app 启动；父进程退出（stdin 关闭）时自动退出。录音识别后即删除，日志不记录文字内容。
"""
import collections, difflib, glob, hmac, html, ipaddress, json, os, queue, re, subprocess, sys, tempfile, threading, time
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
MAX_AGE = 30          # 录音结束超过这么多秒才送到，就不再自动输入
MODEL = "~/.cache/huggingface/hub/models--mlx-community--Qwen3-ASR-1.7B-8bit/snapshots/*"
jobs = queue.Queue()
seen = collections.deque(maxlen=200)
seen_lock = threading.Lock()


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
    name = subprocess.run(["/usr/sbin/scutil", "--get", "LocalHostName"], capture_output=True, text=True).stdout.strip()
    rows = "".join(
        f'<p>{label}</p><input readonly value="{html.escape(value)}"><button onclick="c(this)">复制</button>'
        for label, value in (("1. Webhook 网址", f"http://{name}.local:{PORT}/ring"),
                             ("2. 请求头名称", HEADER), ("3. 请求头的值", TOKEN)))
    return ("<!doctype html><meta name=viewport content='width=device-width,initial-scale=1'><title>戒指设置</title>"
            "<style>body{font:18px system-ui;padding:20px}input,button{width:100%;box-sizing:border-box;font-size:18px;"
            "padding:14px;margin:4px 0;border-radius:10px;border:1px solid #999}button{background:#0a62d0;color:#fff}</style>"
            f"{rows}<p>4. 发送内容选：录音 / Recording</p>"
            "<script>function c(b){var i=b.previousElementSibling;i.focus();i.setSelectionRange(0,999);"
            "b.textContent=document.execCommand('copy')?'已复制 ✓':'请长按上面的文字复制'}</script>")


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

    def do_POST(self):
        token = self.headers.get(HEADER, "").strip().encode()
        if not self.local() or not hmac.compare_digest(token, TOKEN.encode()):
            log(f"拒绝 {self.client_address[0]}：口令不对")
            return self.reply(401, "bad token\n")
        try:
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
            log("收到测试事件")
            return emit(status="测试事件已收到")
        if parts.get("audio"):
            when = parts.get("recordedAt", b"").decode("ascii", "ignore").strip()
            jobs.put((received, int(when) / 1000 if when.isdigit() else None, parts["audio"]))

    def log_message(self, fmt, *args):
        pass


def keep_sample(audio, text):
    """临时采样：samples/ENABLED 存在且不到 1 小时，最多留 10 段。"""
    flag = BASE / "samples/ENABLED"
    if not flag.exists() or time.time() - flag.stat().st_mtime > 3600:
        return
    n = len(list(flag.parent.glob("*.m4a"))) + 1
    if n <= 10:
        (flag.parent / f"{n:02d}.m4a").write_bytes(audio)
        (flag.parent / f"{n:02d}.txt").write_text(text)
        log(f"已采样 {n}/10")
    if n >= 10:
        flag.unlink()


def duration(path):
    out = subprocess.run(["/usr/bin/afinfo", path], capture_output=True, text=True, timeout=10).stdout
    m = re.search(r"estimated duration: ([\d.]+)", out)
    return float(m.group(1)) if m else 0.0


def sound(text):
    """每个汉字所有可能读音的集合（无声调）；抹平平翘舌、前后鼻音、n/l 的差别。"""
    from pypinyin import Style, pinyin
    def flat(p):
        return re.sub(r"ng$", "n", re.sub(r"^n", "l", re.sub(r"^([zcs])h", r"\1", p)))
    return [{flat(p) for p in ps} for ps in pinyin(text, style=Style.NORMAL, heteronym=True)]


names_cache = (None, [])


def names():
    """names.txt 里的人名，按长度从长到短；文件改了会自动重读。"""
    global names_cache
    path = BASE / "names.txt"
    stamp = path.stat().st_mtime if path.exists() else None
    if stamp != names_cache[0]:
        rows = sorted(words("names.txt"), key=len, reverse=True)
        names_cache = (stamp, [(n, None if n.isascii() else sound(n)) for n in rows])
    return names_cache[1]


def fix_name(m):
    """@ 后面的字：已经是名单里的名字就不动，否则按读音换成名单里的写法。"""
    rest = m.group(1)
    known = names()
    heard = sound(re.match(r"[\u4e00-\u9fff]*", rest)[0][:6])
    for size in sorted({len(n) for n, _ in known}, reverse=True):      # 长名字优先；同样长时，字面一致的优先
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
    """把口语的「艾特 / at + 名字」写成 @名字；普通英文里的 at 不动。"""
    gap = r"[\s，,、]*(?:一下[\s，,、]*)?"
    text = re.sub(r"\s*(?:艾特|爱特|哎特|埃特)" + gap, " @", text)
    if re.search(r"[\u4e00-\u9fff]", text):
        # 前面不是英文单词，后面是中文、大写开头的词或名单里的英文名，才算 @
        latin = [re.escape(n) for n, py in names() if py is None]
        known = r"|(?i:" + "|".join(latin) + r")\b" if latin else ""
        text = re.sub(r"(?<![A-Za-z0-9])(?<![A-Za-z0-9] )(?<![A-Za-z0-9][,.] )[Aa][Tt]" + gap + r"(?=[A-Z\u4e00-\u9fff]" + known + ")", " @", text)
        # at 常被听成 add；只有后面确实是名单里的人才算 @
        text = re.sub(r"(?<![A-Za-z0-9])(?<![A-Za-z0-9] )(?:add|ad|ed)" + gap + r"([^@\s，。,.]+)",
                      lambda m: " @" + m[1] if fix_name(m) != m[0] else m[0], text, flags=re.I)
    text = re.sub(r"\s+@", " @", text)
    return re.sub(r"([，。！？、；：（“])\s@", r"\1@", text).strip()


def clean(text, vocab, hints=()):
    # 换行和控制字符一律变空格，避免在终端里被当成回车执行
    text = re.sub(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]+", " ", text).strip()
    bare = re.sub(r"\W+", "", text).lower()
    if not bare or (len(bare) > 30 and bare in re.sub(r"\W+", "", "".join(hints or vocab)).lower()):
        return ""        # 没说话时模型可能照抄词表
    for line in words("aliases.txt"):
        wrong, eq, right = (x.strip() for x in line.partition("="))
        if eq and wrong and not line.startswith("#"):
            edge = (r"(?<![A-Za-z0-9])", r"(?![A-Za-z0-9])") if wrong.isascii() else ("", "")
            text = re.sub(edge[0] + re.escape(wrong) + edge[1], lambda _: right, text, flags=re.I)
    text = re.sub(r"([二三四五六])\s*G(?![A-Za-z])", lambda m: str("二三四五六".index(m[1]) + 2) + "G", text)
    for w in vocab:      # 英文词按词表里的大小写写
        if w.isascii():
            text = re.sub(rf"(?<![A-Za-z0-9]){re.escape(w)}(?![A-Za-z0-9])", lambda _: w, text, flags=re.I)
    text = re.sub(r"(?<=[\u4e00-\u9fff])(?=[2-6]G(?![A-Za-z]))", " ", text)
    # 中英文之间补空格
    text = re.sub(r"(?<=[\u4e00-\u9fff])(?=[A-Za-z])|(?<=[A-Za-z])(?=[\u4e00-\u9fff])", " ", text)
    return re.sub(r"@([^@]+)", fix_name, at_sign(text))


def watch_parent():
    sys.stdin.buffer.read()
    os._exit(0)


def main():
    sys.stdout = sys.stderr      # 第三方库的打印不能混进 JSON 通道
    threading.Thread(target=watch_parent, daemon=True).start()
    try:
        server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    except OSError as e:
        emit(error=f"端口 {PORT} 被占用")
        sys.exit(f"bind: {e}")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    emit(status="正在加载模型…")
    from mlx_audio.stt.utils import load_model
    found = glob.glob(os.path.expanduser(MODEL))
    if not found:
        emit(error="找不到识别模型")
        sys.exit("model missing")
    model = load_model(found[0])
    import numpy as np
    model.generate(np.zeros(16000, dtype=np.float32), language="zh")   # 预热，避免第一句偏慢
    emit(status="就绪")
    log("就绪")
    while True:
        received, when, audio = jobs.get()
        with tempfile.NamedTemporaryFile(suffix=".m4a") as f:
            f.write(audio)
            f.flush()
            try:
                seconds = duration(f.name)
                age = received - when - seconds if when else 0
                if age > MAX_AGE:
                    log(f"跳过旧录音：{age:.0f}s 前")
                    emit(status="跳过一条旧录音")
                    continue
                if seconds < 0.4:
                    log("跳过：录音太短")
                    continue
                start, vocab = time.time(), words()
                # common_words.txt 是通用英文词，只用来提示模型，不强制大小写
                hints = vocab + words("common_words.txt")
                text = clean(model.generate(f.name, language="zh", system_prompt=" ".join(hints)).text, vocab, hints)
                log(f"时长={seconds:.1f}s 传输延迟≈{age:.1f}s 识别={time.time() - start:.2f}s 字数={len(text)}")
                keep_sample(audio, text)
                emit(text=text) if text else emit(status="没听到内容")
            except Exception as e:
                log(f"识别失败：{type(e).__name__}: {e}")
                emit(error="识别失败，见日志")


if __name__ == "__main__":
    main()
