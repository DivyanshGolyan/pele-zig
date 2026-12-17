# Native PNG probe

Run from the checkout root with Zig 0.17.1 and Python 3.9 or later.

```sh
mkdir -p .zig-cache
zig build-exe -j1 -O ReleaseFast --dep pele -Mroot=tests/bench.zig -O ReleaseFast -Mpele=src/root.zig -femit-bin=.zig-cache/bench
python3 tests/bench.py
```

Measured `f399aaf42ed37145ace7389b866b03f446fb99c0` on a 10-core Apple M1 Pro, 16 GiB RAM, macOS 26.7.3. The host was shared with builds and tests. One-minute load was 11.12. Treat tails as noisy. These results describe one native process rendering serially with default light 800 × 400 bounds. They do not predict embedded performance.

## Warm latency

| Diagram | Pixels | Median ms | p95 ms | Min–max ms | Range of run medians ms |
|---|---|---:|---:|---:|---:|
| Chain | 800 × 152 | 0.881 | 1.213 | 0.856–1.914 | 0.873–0.899 |
| Branch | 349 × 400 | 0.840 | 1.099 | 0.802–1.959 | 0.830–0.860 |

Six processes alternate diagram order. Each diagram gets one metered reference render, five warmups and 31 timed calls per process. The table pools 186 samples per diagram with nearest-rank p95. Both diagrams rendered successfully throughout. The awake clock brackets only `pele.renderPng` with the normal process allocator, including parsing, layout, rasterization, compression and scratch cleanup. Input framing, process launch, result comparison, caller free and I/O are outside the timer. Each result must match the reference bytes. Python checks chunk CRCs, inflates scanlines and checks palette indices and nonblank content. This does not establish visual parity. A separate one-second macOS `sample` profile of repeated chain renders found 329 of 798 samples under `Compress.drain` through `raster.zig:146` alone.

## Simultaneously live requested bytes

| Case | Graph arena | Raster and compression | PNG | Total |
|---|---:|---:|---:|---:|
| Chain | 2,868 | 431,816 | 6,149 | 440,833 |
| Branch | 2,868 | 486,560 | 4,963 | 494,391 |
| 200-edge chain, TextTooSmall | 294,442 | 0 | 0 | 294,442 |
| Largest success, flowchart:82 | 3,168 | 876,560 | 7,390 | 887,118 |
| Largest corpus fallback, flowchart:2 | 1,224 | 256,320 | 0 | 257,544 |

Two forwarding allocators update a shared snapshot on successful allocation, resize, remap and free. The snapshot records both channels when their sum sets a new high. At this revision `raster.png` allocates the final PNG last while the canvas, window and compression buffer are live. The probe checks that pointer at peak and subtracts the returned length from the image channel. Revisit this split if the encoder changes allocation order. Both channels must return to zero after caller cleanup or failure. Counts exclude stack (including compressor state), input, harness, allocator rounding, internal remap copies and retained pages. They cannot establish a process RSS or total RAM budget.

One pass over 522 fixtures yielded 15 successes and 99 fallbacks in flowchart. All 408 fixtures in the other 32 families fell back at zero requested bytes. The script prints each family separately. Errors totaled 489 UnsupportedSyntax, 17 UnsupportedShape and one UnsupportedText. Fallback means a native error. No alternate renderer ran. The separate stress case reached layout but failed the text scale check before canvas allocation.

## Growable PNG destination

Measured again on the same host with Zig 0.17.1 ReleaseFast. Compared the encoder at `cc57b64` with a growable buffer that includes the PNG header and trailer. Six alternating runs per version used the 522 fixtures plus chain and branch. All statuses and successful PNG bytes matched across runs. The corpus had 17 successful PNGs and 505 fallbacks on both sides. The two extra examples both succeeded.

| Peak requested heap in bytes | Fixed | Growing |
| --- | ---: | ---: |
| Chain | 440,863 | 196,459 |
| Branch | 494,421 | 214,707 |
| Largest successful corpus render | 887,268 | 348,393 |

Each median equaled its minimum and maximum. Removing a 541,024-byte fixed compression allocation on the largest success accounts for most of that change. The current probe reports peak live requests, splitting out the final PNG length for comparison. The remainder includes unused output capacity, temporary growth and any overlap. These totals exclude the stack, RSS, terminal memory and transport. The comparison does not establish a speedup.

## SVG scratch across the reference corpus

After building the probe above, run `python3 tests/graph.py` with Python 3.10 or later. Each row gives the fixture name, input bytes, peak simultaneous bytes requested from the scratch allocator and serialized SVG length. A discarding writer counts output without retaining the SVG. The runner fixes the Gantt clock to match the differential suite, releases returned metadata and checks that no requested bytes remain live before processing the next input. Any failed conversion stops the run. Use the differential suite to check output correctness separately.

This measures requested allocations including arena capacity and retained links. It excludes input, stack, allocator overhead, the writer and all raster work. A peak below a threshold does not guarantee that a fixed buffer of that size will suffice, since alignment, fragmentation and resize behavior can differ.

## Unified PNG renderer at `a5e5fee`

Run the build command above, followed by `python3 tests/graph.py`. Run `python3 tests/bench.py` once per argument from `light`, `dark`, `expanded` and `expanded-dark`. The inline ceiling is 800 × 400. Expanded uses 1600 × 800. Each run checks the same two explicit fallbacks, decodes the indexed PNGs and reports the largest simultaneous allocation per family. The renderer releases graph storage before rasterizing the in-memory SVG, so a graph column of zero at peak can mean the image stage set the peak after graph release. Use the separate graph probe for graph peaks.

On the shared Apple M1 Pro host with Zig 0.17.1 ReleaseFast, all 522 SVGs rendered. Peak requested scratch across those inputs had a median of 7,878 bytes, nearest-rank p95 of 41,920 bytes and maximum of 124,976 bytes. 478 inputs used at most 32 KiB each. The synthetic 200-edge chain requested 287,222 graph bytes after allocating styles lazily and packing adjacency lists. It used 708,162 before the change at `998034c`. The chain falls back inline because text is subpixel. The expanded image is only five pixels tall and not useful for reading.

| Mode | Successful previews | Largest simultaneous requested bytes | Chain p95 ms | Branch p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Inline light | 520 | 425,374 | 2.09 | 1.72 |
| Inline dark | 520 | 425,398 | 2.10 | 1.75 |
| Expanded light | 520 | 1,417,942 | 7.10 | 6.20 |
| Expanded dark | 520 | 1,417,914 | 7.46 | 6.88 |

Chain and branch here are the two small examples in the timed loop, with 186 measured samples per example per mode. Neither the full corpus nor the 200-edge stress case is included in those timings. The peak column covers successful conversions across the full corpus. The external-image flowchart and settings-only Gantt diagram return `UnsupportedShape` and `EmptyDiagram` respectively. Tests do not measure terminal residency, frame latency, cancellation, the process stack or overall RSS.

### Compare native outputs

Use Python 3.10 or later. Run `python3 tests/png.py > previews.json` on a reference host, then `python3 tests/png.py --reference previews.json` on the other host after copying the manifest. `--bin` selects another executable. This compares exact light and dark PNG digests and both fallback reasons. It checks repeatability, not visual fidelity.

At `a5e5fee`, ReleaseSafe standalone executables on Apple Silicon macOS and in an offline Linux arm64 container matched all SVGs and metadata. The container ran both arm64 and emulated x86-64 statically linked musl binaries. All 520 inline PNG byte streams per theme and both fallback results matched across the three builds. Checks of packaged Rui on native Linux hardware remain separate.

## Rui direct-color PNG probe

Build the probe above. On a Rui compute host prefix the build command with `~/bin/rui-compute run --`. From the checkout root, set `example` to a file containing raw Mermaid source. Omit `--example "$example"` to run only the built-in inputs.

```sh
status=0
for mode in light expanded dark expanded-dark; do
    python3 tests/bench.py "$mode" --rui --example "$example" --details > "$mode.log" || status=1
done
test "$status" = 0
```

`--rui` selects monospace text and the direct-color roles and series from Rui `2bda2f4` (`src/diagram_feed.zig` and `src/theme.zig`). Rui passes explicit colors and leaves the base theme at its default in both modes. The probe checks the first palette entry against Rui's ground color. It uses the inline and expanded ceilings, fixes the Gantt clock at 2026-01-01 UTC and calls `renderPng` directly. This excludes cache hits, terminal transport, viewer layout and indexed terminal color selection.

The six timing processes also cover `sequence:1`, `gantt:0` and `pie:0` with `--rui`. `--details` prints each run's 31 samples in nanoseconds and all 522 corpus records in the same column order as the timed rows, without timing columns. Total is the maximum simultaneous requested bytes across both allocators. The output column is final PNG length and raster is peak image bytes less that length. Neither column measures an independent peak.

At `9889aa5` the Rui modes have one additional fallback. `swimlane:12` returns `UnsupportedSyntax` because the monospace decision label `Can support solve it?` exceeds the 200-pixel node text limit. The same fixture succeeds with default metrics. The probe still expects 520 successful PNGs. It reports unexpected statuses after printing the full corpus summary and exits with a failure on this pre-fix revision.

At `ddc0343` all four modes produced 520 PNGs, including all 13 swimlane examples. The two fallbacks were `flowchart:69` (external image) and `gantt:6` (empty diagram). Default SVG and PNG comparisons were unchanged.

| Mode | Corpus peak requested bytes | Peak case | Example median / p95 ms |
| --- | ---: | --- | ---: |
| Inline light | 414,430 | c4:3 | 2.33 / 2.47 |
| Inline dark | 414,453 | c4:3 | 2.35 / 2.45 |
| Expanded light | 1,398,751 | ishikawa:0 | 7.92 / 8.21 |
| Expanded dark | 1,398,778 | ishikawa:0 | 8.00 / 8.33 |

The example was a four-input, three-output flowchart with a shared center. Each row uses 186 warm conversions across six processes on a shared M1 Pro (Zig 0.17.1 ReleaseFast). These peaks exclude allocator overhead, stack, process footprint and terminal memory. Timings describe that example, not tail latency across the corpus.

## Bounded native qualification

Build the probe as above. On macOS or Linux run each variant from the checkout root.

```sh
for mode in light dark expanded expanded-dark; do
    python3 tests/bench.py --rui --qualify "$mode" > ".zig-cache/$mode.tsv" || exit 1
done
```

The whitespace-separated output has a header. Each run starts a new process per mode (`Q` for normal, `C` for a synthetic cancellation deadline). Five runs alternate fixture order. Each process handles all 522 fixtures and eight generated stress inputs serially. The awake timer covers `renderPng` through return, including the instrumented allocator. It excludes PNG validation, I/O, caller cleanup and process startup. For warm latency, omit the first job of each process and calculate nearest-rank p95 over successful corpus jobs. Stress names have no colon. Report failures separately. The driver checks corpus statuses, PNG structure and repeated output hashes.

Both channels use the page allocator. The graph cap is 512 KiB and the image cap is 4 MiB. `peak` measures simultaneous requested bytes. `graph` and `image` are independent highs and may occur at different times. The image channel includes the SVG writer, paint buffers and PNG. Every job must return to zero after cleanup. Child `ru_maxrss` on stderr includes process baseline and probe buffers (bytes on macOS, KiB on Linux). This does not measure Rui's incremental RSS.

`gap_ns` records the longest interval between entry, allocator capacity checks, paint callbacks and return. In C mode the allocator denies requests and the paint callback signals `Canceled` from 1 ms onward. `OutOfMemory` can mean cancellation or a cap. A job may finish before the deadline or complete without another check. Use `max(0, elapsed_ns - 1000000)` for time past the deadline through renderer return. Neither metric includes worker scheduling or Rui's stale-result handling.
