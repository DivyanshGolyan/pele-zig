import { spawnSync } from 'node:child_process';
import { isDeepStrictEqual } from 'node:util';
import { render, PeleError } from 'pele';

const cases = [];
function add(name, source, options = {}) {
  cases.push({ name, source, options });
}

for (const [name, source] of Object.entries({
  unicodeEnd: '%% comment\ngraph TD\n  A[味🍎] -->  \n',
  empty: '', comment: '%% only a comment', unknown: 'noDiagram\nA',
  info: 'info something', direction: 'flowchart ZZ\nA --> B',
  dangling: 'graph TD\nA -->', label: 'graph LR\nA[open',
  subgraph: 'graph LR\nsubgraph X\nA --> B',
  pie: 'pie\n"bad": apples', packet: 'packet-beta\n3-1: "Backwards"',
  packetGap: 'packet\n1: "gap"', packetZero: 'packet\n+0: "zero"',
  gitBranch: 'gitGraph\nbranch main', gitMerge: 'gitGraph\nmerge missing',
  gitPick: 'gitGraph\ncherry-pick id: "missing"',
  sequence: 'sequenceDiagram\nAlice->>Bob', class: 'classDiagram\nclass A {',
  git: 'gitGraph\ncheckout missing', er: 'erDiagram\nA ||--o{',
  state: 'stateDiagram-v2\nstate Foo {',
  sankey: 'sankey-beta\nA,B',
})) add(`reject/${name}`, source);

add('accepted/non-numeric journey score', 'journey\nBroken: bad: A');
const flow = 'flowchart LR\nA[Hello] --> B[World]';
const unicode = 'graph TD\nA[味🍎]';
for (const delta of [-1, 0]) {
  add(`source/${delta}`, unicode, { limit: unicode.length + delta });
  add(`output/${delta}`, unicode, { outputLimit: render(unicode).svg.length + delta });
  add(`edges/${delta}`, 'graph TD\nA & B --> C & D', { maxEdges: 4 + delta });
  add(`agents/${delta}`, 'agentflow-beta TB\nstart --> process --> finish', { maxEdges: 2 + delta });
}
for (const [name, source] of Object.entries({
  repeated: 'graph TD\nA[Hello] -->|to| B[Hello]', flow, info: 'info', unicode, styled: 'graph LR\nA["`**Bold** and *italic*`"] --> B',
  pie: 'pie title Fruit\n"Apple": 3\n"Orange": 2',
  sequence: 'sequenceDiagram\nA->>B: Hello',
})) {
  add(`measure/${name}`, source, { measure: true });
  add(`fonts/${name}`, source, { responsive: false, fontFamily: 'New Font, Arial', fontFamilyMono: 'Courier New' });
}
for (const fontFamily of ['bad;css', '"A B", serif', 'A,,B', '.leading', 'A.B', '3font', '日本語']) {
  add(`family/${fontFamily}`, 'info', { fontFamily });
}
const fixed = `---\nconfig:\n  flowchart:\n    useMaxWidth: false\n---\n${flow}`;
add('config/fixed', fixed);
add('config/override', fixed, { responsive: true });
add('config/other', fixed.replace('flowchart:', 'sequence:'));
add('config/multiple', fixed.replace('  flowchart:', '  sequence:\n    useMaxWidth: true\n  flowchart:'));
add('config/enabled', fixed.replace('false', 'true'));
add('config/disabled', fixed.replace('false', 'true'), { responsive: false });
add('config/title', fixed.replace('config:', 'title: Diagram\nconfig:'));
add('config/packet', '---\nconfig:\n  packet:\n    showBits: false\n    bitsPerRow: 8\n---\npacket\n0-11: "Field"');
add('config/comment', '%% host comment\ninfo');

for (const [name, body] of Object.entries({
  asset: 'A@{ icon: "cloud", form: "circle", label: "Cloud" }',
  assetMissing: 'A@{ icon: "miss" }',
  inline: 'A["fa:fa-star Hello"]',
  repeated: 'A["fa:fa-star"] --> B["fa:fa-star"]',
  missingIcon: 'A["fa:fa-miss Hi"]',
  math: 'A["$$x$$"]',
  html: 'A["pre $$html$$ post"]',
  mathCache: 'A["$$x$$ + $$x$$"]',
  missingMath: 'A["$$missing$$"]',
  invalidMath: 'A["$$invalid$$"]',
  sizes: 'A["$$x$$"] -->|$$x$$| B',
})) add(`resolve/${name}`, `flowchart LR\n${body}`, { resolve: true });

function expectedResult(source, { measure, resolve, ...options }) {
  const calls = [];
  if (resolve) {
    options.icons = text => {
      calls.push({ kind: 'icon', text, size: 0, style: 0 });
      return text.endsWith('miss') ? null : '<path/>';
    };
    options.math = (text, size) => {
      calls.push({ kind: 'math', text, size, style: 0 });
      if (text === 'missing') return null;
      const content = text === 'html' ? { html: '<b>x</b>' } : { svg: '<g/>' };
      return { ...content, width: text === 'invalid' ? NaN : 32, height: 28 };
    };
  }
  if (measure) options.measurer = {
    width(text, size, style) {
      calls.push({ kind: 'width', text, size, style });
      return Buffer.byteLength(text) * size / 2 + style;
    },
  };
  try {
    const result = render(source, options);
    return { ...result, calls };
  } catch (err) {
    if (!(err instanceof PeleError)) throw err;
    const { message, code, type, mermaidType, line, column, snippet } = err;
    return { failure: code, detail: { message, code, type, mermaidType, line, column, snippet } };
  }
}

const errorCodes = new Map([
  ['InvalidDiagram', 'syntax'], ['UnsupportedSyntax', 'syntax'],
  ['UnsupportedDiagram', 'unsupported-diagram'], ['SemanticError', 'semantic'],
  ['LimitExceeded', 'limit'],
]);
let failed = 0;
for (const { name, source, options } of cases) {
  const expected = expectedResult(source, options);
  const run = spawnSync(process.argv[2] ?? './zig-out/bin/options', [], {
    input: JSON.stringify({ source, ...options }), encoding: 'utf8', timeout: 5000,
  });
  if (run.error) throw run.error;
  if (run.status !== 0) throw new Error(`${name}: ${run.signal} ${run.stderr}`);
  const actual = JSON.parse(run.stdout);
  if (name.startsWith('reject/') && !expected.failure) throw new Error(`Oracle accepted ${name}`);
  if (expected.failure && actual.failure) {
    if (errorCodes.get(actual.failure) === expected.failure && isDeepStrictEqual(actual.detail, expected.detail)) continue;
    console.error('expected', expected.detail, 'actual', actual.detail);
  } else if (isDeepStrictEqual(actual, expected)) continue;
  failed++;
  console.error(name, expected.failure ?? 'render', actual.failure ?? 'render');
  if (!isDeepStrictEqual(expected.calls, actual.calls)) console.error('expected', expected.calls, 'actual', actual.calls);
  if (actual.svg && expected.svg && actual.svg !== expected.svg) {
    let i = 0;
    while (i < expected.svg.length && actual.svg[i] === expected.svg[i]) i++;
    console.error('expected', expected.svg.slice(i, i + 80), 'actual', actual.svg.slice(i, i + 80));
  }
}
console.log(`${cases.length - failed}/${cases.length} options and rejection cases passed`);
if (failed) process.exitCode = 1;
