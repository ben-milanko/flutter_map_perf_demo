#!/usr/bin/env bash
# Records a fullscreen demo clip of one variant (baseline|pr) of one scenario.
#   record_demo.sh <scenario> <variant> <seconds> <out.mp4> [extra --dart-define...]
# Requires Screen Recording permission for the controlling terminal.
set -uo pipefail
SCEN="$1"; VARIANT="$2"; SECS="$3"; OUT="$4"; shift 4
EXTRA=("$@")
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
FLUTTER="${FLUTTER:-flutter}"
LOG="/tmp/demo_${SCEN}_${VARIANT}.log"

echo "[rec] launching $SCEN/$VARIANT fullscreen"
( cd "$APP_DIR" && DEMO_FULLSCREEN=1 "$FLUTTER" run -d macos --profile \
    -t lib/compare.dart \
    --dart-define=MODE=demo --dart-define=SCENARIO="$SCEN" \
    --dart-define=VARIANT="$VARIANT" "${EXTRA[@]}" ) > "$LOG" 2>&1 &
RUNPID=$!

# Wait for the app to come up.
for _ in $(seq 1 120); do
  grep -q "Dart VM Service" "$LOG" 2>/dev/null && break
  sleep 1
done
# Let fullscreen settle + caches warm.
sleep 6

echo "[rec] capturing ${SECS}s -> $OUT"
ffmpeg -hide_banner -loglevel error \
  -f avfoundation -capture_cursor 0 -framerate 30 -i "1" \
  -t "$SECS" -vf "scale=1600:-2,format=yuv420p" \
  -c:v libx264 -preset veryfast -crf 22 -movflags +faststart -y "$OUT"

echo "[rec] stopping app"
# Quit the flutter run (and the app) cleanly.
kill "$RUNPID" 2>/dev/null
pkill -f "flutter_map_perf_demo" 2>/dev/null
pkill -f "compare.dart" 2>/dev/null
sleep 1
ls -la "$OUT" 2>/dev/null && echo "[rec] done: $(stat -f%z "$OUT") bytes"
