"""Every interface string has a Chinese translation: python tests/test_strings.py"""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
zh = json.loads((root / "strings/zh.json").read_text())
used = set()
for f in root.glob("*/main.swift"):
    used |= set(re.findall(r'\bL\("([^"]+)"', f.read_text()))
used |= set(re.findall(r'emit\((?:status|error)="([^"]+)"', (root / "server/server.py").read_text()))
missing, unused = used - zh.keys(), zh.keys() - used
print("missing:", missing or "none", "| unused:", unused or "none")
sys.exit(bool(missing))
