import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { parseArgs, isDeepStrictEqual } from 'node:util';

const { values, positionals } = parseArgs({
  options: { smoke: { type: 'boolean' }, bin: { type: 'string' } },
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
const tests = values.smoke
  ? cases.filter(({ id }) => selected.size ? selected.has(id) : id.endsWith(':0'))
  : cases;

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
console.log(`${values.smoke ? 'smoke' : 'full'}: ${failures}/${tests.length} failed`);
process.exitCode = failures ? 1 : 0;
