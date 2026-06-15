#!/usr/bin/env bash
# (Re)generates the two vendored, renamed flutter_map copies under packages/:
#   flutter_map_baseline = flutter_map @ BASE_REF (pre-PR)
#   flutter_map_pr       = baseline + the three PRs' changed lib files
# Needs a flutter_map git checkout (default: ../flutter_map) that contains the
# baseline commit and the three PR branches.
set -euo pipefail
SRC="${SRC:-$(cd "$(dirname "$0")/../flutter_map" && pwd)}"
DST="$(cd "$(dirname "$0")" && pwd)/packages"
BASE_REF="${BASE_REF:-f614459}"
MARKER_BRANCH="${MARKER_BRANCH:-perf/marker-projection-cache}"
POLYLINE_BRANCH="${POLYLINE_BRANCH:-perf/polyline-culling-bbox}"
POLYGON_BRANCH="${POLYGON_BRANCH:-perf/quadratic-hole-points}"

echo "src=$SRC base=$BASE_REF"
rm -rf "$DST"; mkdir -p "$DST/flutter_map_baseline" "$DST/flutter_map_pr"
for d in flutter_map_baseline flutter_map_pr; do
  git -C "$SRC" archive "$BASE_REF" lib pubspec.yaml LICENSE | tar -x -C "$DST/$d"
done

# Overlay each PR's changed lib files into the _pr copy.
ov() { git -C "$SRC" show "$1:$2" > "$DST/flutter_map_pr/$2"; }
ov "$MARKER_BRANCH"   lib/src/layer/marker_layer/marker_layer.dart
ov "$POLYLINE_BRANCH" lib/src/layer/polyline_layer/polyline_layer.dart
ov "$POLYLINE_BRANCH" lib/src/layer/polyline_layer/projected_polyline.dart
ov "$POLYGON_BRANCH"  lib/src/layer/polygon_layer/polygon_layer.dart
ov "$POLYGON_BRANCH"  lib/src/misc/offsets.dart

# Rename each package: pubspec name + self-referential package: URIs.
for d in flutter_map_baseline flutter_map_pr; do
  perl -i -pe "s/^name: flutter_map\\s*\$/name: $d/" "$DST/$d/pubspec.yaml"
  find "$DST/$d/lib" -name '*.dart' -print0 \
    | xargs -0 perl -i -pe "s{package:flutter_map/}{package:$d/}g"
  echo "$d: name=$(grep -m1 '^name:' "$DST/$d/pubspec.yaml")"
done
echo "done. Run 'flutter pub get'."
