#!/usr/bin/env bash
# Interleaved A/B benchmark for a single scenario. Alternates baseline/PR each
# round so slow thermal drift cancels out. Collects BENCH_RESULT lines into
# ab_<scenario>.jsonl.
#
# Usage:
#   ab.sh <scenario> <pr_ref> <pr_label> <rounds> [extra --dart-define args...]
# e.g.
#   ab.sh polygons perf/quadratic-hole-points PR2211 3 \
#       --dart-define=PG_COUNT=30 --dart-define=PG_PTS=300 \
#       --dart-define=PG_HOLES=5 --dart-define=PG_HOLE_PTS=100
set -uo pipefail

SCEN="$1"; PR_REF="$2"; PR_LABEL="$3"; ROUNDS="${4:-3}"; shift 4
EXTRA=("$@")
BASE_REF="${BASE_REF:-f614459}"
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$APP_DIR/../flutter_map" && pwd)"
FLUTTER="${FLUTTER:-flutter}"
OUT="$APP_DIR/ab_${SCEN}.jsonl"
: > "$OUT"

ORIG_BRANCH="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)"
cleanup() { git -C "$REPO_DIR" checkout "$ORIG_BRANCH" >/dev/null 2>&1 || true; }
trap cleanup EXIT
echo "A/B scenario=$SCEN base=$BASE_REF pr=$PR_REF rounds=$ROUNDS extra=${EXTRA[*]:-none}"

run() {
  local ref="$1" lbl="$2"
  git -C "$REPO_DIR" checkout "$ref" >/dev/null 2>&1
  ( cd "$APP_DIR" && "$FLUTTER" pub get >/dev/null 2>&1 ) || true
  local log="/tmp/ab_${SCEN}_${lbl}.log"
  ( cd "$APP_DIR" && "$FLUTTER" run -d macos --profile \
      --dart-define=MODE=auto --dart-define=SCENARIO="$SCEN" \
      --dart-define=LABEL="$lbl" \
      --dart-define=WARMUP_MS=1500 --dart-define=MEASURE_MS=5000 \
      "${EXTRA[@]}" ) > "$log" 2>&1 || true
  (grep -a BENCH_RESULT "$log" | sed 's/^flutter: BENCH_RESULT //' >> "$OUT") || true
  echo "  round result ($lbl): $(grep -a BENCH_RESULT "$log" | tail -1 | sed 's/^flutter: BENCH_RESULT //')"
}

for r in $(seq 1 "$ROUNDS"); do
  echo "--- round $r/$ROUNDS ---"
  run "$BASE_REF" baseline
  run "$PR_REF" "$PR_LABEL"
done
echo "Wrote $OUT"
