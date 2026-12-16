import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { parseArgs, isDeepStrictEqual } from 'node:util';

const { values, positionals } = parseArgs({
  options: { labels: { type: 'boolean' }, extra: { type: 'boolean' }, smoke: { type: 'boolean' }, bin: { type: 'string' } },
  allowPositionals: true,
});
if (!values.smoke && positionals.length) throw new Error('Selections require --smoke');
const bin = values.bin ?? './zig-out/bin/pele';
process.env.TZ = 'UTC';
process.env.SOURCE_DATE_EPOCH = '1767225600';
Date.now = () => Date.UTC(2026, 0, 1);
const { render } = await import('pele');
const hash = text => createHash('sha256').update(text).digest('hex');
const dir = new URL('corpus/', import.meta.url);
const cases = [];
const baseline = [];
for (const file of readdirSync(dir).filter(name => name.endsWith('-docs.json')).sort()) {
  const family = file.replace(/-docs\.json$/, '');
  const sources = JSON.parse(readFileSync(new URL(file, dir), 'utf8'));
  for (const [i, source] of sources.entries()) {
    const expected = render(source);
    cases.push({ family, id: `${family}:${i}`, source, expected });
    baseline.push({ file, i, source: hash(source), svg: { ...expected, svg: hash(expected.svg) } });
  }
}
const digest = hash(JSON.stringify(baseline));
if (cases.length !== 522 || digest !== 'ff052322c862b2170a3a98bae15d82f1bccbb77c2ab5ba98c41862c4223c2070') {
  throw new Error(`Reference drift: ${cases.length} cases, SHA-256 ${digest}`);
}

const selected = new Set(positionals);
for (const id of selected) {
  if (!cases.some(test => test.id === id)) throw new Error(`Unknown case ${id}`);
}
if ([values.extra, values.smoke, values.labels].filter(Boolean).length > 1) throw new Error('Choose one suite');
const supplemental = [
  '---\ntitle: A longer title for grouped diagrams\n---\nflowchart LR\nsubgraph One\nA-->B\nend',
  'graph TD\nLoad:::work -->|ready| End\nclassDef work fill:#ffe,stroke:red\nstyle Load fill:#111,stroke-width:3px\nlinkStyle 0 stroke:green,color:navy',
  'flowchart TD\nA[Open] --> B[Close]\nclick B href "https://example.org/path"',
  'pie title Capacity\n"Available": 71\n"In use": 29',
  'sequenceDiagram\nUser->>Service: Fetch\nService-->>User: Result',
  'gantt\ndateFormat YYYY-MM-DD\nExample :2025-12-31, 3d',
];
let tests = cases;
let suite = 'full';
if (values.labels) {
  const { labels } = await import('./labels.mjs');
  suite = 'labels';
  tests = Object.entries(labels).map(([id, source]) => ({
    family: 'flowchart', id: `label:${id}`, source, expected: render(source),
  }));
} else if (values.extra) {
  suite = 'additional';
  tests = supplemental.map((source, i) => ({
    family: 'extra', id: `extra:${i}`, source, expected: render(source),
  }));
} else if (values.smoke) {
  suite = 'smoke';
  tests = cases.filter(({ id }) => selected.size ? selected.has(id) : id.endsWith(':0'));
}

function compare({ source, expected }) {
  const result = spawnSync(bin, [], { input: source, timeout: 10000, maxBuffer: 16 * 1024 * 1024 });
  if (result.error && !result.pid) throw result.error;
  if (result.error) return result.error.message;
  if (result.status !== 0) return `exit ${result.signal ?? result.status} ${result.stderr.toString().trim().slice(0, 160)}`;
  let actual;
  try {
    actual = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(result.stdout));
  } catch (error) {
    return `invalid output: ${error.message}`;
  }
  if (!actual || typeof actual !== 'object' || Array.isArray(actual)) return 'expected JSON object';
  const fields = new Set([...Object.keys(expected), ...Object.keys(actual)]);
  return [...fields].filter(key => !isDeepStrictEqual(expected[key], actual[key])).join(', ');
}

const report = new Map();
let failures = 0;
for (const test of tests) {
  const counts = report.get(test.family) ?? { total: 0, failed: 0 };
  report.set(test.family, counts);
  counts.total++;
  const difference = compare(test);
  if (difference) {
    console.error(`${test.id} failed: ${difference}`);
    counts.failed++;
    failures++;
  }
}
for (const [family, { total, failed }] of report) console.log(`${family}: ${failed}/${total} failed`);
console.log(`${suite}: ${failures}/${tests.length} failed`);
process.exitCode = failures ? 1 : 0;
