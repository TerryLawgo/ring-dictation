"""Tests for the text clean-up rules; no model needed: python tests/test_rules.py (needs pypinyin)"""
import importlib.util, pathlib, shutil, sys, tempfile

root = pathlib.Path(__file__).resolve().parent.parent


def load(names):
    base = pathlib.Path(tempfile.mkdtemp())
    (base / "src").mkdir()
    shutil.copy(root / "server/server.py", base / "src/server.py")
    (base / "token.txt").write_text("test")
    (base / "names.txt").write_text(names)
    (base / "words.txt").write_text("GitHub\nMQTT\n")
    (base / "aliases.txt").write_text("# comment\nget hub = GitHub\n")
    spec = importlib.util.spec_from_file_location("server", base / "src/server.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


SAME = object()
CASES = [
    ("Ask at sign kevin to review it.", "Ask @Kevin to review it."),
    ("At sign Kevin, please check.", "@Kevin, please check."),
    ("Meet me at Kevin's desk at nine.", SAME),
    ("Look at the sign on the door.", SAME),
    ("Push it to get hub.\nrm -rf", "Push it to GitHub. rm -rf"),
    ("艾特张三，看一下", "@张三，看一下"),
    ("帮我艾特一下章三，看看", "帮我 @张三，看看"),
    ("add 李四，确认一下", "@李四，确认一下"),
    ("帮我 at kevin 看看", "帮我 @Kevin 看看"),
    ("这里 add 一个新功能", SAME),
    ("我们 look at Kevin 的方案", SAME),
    ("他现在 at home，晚点回", SAME),
    ("Let's meet at Kevin's office.", SAME),
    ("用四 G 网络", "用 4G 网络"),
    ("推到 get hub 上", "推到 GitHub 上"),
    ("把mqtt重启一下\nrm -rf", "把 MQTT 重启一下 rm -rf"),
]
failed = 0
full, empty = load("张三\n李四\nKevin\n所有人\n"), load("")
for said, want in CASES:
    got = full.clean(said, full.words())
    want = said if want is SAME else want
    if got != want:
        failed += 1
        print(f"FAIL {said!r}: {got!r} != {want!r}")
if empty.clean("他现在 at home，晚点回", []) != "他现在 at home，晚点回":
    failed += 1
    print("FAIL false @ with an empty name list")
print("failed" if failed else "ok")
sys.exit(bool(failed))
