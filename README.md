# pele-zig

Render Mermaid diagrams in native Zig. This experimental port targets [Pele](https://github.com/obsidianmd/pele) 1.13.0. It supports a subset of flowchart syntax and the basic info diagram. It has no qualified release.

## Render a flowchart

Use Zig 0.17.1. The library and executable have no JavaScript dependency.

```sh
zig build -Doptimize=ReleaseSafe
printf 'flowchart LR\nRead --> Draw\n' | zig-out/bin/pele --svg > flow.svg
printf 'flowchart LR\nRead --> Draw\n' | zig-out/bin/pele --png-dark > flow.png
```

Use `--png` for the light palette. The default output is JSON containing SVG and metadata. Check the exit status before using output. Unsupported diagrams can fail and an error can leave a partial stream.

## Integrate

Import the `pele` module. `render(scratch, source, writer)` writes SVG and returns metadata. Use a bounded allocator for graph work and a bounded writer for output. `renderPng(scratch, output, source, options)` returns PNG bytes that the caller frees with the output allocator. The output allocator also supplies temporary raster and compression storage. Both calls borrow UTF-8 input for the duration of the call.

The direct PNG prototype supports rectangular flowchart nodes and printable ASCII labels. It rejects unsupported glyphs and shapes. Complex layout and text, configuration, links and callbacks still need compatibility work. Keep the original source available.

## Verify

```sh
zig build test
npm ci --ignore-scripts
npm run smoke -- flowchart:4 flowchart:5 info:0
npm test
```

Node is used only for development. The [full differential suite](tests/README.md) deliberately fails until every case matches. It checks all 522 examples across 33 families against the pinned renderer.

See [LICENSE](LICENSE) for upstream credits. Distribute the [font license](src/raster-OFL.txt) with binaries containing the derived glyph atlas.
