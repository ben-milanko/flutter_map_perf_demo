# flutter_map perf demo

A **minimum reproducible benchmark app** that proves the real-world performance
gains of three `flutter_map` optimisation PRs by measuring **actually-rendered
frame timings** (not a `flutter test` micro-benchmark).

| Scenario  | PR | What it exercises | Optimisation |
|-----------|----|-------------------|--------------|
| `markers`   | [#2213](https://github.com/fleaflet/flutter_map/pull/2213) | 10k markers, mostly culled, panning | cache zoom-independent marker projection |
| `polylines` | [#2212](https://github.com/fleaflet/flutter_map/pull/2212) | 600 polylines × 60 pts, all visible, panning | cache projected bbox for culling |
| `polygons`  | [#2211](https://github.com/fleaflet/flutter_map/pull/2211) | 200 polygons with holes, panning | avoid O(n²) hole-point iteration |

The geometry (seeds, counts, spreads, zooms) is identical to
`flutter_map/benchmark/feature_layer_benchmark_test.dart`, so the numbers line
up with the PR descriptions — but here they come from a **real running app**.

## Before / after videos

Each clip records the un-optimised and optimised layer **separately** (so each
runs at its own real frame rate), then stitches them side-by-side. The overlay
shows the live per-frame build time and FPS. Captured in profile mode on an
M1 Pro (120 Hz). Click a poster to play the `.mp4`.

### PR #2211 — polygons with holes (alt renderer)
[![polygons before/after](media/polygons_poster.png)](media/polygons_before_after.mp4)
**19.8 ms → 8.2 ms** build · **38 → 99 fps**

### PR #2213 — markers (mostly culled)
[![markers before/after](media/markers_poster.png)](media/markers_before_after.mp4)
**22.5 ms → 15.9 ms** build · **36 → 56 fps**

### PR #2212 — polylines (all visible)
[![polylines before/after](media/polylines_poster.png)](media/polylines_before_after.mp4)
**9.7 ms → 8.7 ms** build · 7 → 7 fps — this scene is GPU/raster-bound, so the
optimisation shows as a smaller **build time**, not higher FPS (see notes).

> Regenerate with `./batch_record.sh` (needs Screen Recording permission).

## Why this is a fair "real world" test

* **Profile mode.** Run in `--profile`, so you measure AOT-compiled code, the
  real raster pipeline, and real GC — not debug/JIT overhead.
* **Real frame timings.** It hooks `SchedulerBinding.addTimingsCallback` and
  reports the engine's own `buildDuration` and `rasterDuration` per frame.
  The CPU work these PRs remove lives in **build time**, so that's the headline
  metric. (On a 60 Hz display FPS is vsync-capped; build-time head-room is what
  protects you from jank under heavier load, smaller frame budgets / 120 Hz, or
  weaker mobile CPUs.)
* **Caches are exercised correctly.** The map subtree is a *stable widget
  instance* and the camera is driven only through `MapController.move`. A naive
  app that rebuilds the layer every frame would invalidate the very caches the
  PRs add (`didUpdateWidget` → re-project) and measure no gain. This app avoids
  that trap — see `_BenchHomeState._mapWidget`.

## Setup

This app uses a `path:` dependency on a local `flutter_map` checkout (so the
A/B runners can switch the library between the PR branches). Clone it **next to**
a `flutter_map` checkout:

```bash
git clone https://github.com/fleaflet/flutter_map.git
git clone https://github.com/ben-milanko/flutter_map_perf_demo.git
cd flutter_map_perf_demo && flutter pub get
```

Your layout should be `…/flutter_map` and `…/flutter_map_perf_demo` as siblings.

## Run it

Interactive (live HUD, switch scenarios by hand):

```bash
flutter run -d macos --profile        # or -d <your-device-id>
```

Headless auto-run of one scenario (prints `BENCH_RESULT {json}` then exits):

```bash
flutter run -d macos --profile \
  --dart-define=MODE=auto \
  --dart-define=SCENARIO=markers \
  --dart-define=LABEL=baseline
```

`--dart-define` knobs: `MODE` (`interactive`|`auto`), `SCENARIO`
(`all`|`markers`|`polylines`|`polygons`), `LABEL`, `WARMUP_MS`, `MEASURE_MS`.

## Baseline + PR in ONE binary (`lib/compare.dart`)

`flutter run` links one library version, so the table above is produced by
swapping branches in a sibling `flutter_map` checkout. To compare **without**
any of that, the repo also vendors two *renamed* copies of flutter_map under
`packages/` — `flutter_map_baseline` (commit `f614459`) and `flutter_map_pr`
(baseline + all three PRs) — so a single binary can link both at once:

```bash
# self-contained — no sibling checkout needed:
flutter run -d macos --profile -t lib/compare.dart
```

Interactive buttons flip between **Both / Baseline only / PR only** instantly,
on identical data, with no rebuild. For clean per-side numbers, `MODE=auto`
measures a baseline-only window then a PR-only window (one variant on screen at
a time), interleaved across rounds:

```bash
flutter run -d macos --profile -t lib/compare.dart \
  --dart-define=MODE=auto --dart-define=SCENARIO=polygons --dart-define=PG_ALT=true
```

This cross-validates the branch-switching numbers (polygons: baseline ≈10.6 ms →
PR ≈4.5 ms, matching §Results).

> **Honest limitation.** One Flutter app = one UI thread = one frame, so when
> both panels are visible they *share* the frame budget — you can't see one
> smooth and one janky simultaneously. The before/after videos work around this
> by recording each side separately. The `compare` app vendors copies generated
> by `make_packages.sh`; re-run it to refresh them from new commits.

## Reproduce the before/after table

Both runners check out git refs *in the path-depended `../flutter_map` repo*
(so only the library changes, never the app) and restore your branch on exit.
Baseline is `f614459` — the commit all three PR branches fork from — **not** the
local `master` branch, which is stale (predates the `package:logger` removal)
and no longer compiles.

Make the PR branches available in your `flutter_map` checkout first, e.g.
`gh pr checkout 2213` (and `2212`, `2211`), or fetch them from the fork. The
baseline commit `f614459` is already in `fleaflet/flutter_map` history.

**`ab.sh` (rigorous, recommended).** Interleaves baseline/PR for one scenario,
alternating each round, so slow thermal drift cancels out. This is how
[RESULTS.md](RESULTS.md) was produced:

```bash
export FLUTTER=/path/to/flutter
./ab.sh markers   perf/marker-projection-cache PR2213 3 --dart-define=MARKER_COUNT=40000
./ab.sh polylines perf/polyline-culling-bbox   PR2212 3 --dart-define=PL_COUNT=1000 --dart-define=PL_PTS=100
./ab.sh polygons  perf/quadratic-hole-points   PR2211 3 \
    --dart-define=PG_COUNT=25 --dart-define=PG_PTS=250 \
    --dart-define=PG_HOLES=4 --dart-define=PG_HOLE_PTS=80 --dart-define=PG_ALT=true
python3 summarise.py            # median-of-rounds before/after table
```

**`run_matrix.sh` (quick).** One launch per ref, all scenarios. Convenient but
its cross-launch comparison is sensitive to thermal drift — prefer `ab.sh` for
the headline numbers.

```bash
FLUTTER=/path/to/flutter ./run_matrix.sh macos
```

> **Polygon caveat (#2211).** The O(n²) hole-point path is only reached through
> the alternative renderer, so the polygon scenario sets `useAltRendering: true`
> (`PG_ALT=true`). With the default renderer each ring is projected separately
> and the quadratic blow-up never occurs.

## Results

See [RESULTS.md](RESULTS.md), generated from a real run on this machine.
