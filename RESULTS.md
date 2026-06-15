<!-- Generated from a real profile-mode run. Reproduce with ./run_matrix.sh + ab.sh, then: python3 summarise.py > RESULTS.md -->
# Real-world results

**Machine:** Apple M1 Pro (10 cores), macOS 26.5.1 · **Flutter** 3.44.2 (stable) · **build** `--profile` (AOT) · **display** 60 Hz
**Baseline:** `f614459` (the commit all three PR branches fork from) vs each PR branch.
**Method:** interleaved A/B (baseline/PR alternating each round) so thermal drift cancels; numbers below are the **median of 3 rounds**, 5 s measurement window each, real engine frame timings via `SchedulerBinding.addTimingsCallback`.

> **Read the `build avg` row.** These PRs remove CPU work from the per-frame
> *build/paint* phase; `raster avg` (GPU) is shown as an unchanged control.
> On a vsync-capped 60 Hz display, build-time head-room — not the FPS number —
> is what protects against jank on slower CPUs, 120 Hz panels, or heavier maps.

_Source: `ab_markers.jsonl`, `ab_polylines.jsonl`, `ab_polygons.jsonl` — median of interleaved A/B rounds._

## #2213 — 40000 markers (mostly culled), panning  (n=3 rounds)

| metric | baseline | PR | change |
|--------|---------:|---:|:------:|
| build avg (ms) | 5.881 | 4.48 | **−24%** (1.31× faster) |
| build p50 (ms) | 5.906 | 4.486 | **−24%** (1.32× faster) |
| build p95 (ms) | 6.509 | 5.259 | **−19%** (1.24× faster) |
| fps | 61.0 | 60.2 | -0.8 fps |
| jank frames | 0 | 0 | +0 |
| raster avg (ms) | 0.37 | 0.378 | ≈ (unaffected) |

## #2212 — 1000 polylines x 100 pts (all visible), panning  (n=3 rounds)

| metric | baseline | PR | change |
|--------|---------:|---:|:------:|
| build avg (ms) | 8.153 | 6.748 | **−17%** (1.21× faster) |
| build p50 (ms) | 8.186 | 6.77 | **−17%** (1.21× faster) |
| build p95 (ms) | 8.848 | 7.338 | **−17%** (1.21× faster) |
| fps | 16.8 | 17.6 | +0.8 fps |
| jank frames | 84 | 88 | +4 |
| raster avg (ms) | 59.929 | 59.275 | ≈ (unaffected) |

## #2211 — 25 polygons x 250pts + 4 holes, panning  (n=3 rounds)

| metric | baseline | PR | change |
|--------|---------:|---:|:------:|
| build avg (ms) | 10.234 | 4.303 | **−58%** (2.38× faster) |
| build p50 (ms) | 10.093 | 4.298 | **−57%** (2.35× faster) |
| build p95 (ms) | 10.878 | 4.624 | **−57%** (2.35× faster) |
| fps | 60.2 | 60.2 | +0.0 fps |
| jank frames | 0 | 0 | +0 |
| raster avg (ms) | 1.234 | 1.331 | ≈ (unaffected) |


## Notes per scenario

- **#2213 markers** — caching the zoom-independent projection cuts ~24% off the
  build phase (40k markers). The kernel micro-benchmark in the repo shows the
  same effect (full 43 ns → cached 36 ns per marker); at the layer level the
  win is larger because the cull/positioning loop also benefits.
- **#2212 polylines** — the bbox-culling cache removes a per-point scan. This
  scene is **raster-bound** (~60 ms GPU/frame painting 1000 visible polylines),
  so FPS stays ~17 fps regardless; the optimisation is real but lives in the
  build phase (−17%). The more polylines, the bigger the build-side win.
- **#2211 polygons** — the O(n²) hole-point fix. Only the **alternative
  renderer** (`useAltRendering: true`) calls `getOffsetsXY` with combined
  hole points, so the demo enables it. The repo's direct micro-benchmark shows
  the raw kernel going from **25,397 µs → 32 µs/call (~800×)**; at the layer
  level here it more than halves build time (−58%).
