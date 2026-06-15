#!/usr/bin/env bash
# Runs the benchmark app in PROFILE mode against master (baseline) and each
# optimisation branch, capturing one BENCH_RESULT json line per scenario.
#
# It checks out branches *in the flutter_map repo this app path-depends on*,
# so the app code stays identical across runs and only the library changes.
#
# Usage:  ./run_matrix.sh [device]
#   device defaults to "macos". Use a real device id for mobile numbers.
set -euo pipefail

DEVICE="${1:-macos}"
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$APP_DIR/../flutter_map" && pwd)"
FLUTTER="${FLUTTER:-flutter}"
OUT="$APP_DIR/results.jsonl"

# git-ref  ->  human label
# Baseline is the common pre-optimisation commit all three PR branches fork
# from (NOT the stale local `master`, which predates the logger removal and no
# longer compiles). Each PR branch == this baseline + its single optimisation.
BRANCHES=(
  "f614459|baseline"
  "perf/marker-projection-cache|PR2213-markers"
  "perf/polyline-culling-bbox|PR2212-polylines"
  "perf/quadratic-hole-points|PR2211-polygons"
)

ORIG_BRANCH="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)"
echo "repo=$REPO_DIR  orig branch=$ORIG_BRANCH  device=$DEVICE"
: > "$OUT"

cleanup() { git -C "$REPO_DIR" checkout "$ORIG_BRANCH" >/dev/null 2>&1 || true; }
trap cleanup EXIT

for entry in "${BRANCHES[@]}"; do
  branch="${entry%%|*}"
  label="${entry##*|}"
  echo "=== $label ($branch) ==="
  git -C "$REPO_DIR" checkout "$branch" >/dev/null 2>&1
  # The library's own deps can differ between refs, so re-resolve for the app.
  ( cd "$APP_DIR" && "$FLUTTER" pub get >/dev/null 2>&1 ) || true
  log="/tmp/bench_${label}.log"
  ( cd "$APP_DIR" && "$FLUTTER" run -d "$DEVICE" --profile \
      --dart-define=MODE=auto \
      --dart-define=LABEL="$label" \
      --dart-define=SCENARIO=all \
      --dart-define=WARMUP_MS=1500 \
      --dart-define=MEASURE_MS=6000 ) > "$log" 2>&1 || true
  (grep -a "BENCH_RESULT" "$log" | sed 's/^flutter: BENCH_RESULT //' >> "$OUT") || true
  echo "  -> $(grep -ac BENCH_RESULT "$log" || true) results captured"
done

echo
echo "All results written to $OUT"
