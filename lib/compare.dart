// Side-by-side baseline-vs-PR comparison in a SINGLE binary.
//
// This links two renamed, vendored copies of flutter_map at once:
//   * package:flutter_map_baseline  — the pre-PR commit (f614459)
//   * package:flutter_map_pr        — baseline + PRs #2211/#2212/#2213
// so you can flip between (or show together) the un-optimised and optimised
// layers with NO rebuild and NO branch checkout, on identical data.
//
// Run it self-contained (no sibling flutter_map checkout needed):
//   flutter run -d macos --profile -t lib/compare.dart
//
// Honest limitation: a Flutter app has one UI thread / one frame, so when both
// panels are shown the frame budget is shared — you can't see one smooth and
// one janky at the same instant. For clean per-side numbers use MODE=auto,
// which measures baseline-only and PR-only windows (one variant on screen at a
// time), interleaved to cancel thermal drift:
//   flutter run -d macos --profile -t lib/compare.dart \
//     --dart-define=MODE=auto --dart-define=SCENARIO=polygons \
//     --dart-define=PG_ALT=true
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map_baseline/flutter_map.dart' as fmb;
import 'package:flutter_map_pr/flutter_map.dart' as fmp;
import 'package:latlong2/latlong.dart';

import 'exit_io.dart' if (dart.library.html) 'exit_stub.dart';

const _center = LatLng(-37.8136, 144.9631);

const _mode = String.fromEnvironment('MODE', defaultValue: 'interactive');
// In demo mode a single variant is shown full-screen with a large overlay, for
// screen recording. VARIANT = baseline | pr.
const _variant = String.fromEnvironment('VARIANT', defaultValue: 'baseline');
const _scenarioFilter = String.fromEnvironment('SCENARIO', defaultValue: 'all');
const _warmupMs = int.fromEnvironment('WARMUP_MS', defaultValue: 1500);
const _measureMs = int.fromEnvironment('MEASURE_MS', defaultValue: 5000);
const _rounds = int.fromEnvironment('ROUNDS', defaultValue: 3);

const _markerCount = int.fromEnvironment('MARKER_COUNT', defaultValue: 20000);
const _markerSpread =
    int.fromEnvironment('MARKER_SPREAD_MILLI', defaultValue: 1000) / 1000.0;
const _plCount = int.fromEnvironment('PL_COUNT', defaultValue: 800);
const _plPts = int.fromEnvironment('PL_PTS', defaultValue: 80);
const _pgCount = int.fromEnvironment('PG_COUNT', defaultValue: 25);
const _pgPts = int.fromEnvironment('PG_PTS', defaultValue: 250);
const _pgHoles = int.fromEnvironment('PG_HOLES', defaultValue: 4);
const _pgHolePts = int.fromEnvironment('PG_HOLE_PTS', defaultValue: 80);
const _pgAlt = bool.fromEnvironment('PG_ALT', defaultValue: true);

void main() => runApp(const _CompareApp());

// ---- shared geometry (latlong2 LatLng is the SAME type in both packages) ----
List<LatLng> _walk(math.Random rng, LatLng s, int n, [double step = 0.0004]) {
  final pts = <LatLng>[];
  var lat = s.latitude, lng = s.longitude;
  for (var i = 0; i < n; i++) {
    lat += (rng.nextDouble() - 0.5) * step;
    lng += (rng.nextDouble() - 0.5) * step;
    pts.add(LatLng(lat, lng));
  }
  return pts;
}

LatLng _near(math.Random rng, LatLng b, double spread) => LatLng(
      b.latitude + (rng.nextDouble() - 0.5) * spread,
      b.longitude + (rng.nextDouble() - 0.5) * spread,
    );

// Per-scenario geometry, generated once and shared by both variants.
class _Geom {
  _Geom(this.markerPts, this.lines, this.polys, this.polyHoles);
  final List<LatLng> markerPts;
  final List<List<LatLng>> lines;
  final List<List<LatLng>> polys;
  final List<List<List<LatLng>>> polyHoles;
}

class Scenario {
  Scenario({
    required this.id,
    required this.pr,
    required this.title,
    required this.zoom,
    required this.panRadiusDeg,
  });
  final String id, pr, title;
  final double zoom, panRadiusDeg;
}

final _scenarios = <Scenario>[
  Scenario(
      id: 'markers',
      pr: '#2213',
      title: '$_markerCount markers (culled)',
      zoom: 16,
      panRadiusDeg: 0.02),
  Scenario(
      id: 'polylines',
      pr: '#2212',
      title: '$_plCount polylines x $_plPts pts',
      zoom: 13,
      panRadiusDeg: 0.01),
  Scenario(
      id: 'polygons',
      pr: '#2211',
      title: '$_pgCount polygons w/ holes (alt:$_pgAlt)',
      zoom: 13,
      panRadiusDeg: 0.01),
].where((s) => _scenarioFilter == 'all' || s.id == _scenarioFilter).toList();

_Geom _buildGeom(String id) {
  switch (id) {
    case 'markers':
      final rng = math.Random(3);
      return _Geom(
          [for (var i = 0; i < _markerCount; i++) _near(rng, _center, _markerSpread)],
          const [], const [], const []);
    case 'polylines':
      final rng = math.Random(42);
      return _Geom(
          const [],
          [
            for (var i = 0; i < _plCount; i++)
              _walk(rng, _near(rng, _center, 0.02), _plPts)
          ],
          const [],
          const []);
    case 'polygons':
    default:
      final rng = math.Random(7);
      final polys = <List<LatLng>>[];
      final holes = <List<List<LatLng>>>[];
      for (var i = 0; i < _pgCount; i++) {
        final base = _near(rng, _center, 0.02);
        polys.add(_walk(rng, base, _pgPts));
        holes.add([
          for (var h = 0; h < _pgHoles; h++)
            _walk(rng, _near(rng, base, 0.001), _pgHolePts, 0.0001)
        ]);
      }
      return _Geom(const [], const [], polys, holes);
  }
}

// ---- variant-specific layer + map builders ---------------------------------
Widget _baselineLayer(String id, _Geom g) {
  switch (id) {
    case 'markers':
      return fmb.MarkerLayer(
        markers: [
          for (final p in g.markerPts)
            fmb.Marker(point: p, width: 18, height: 18, child: _dot)
        ],
      );
    case 'polylines':
      return fmb.PolylineLayer(
        polylines: [
          for (final l in g.lines)
            fmb.Polyline(points: l, strokeWidth: 2, color: Colors.blue)
        ],
      );
    default:
      return fmb.PolygonLayer(
        useAltRendering: _pgAlt,
        polygons: [
          for (var i = 0; i < g.polys.length; i++)
            fmb.Polygon(
              points: g.polys[i],
              holePointsList: g.polyHoles[i],
              color: Colors.green.withValues(alpha: 0.5),
              borderColor: Colors.green.shade900,
              borderStrokeWidth: 1,
            )
        ],
      );
  }
}

Widget _prLayer(String id, _Geom g) {
  switch (id) {
    case 'markers':
      return fmp.MarkerLayer(
        markers: [
          for (final p in g.markerPts)
            fmp.Marker(point: p, width: 18, height: 18, child: _dot)
        ],
      );
    case 'polylines':
      return fmp.PolylineLayer(
        polylines: [
          for (final l in g.lines)
            fmp.Polyline(points: l, strokeWidth: 2, color: Colors.blue)
        ],
      );
    default:
      return fmp.PolygonLayer(
        useAltRendering: _pgAlt,
        polygons: [
          for (var i = 0; i < g.polys.length; i++)
            fmp.Polygon(
              points: g.polys[i],
              holePointsList: g.polyHoles[i],
              color: Colors.green.withValues(alpha: 0.5),
              borderColor: Colors.green.shade900,
              borderStrokeWidth: 1,
            )
        ],
      );
  }
}

const _dot = DecoratedBox(
  decoration:
      BoxDecoration(color: Color(0xAA2196F3), shape: BoxShape.circle),
);

Widget _baselineMap(Scenario s, _Geom g, fmb.MapController c) => fmb.FlutterMap(
      mapController: c,
      options: fmb.MapOptions(
        initialCenter: _center,
        initialZoom: s.zoom,
        interactionOptions:
            const fmb.InteractionOptions(flags: fmb.InteractiveFlag.none),
      ),
      children: [_baselineLayer(s.id, g)],
    );

Widget _prMap(Scenario s, _Geom g, fmp.MapController c) => fmp.FlutterMap(
      mapController: c,
      options: fmp.MapOptions(
        initialCenter: _center,
        initialZoom: s.zoom,
        interactionOptions:
            const fmp.InteractionOptions(flags: fmp.InteractiveFlag.none),
      ),
      children: [_prLayer(s.id, g)],
    );

// ---- app -------------------------------------------------------------------
class _CompareApp extends StatelessWidget {
  const _CompareApp();
  @override
  Widget build(BuildContext context) => const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: _CompareHome(),
      );
}

class _CompareHome extends StatefulWidget {
  const _CompareHome();
  @override
  State<_CompareHome> createState() => _CompareHomeState();
}

class _Hud {
  const _Hud(this.text);
  final String text;
}

class _CompareHomeState extends State<_CompareHome>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _hud = ValueNotifier<_Hud>(const _Hud('starting'));

  int _scenarioIndex = 0;
  late _Geom _geom;
  late fmb.MapController _bCtrl;
  late fmp.MapController _pCtrl;
  late Widget _bMap;
  late Widget _pMap;

  // Visibility (interactive). In auto mode, exactly one is true at a time.
  bool _showBaseline = true;
  bool _showPr = true;

  // timing
  int _lastBuildUs = 0, _lastRasterUs = 0;
  bool _collecting = false;
  final _buildUs = <int>[];
  final _rasterUs = <int>[];
  // Rolling windows for a stable on-screen readout (demo overlay).
  final _recentBuild = <int>[];
  final _recentSpan = <int>[];

  Duration _now = Duration.zero;
  Duration _phaseStart = Duration.zero;
  bool _ready = false;

  // auto-mode window queue: list of (scenarioIndex, variant)
  late final List<(int, String)> _windows;
  int _windowIdx = 0;
  bool _warming = true;
  bool _done = false;
  final _results = <Map<String, Object>>[];

  Scenario get _s => _scenarios[_scenarioIndex];

  @override
  void initState() {
    super.initState();
    _composeScenario(0);
    _windows = [
      if (_mode == 'auto')
        for (var r = 0; r < _rounds; r++)
          for (var si = 0; si < _scenarios.length; si++) ...[
            (si, 'baseline'),
            (si, 'pr'),
          ],
    ];
    if (_mode == 'auto') {
      _showBaseline = false;
      _showPr = false;
      debugPrint('BENCH_BEGIN compare scenarios='
          '${_scenarios.map((s) => s.id).join(",")} rounds=$_rounds');
    } else if (_mode == 'demo') {
      _showBaseline = _variant == 'baseline';
      _showPr = _variant == 'pr';
    }
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _ticker = createTicker(_onTick)..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ready = true;
      if (_mode == 'auto') _enterWindow(0);
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _hud.dispose();
    super.dispose();
  }

  void _composeScenario(int index) {
    _scenarioIndex = index;
    _geom = _buildGeom(_s.id);
    _bCtrl = fmb.MapController();
    _pCtrl = fmp.MapController();
    _bMap = _baselineMap(_s, _geom, _bCtrl);
    _pMap = _prMap(_s, _geom, _pCtrl);
  }

  LatLng _panTarget(double t) => LatLng(
        _center.latitude + _s.panRadiusDeg * math.sin(t * 1.7),
        _center.longitude + _s.panRadiusDeg * math.cos(t * 1.3) + 1e-7 * t,
      );

  void _onTimings(List<FrameTiming> ts) {
    for (final t in ts) {
      _lastBuildUs = t.buildDuration.inMicroseconds;
      _lastRasterUs = t.rasterDuration.inMicroseconds;
      _recentBuild.add(_lastBuildUs);
      _recentSpan.add(t.totalSpan.inMicroseconds);
      if (_recentBuild.length > 45) _recentBuild.removeAt(0);
      if (_recentSpan.length > 45) _recentSpan.removeAt(0);
      if (_collecting) {
        _buildUs.add(_lastBuildUs);
        _rasterUs.add(_lastRasterUs);
      }
    }
  }

  double get _avgBuildMs => _recentBuild.isEmpty
      ? 0
      : _recentBuild.reduce((a, b) => a + b) / _recentBuild.length / 1000;
  double get _fps => _recentSpan.isEmpty
      ? 0
      : 1e6 /
          (_recentSpan.reduce((a, b) => a + b) / _recentSpan.length)
              .clamp(1, 1e9);

  void _onTick(Duration elapsed) {
    _now = elapsed;
    if (!_ready) return;
    final target = _panTarget(elapsed.inMicroseconds / 1e6);
    // Only move controllers whose map is currently mounted.
    if (_showBaseline) {
      try {
        _bCtrl.move(target, _s.zoom);
      } catch (_) {}
    }
    if (_showPr) {
      try {
        _pCtrl.move(target, _s.zoom);
      } catch (_) {}
    }

    if (_mode == 'auto') {
      _autoStep(elapsed);
    } else {
      _publishHud();
    }
  }

  void _publishHud([String? extra]) {
    final shown = [
      if (_showBaseline) 'baseline',
      if (_showPr) 'PR',
    ].join(' + ');
    final both = _showBaseline && _showPr;
    _hud.value = _Hud([
      '${_s.pr}  ${_s.title}',
      'showing: ${shown.isEmpty ? "none" : shown}'
          '${both ? "  (shared frame budget)" : ""}',
      if (extra != null) extra,
      'frame build : ${(_lastBuildUs / 1000).toStringAsFixed(2)} ms',
      'frame raster: ${(_lastRasterUs / 1000).toStringAsFixed(2)} ms',
    ].join('\n'));
  }

  // ---- auto A/B (one variant on screen per window) ----
  void _enterWindow(int idx) {
    final (si, variant) = _windows[idx];
    setState(() {
      if (si != _scenarioIndex) _composeScenario(si);
      _showBaseline = variant == 'baseline';
      _showPr = variant == 'pr';
    });
    _buildUs.clear();
    _rasterUs.clear();
    _collecting = false;
    _warming = true;
    _phaseStart = _now;
  }

  void _autoStep(Duration elapsed) {
    if (_done) return;
    final since = elapsed - _phaseStart;
    final (_, variant) = _windows[_windowIdx];
    if (_warming) {
      _publishHud('phase: warmup ($variant)  '
          'window ${_windowIdx + 1}/${_windows.length}');
      if (since.inMilliseconds >= _warmupMs) {
        _warming = false;
        _buildUs.clear();
        _rasterUs.clear();
        _collecting = true;
        _phaseStart = elapsed;
      }
    } else {
      _publishHud('phase: measuring ($variant)  '
          'window ${_windowIdx + 1}/${_windows.length}');
      if (since.inMilliseconds >= _measureMs) {
        _collecting = false;
        _recordWindow(variant);
        if (_windowIdx + 1 < _windows.length) {
          _windowIdx++;
          _enterWindow(_windowIdx);
        } else {
          _done = true;
          debugPrint('BENCH_END results=${jsonEncode(_results)}');
          Future.delayed(const Duration(milliseconds: 300), exitApp);
        }
      }
    }
  }

  void _recordWindow(String variant) {
    final b = [..._buildUs]..sort();
    double pct(double p) =>
        b.isEmpty ? 0 : b[((b.length - 1) * p).round()] / 1000;
    final avg = b.isEmpty ? 0.0 : b.reduce((a, c) => a + c) / b.length / 1000;
    final r = <String, Object>{
      'variant': variant == 'baseline' ? 'baseline' : 'PR',
      'scenario': _s.id,
      'pr': _s.pr,
      'frames': b.length,
      'build_ms_avg': double.parse(avg.toStringAsFixed(3)),
      'build_ms_p50': double.parse(pct(0.5).toStringAsFixed(3)),
      'build_ms_p95': double.parse(pct(0.95).toStringAsFixed(3)),
    };
    _results.add(r);
    debugPrint('BENCH_RESULT ${jsonEncode(r)}');
  }

  // ---- interactive controls ----
  void _nextScenario() {
    setState(() => _composeScenario((_scenarioIndex + 1) % _scenarios.length));
  }

  void _setVisibility(bool b, bool p) => setState(() {
        _showBaseline = b;
        _showPr = p;
      });

  @override
  Widget build(BuildContext context) {
    final panels = <Widget>[
      if (_showBaseline)
        Expanded(child: _Panel(label: 'BASELINE (pre-PR)', child: _bMap)),
      if (_showPr)
        Expanded(
            child: _Panel(
                label: 'PR ${_s.pr} (optimised)',
                accent: Colors.green,
                child: _pMap)),
    ];
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: panels.isEmpty
                ? const ColoredBox(color: Colors.black12)
                : Row(children: panels),
          ),
          if (_mode == 'demo')
            Positioned(top: 0, left: 0, right: 0, child: _demoBanner())
          else
            Positioned(left: 8, top: 8, child: _hudCard()),
          if (_mode == 'interactive')
            Positioned(left: 8, bottom: 8, right: 8, child: _controls()),
        ],
      ),
    );
  }

  Widget _demoBanner() {
    final isPr = _variant == 'pr';
    final color = isPr ? Colors.green.shade700 : Colors.blueGrey.shade800;
    return ValueListenableBuilder<_Hud>(
      valueListenable: _hud,
      builder: (_, __, ___) {
        final fps = _fps;
        final fpsColor = fps >= 55
            ? Colors.greenAccent
            : (fps >= 30 ? Colors.amberAccent : Colors.redAccent);
        return Material(
          color: color.withValues(alpha: 0.92),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isPr
                            ? 'AFTER — PR ${_s.pr} (optimised)'
                            : 'BEFORE — baseline (pre-PR)',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold),
                      ),
                      Text(_s.title,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 14)),
                    ],
                  ),
                ),
                _stat('build', '${_avgBuildMs.toStringAsFixed(1)} ms',
                    Colors.white),
                const SizedBox(width: 24),
                _stat('fps', fps.toStringAsFixed(0), fpsColor),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _stat(String label, String value, Color valueColor) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: const TextStyle(color: Colors.white70, fontSize: 13)),
          Text(value,
              style: TextStyle(
                  color: valueColor,
                  fontFamily: 'monospace',
                  fontSize: 28,
                  fontWeight: FontWeight.bold)),
        ],
      );

  Widget _hudCard() => Material(
        color: Colors.black.withValues(alpha: 0.66),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: ValueListenableBuilder<_Hud>(
            valueListenable: _hud,
            builder: (_, h, __) => Text(
              h.text,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'monospace',
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
        ),
      );

  Widget _controls() => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton(
              onPressed: () => _setVisibility(true, true),
              child: const Text('Both')),
          OutlinedButton(
              onPressed: () => _setVisibility(true, false),
              child: const Text('Baseline only')),
          OutlinedButton(
              onPressed: () => _setVisibility(false, true),
              child: const Text('PR only')),
          OutlinedButton(
              onPressed: _nextScenario, child: const Text('Next scenario')),
        ],
      );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.label, required this.child, this.accent});
  final String label;
  final Widget child;
  final Color? accent;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(border: Border.all(color: Colors.black26)),
        child: Stack(
          children: [
            Positioned.fill(child: child),
            Positioned(
              left: 0,
              top: 0,
              child: ColoredBox(
                color: (accent ?? Colors.blueGrey).withValues(alpha: 0.85),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(label,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ],
        ),
      );
}
