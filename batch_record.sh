#!/usr/bin/env bash
# Records baseline + PR demo clips for every scenario and composes a
# side-by-side BEFORE|AFTER video per PR into media/. Each side is recorded
# separately, so each runs at its OWN real frame rate (working around Flutter's
# single-frame limit), then stitched with ffmpeg hstack.
set -uo pipefail
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
FLUTTER="${FLUTTER:-flutter}"
MEDIA="$APP_DIR/media"
SECS="${SECS:-7}"
mkdir -p "$MEDIA"
export FLUTTER

# scenario | extra dart-defines (same for both variants)
SCENARIOS=(
  "markers|--dart-define=MARKER_COUNT=200000 --dart-define=MARKER_SPREAD_MILLI=600"
  "polylines|--dart-define=PL_COUNT=1500 --dart-define=PL_PTS=80"
  "polygons|--dart-define=PG_COUNT=30 --dart-define=PG_PTS=300 --dart-define=PG_HOLES=5 --dart-define=PG_HOLE_PTS=100 --dart-define=PG_ALT=true"
)

for entry in "${SCENARIOS[@]}"; do
  scen="${entry%%|*}"; defines="${entry##*|}"
  echo "=========== $scen ==========="
  ./record_demo.sh "$scen" baseline "$SECS" "/tmp/${scen}_baseline.mp4" $defines
  ./record_demo.sh "$scen" pr       "$SECS" "/tmp/${scen}_pr.mp4"       $defines
  echo "[compose] $scen side-by-side"
  ffmpeg -hide_banner -loglevel error \
    -i "/tmp/${scen}_baseline.mp4" -i "/tmp/${scen}_pr.mp4" \
    -filter_complex "[0:v][1:v]hstack=inputs=2,scale=2200:-2:flags=lanczos" \
    -c:v libx264 -preset slow -crf 23 -movflags +faststart \
    -y "$MEDIA/${scen}_before_after.mp4"
  echo "[compose] -> $MEDIA/${scen}_before_after.mp4 "\
       "($(stat -f%z "$MEDIA/${scen}_before_after.mp4" 2>/dev/null) bytes)"
done
echo "ALL VIDEOS DONE"
ls -la "$MEDIA"
