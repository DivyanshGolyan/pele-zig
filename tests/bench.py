"""Run from the repo root after building .zig-cache/bench (see bench.md)."""
import argparse
import hashlib
import os
import collections
import io
import json
import pathlib
import statistics
import struct
import subprocess
import zlib


parser = argparse.ArgumentParser()
parser.add_argument('variant', nargs='?', default='light', choices=['light', 'dark', 'expanded', 'expanded-dark'])
parser.add_argument('--rui', action='store_true', help='Use Rui direct colors and monospace text')
parser.add_argument('--details', action='store_true', help='Print each corpus result and raw timing sample')
parser.add_argument('--example', type=pathlib.Path, help='Time an additional Mermaid input')
parser.add_argument('--qualify', action='store_true', help='Probe bounded native renders and cancellation')
args = parser.parse_args()
variant = args.variant
env = {k: v for k, v in os.environ.items() if k not in ('PELE_DARK', 'PELE_EXPANDED', 'PELE_RUI')}
if args.rui:
    env['PELE_RUI'] = '1'
if 'dark' in variant:
    env['PELE_DARK'] = '1'
if 'expanded' in variant:
    env['PELE_EXPANDED'] = '1'


def check_png(data):
    if data[:8] != b'\x89PNG\r\n\x1a\n':
        raise ValueError('PNG signature')
    pos = 8
    chunks = {}
    while pos < len(data):
        size, kind = struct.unpack_from('>I4s', data, pos)
        end = pos + 8 + size
        if zlib.crc32(data[pos + 4:end]) != struct.unpack_from('>I', data, end)[0]:
            raise ValueError('PNG checksum')
        chunks[kind] = data[pos + 8:end]
        pos = end + 4
    width, height, depth, color, compression, filters, interlace = struct.unpack('>IIBBBBB', chunks[b'IHDR'])
    if (depth, color, compression, filters, interlace) != (8, 3, 0, 0, 0) or chunks[b'IEND']:
        raise ValueError('Unexpected PNG format')
    if args.rui:
        paper = '1b2136' if 'dark' in variant else 'f3eee2'
        if chunks[b'PLTE'][:3].hex() != paper:
            raise ValueError('Missing Rui background')
    pixels = zlib.decompress(chunks[b'IDAT'])
    if len(pixels) != (width + 1) * height or any(pixels[::width + 1]):
        raise ValueError('Unexpected scanlines')
    if not 0 < max(pixels) < len(chunks[b'PLTE']) // 3:
        raise ValueError('Blank or invalid indexed image')
    return f'{width}x{height}'


def run(cases, timed=False):
    records = bytearray()
    for source in cases.values():
        if '\0' in source:
            raise ValueError('Embedded record separator')
        records.extend(('T' if timed else 'M').encode() + source.encode() + b'\0')
    stream = io.BytesIO(subprocess.check_output(['.zig-cache/bench'], input=records, env=env))
    for name in cases:
        status, *numbers = stream.readline().decode().split()
        graph, raster, output, *samples = map(int, numbers)
        if status == 'OutOfMemory' or (timed and len(samples) != 31):
            raise RuntimeError((name, status))
        dimensions = check_png(stream.read(output)) if status == 'ok' else '-'
        yield name, status, graph + raster + output, graph, raster, output, dimensions, samples
    if stream.read():
        raise ValueError('Extra records')


fixtures = {}
for path in sorted(pathlib.Path('tests/corpus').glob('*-docs.json')):
    family = path.name.removesuffix('-docs.json')
    for i, source in enumerate(json.loads(path.read_text(encoding='utf8'))):
        fixtures[f'{family}:{i}'] = source
if len(fixtures) != 522:
    raise ValueError('Expected 522 fixtures')

def qualify():
    import resource
    import sys

    stress = {
        'chain200': 'flowchart LR\n' + '\n'.join(f'N{i} --> N{i+1}' for i in range(200)),
        'fan400': 'flowchart LR\n' + ' & '.join(f'N{i}' for i in range(20)) + ' --> ' + ' & '.join(f'M{i}' for i in range(20)),
        'duplicates': 'flowchart LR\n' + 'A-->B\n' * 500,
        'nodes': 'flowchart LR\n' + ''.join(f'N{i}\n' for i in range(800)),
        'long': 'flowchart LR\nA[' + 'X' * 4079 + ']\n',
        'pie': 'pie\n' + ''.join(f'"{i}":1\n' for i in range(450)),
        'sequence': 'sequenceDiagram\n' + 'A->>B:x\n' * 500,
        'nested': 'flowchart LR\n' + ''.join(f'subgraph G{i}\n' for i in range(200)) + 'A-->B\n' + 'end\n' * 200,
    }
    cases = fixtures | stress
    expected = {'flowchart:69': 'UnsupportedShape', 'gantt:6': 'EmptyDiagram'}
    if any(len(source.encode()) > 4096 or '\0' in source for source in cases.values()):
        raise ValueError('Invalid probe source')
    hashes = {}
    print('variant run mode name source_bytes status peak graph image png dimensions elapsed_ns gap_ns sha256')
    for iteration in range(5):
        order = list(cases)
        if iteration % 2:
            order.reverse()
        for mode in ('Q', 'C'):
            records = b''.join(mode.encode() + cases[name].encode() + b'\0' for name in order)
            stream = io.BytesIO(subprocess.check_output(['.zig-cache/bench'], input=records, env=env, timeout=90))
            for name in order:
                status, *numbers = stream.readline().decode().split()
                total, graph, image, size, ns, gap = map(int, numbers)
                png = stream.read(size)
                dimensions = check_png(png) if status == 'ok' else '-'
                digest = hashlib.sha256(png).hexdigest()
                if status == 'ok' and hashes.setdefault(name, digest) != digest:
                    raise ValueError(('PNG changed', name))
                canceled = mode == 'C' and status in ('OutOfMemory', 'Canceled') and ns >= 1_000_000
                if name in fixtures and not canceled and status != expected.get(name, 'ok'):
                    raise ValueError((name, status))
                print(variant, iteration, mode, name, len(cases[name].encode()), status, total, graph, image, size, dimensions, ns, gap, digest)
            if stream.read():
                raise ValueError('Extra records')
    print('child ru_maxrss', resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss, sys.platform, file=sys.stderr)


if args.qualify:
    qualify()
    raise SystemExit


examples = {'chain': 'flowchart LR\nLoad --> Check --> Save',
            'branch': 'flowchart TD\nStart --> Check\nCheck --> Accept\nCheck --> Reject'}
if args.rui:
    for name in ('sequence:1', 'gantt:0', 'pie:0'):
        examples[name] = fixtures[name]
if args.example:
    examples['example'] = args.example.read_bytes().decode('utf8')
print('name status total graph raster output dimensions min median p95 max (ns)')
pooled = collections.defaultdict(list)
for i in range(6):
    for *row, samples in run(dict(reversed(list(examples.items()))) if i % 2 else examples, timed=True):
        if args.details:
            print('samples', row[0], i, *samples)
        pooled[row[0]].extend(samples)
        print(*row, min(samples), statistics.median(samples), sorted(samples)[29], max(samples))

for name, samples in pooled.items():
    print(name, len(samples), 'samples, median and p95 (ns)', statistics.median(samples), sorted(samples)[(95 * len(samples) - 1) // 100])

stress = 'flowchart LR\n' + '\n'.join(f'N{i} --> N{i+1}' for i in range(200))
print(*next(run({'stress': stress}))[:-1])
fallbacks = {'flowchart:69': 'UnsupportedShape', 'gantt:6': 'EmptyDiagram'}
unexpected = []
counts = collections.Counter()
peaks = {}
for name, status, total, *rest in run(fixtures):
    if args.details:
        print('fixture', name, status, total, *rest[:-1])
    expected = fallbacks.get(name, 'ok')
    if status != expected:
        unexpected.append((name, expected, status))
    if status != 'ok':
        print('fallback', name, status, total)
    counts[status] += 1
    key = name.split(':')[0], 'ok' if status == 'ok' else 'fallback'
    count, peak = peaks.get(key, (0, (-1,)))
    peaks[key] = count + 1, max(peak, (total, name, status, *rest[:-1]))
print(counts)
print('family result count total id status graph raster output dimensions')
for key, (count, peak) in sorted(peaks.items()):
    print(*key, count, *peak)
if unexpected:
    raise ValueError(unexpected)
if counts != {'ok': 520, 'EmptyDiagram': 1, 'UnsupportedShape': 1}:
    raise ValueError('Changed PNG coverage, inspect fallback records')
