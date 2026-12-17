# Pele SVG parity

Run from the repository root with Node 20+ and a built native executable.

```sh
npm ci
npm test
npm run smoke
npm test -- --extra
npm test -- --labels
npm run smoke -- flowchart:0 pie:1
npm test -- --bin ./path/to/pele
```

Full mode checks 522 cases. Smoke mode checks the first case in each of 33 families or exactly the supplied zero-based `family:index` IDs. The extra suite checks six new sources including a titled subgraph, link metadata and a clock-dependent Gantt chart. The opt-in labels probe checks flowchart nodes and edges with quotes, entities, emphasis, wrapping, Unicode and line breaks. All modes verify the entire reference digest first. Unknown IDs stop the run. Each failed case counts once, including unsupported diagrams. Any failure makes the command exit nonzero.

Each process receives one unchanged UTF-8 source on stdin through EOF. On success it must write one JSON object to stdout. The runner compares `type`, `mermaidType`, `width`, `height`, `links` and `svg` exactly, including SVG whitespace and link order. Extra fields fail. The child inherits `TZ=UTC` and `SOURCE_DATE_EPOCH=1767225600`. Native code that reads the clock must honor that epoch to match the reference `Date.now()` of 2026-01-01 00:00 UTC.

## Render options and rejection cases

```sh
mkdir -p zig-out/bin
zig build-exe --dep pele -Mroot=tests/options.zig -Mpele=src/root.zig -femit-bin=zig-out/bin/options
node tests/options.mjs
```

This separate suite calls the locked `pele@1.13.0` for each input. The test executable accepts JSON on stdin and exercises `renderWithOptions` directly. Successful cases compare every result field, including SVG bytes and the ordered calls to the text measurer with text, size and style. The callback depends on UTF-8 byte count, size and style. The suite covers presentation options, flowchart `useMaxWidth` front matter, host overrides, and both sides of UTF-16 and edge limits.

Rejected cases compare the exact message, diagram types, line, UTF-16 column and source snippet alongside Pele's `unsupported-diagram`, `syntax`, `semantic` and `limit` categories. The adapter groups `InvalidDiagram` and `UnsupportedSyntax` under syntax. Allocation failures, writer errors, timeouts and crashes always fail the comparison. Resolver cases compare icon and math calls in order, repeated and missing values, SVG and HTML, invalid dimensions and per-size caching. The suite exercises selected parser failures. It does not cover every parser branch.

## Provenance

`corpus/` contains the unmodified `tests/corpus/*-docs.json` arrays and root MIT [license](corpus/LICENSE) from [what1f/pele](https://github.com/what1f/pele/tree/bb8937b55c1c48fb14b88cfc51284dd145e0e530/tests/corpus). To reproduce the snapshot, run these commands in the upstream clone with an empty `snapshot/` directory.

```sh
ref=bb8937b55c1c48fb14b88cfc51284dd145e0e530
git show "$ref:LICENSE" > snapshot/LICENSE
git archive "$ref:tests/corpus" '*-docs.json' | tar -x -C snapshot
```

The pinned SHA-256 covers `JSON.stringify` of the original `first.ndjson` rows projected to `{file, i, source, svg}` in that order. `source` and the nested `svg.svg` are SHA-256 hex digests of UTF-8 strings. The runner reconstructs the rows in filename and array order with npm `pele@1.13.0`. Native comparisons use the full live results.
