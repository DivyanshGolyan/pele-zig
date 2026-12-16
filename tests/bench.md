# Native PNG probe

Run from the checkout root with Zig 0.17.1 and Python 3.9 or later.

```sh
mkdir -p .zig-cache
zig build-exe -O ReleaseFast --dep pele -Mroot=tests/bench.zig -O ReleaseFast -Mpele=src/root.zig -femit-bin=.zig-cache/bench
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
