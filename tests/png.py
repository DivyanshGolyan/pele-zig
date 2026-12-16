"""Fingerprint themed native previews against a reviewed reference binary."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess


FALLBACKS = {'flowchart:69': b'UnsupportedShape', 'gantt:6': b'EmptyDiagram'}


def fingerprint(binary, family, index, source, mode):
    case = f'{family}:{index}'
    run = subprocess.run(
        [binary, mode], input=source.encode(), capture_output=True, timeout=10,
        env=dict(os.environ, TZ='UTC', SOURCE_DATE_EPOCH='1767225600'),
    )
    if case in FALLBACKS:
        reason = FALLBACKS[case]
        if (run.returncode != 1 or run.stdout or
                run.stderr.splitlines()[:1] != [b'error: ' + reason]):
            raise RuntimeError((case, mode, run.returncode, run.stderr[:160]))
        return reason.decode()
    if run.returncode or not run.stdout.startswith(b'\x89PNG\r\n\x1a\n'):
        raise RuntimeError((case, mode, run.returncode, run.stderr[:160]))
    return hashlib.sha256(run.stdout).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bin', type=Path, default=Path('zig-out/bin/pele'))
    parser.add_argument('--reference', type=Path)
    args = parser.parse_args()
    results = {}
    for path in sorted(Path(__file__).with_name('corpus').glob('*-docs.json')):
        family = path.name.removesuffix('-docs.json')
        for i, source in enumerate(json.loads(path.read_text(encoding='utf8'))):
            results[f'{family}:{i}'] = [
                fingerprint(args.bin, family, i, source, mode)
                for mode in ('--png', '--png-dark')
            ]
    if len(results) != 522:
        raise ValueError('Expected 522 fixtures')
    if args.reference:
        expected = json.loads(args.reference.read_text())
        for case in sorted(results.keys() | expected.keys()):
            if results.get(case) != expected.get(case):
                raise ValueError(f'{case} differs from {args.reference}')
    print(json.dumps(results, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
