"""Measure peak requested scratch bytes per SVG conversion, excluding the writer."""
import json
from pathlib import Path
import subprocess

cases = {
    f"{path.stem.split('-')[0]}:{i}": source.encode()
    for path in sorted(Path("tests/corpus").glob("*-docs.json"))
    for i, source in enumerate(json.loads(path.read_text()))
}
if len(cases) != 522 or any(b"\0" in s for s in cases.values()):
    raise ValueError("unexpected corpus")
records = b"\0".join(b"S" + source for source in cases.values())
rows = subprocess.check_output([".zig-cache/bench"], input=records).splitlines()
for key, row in zip(cases, rows, strict=True):
    scratch, output = map(int, row.split())
    print(key, len(cases[key]), scratch, output)
