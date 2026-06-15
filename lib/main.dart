// Minimum reproducible benchmark app for flutter_map performance PRs.
//
// Each "scenario" reproduces one of three optimisation PRs against the
// flutter_map path-dependency, drives the camera with an automated pan, and
// records *real engine frame timings* (build + raster) via
// SchedulerBinding.addTimingsCallback. Unlike `flutter test`, this measures
// actually-rendered frames, so it must be run in PROFILE mode to be meaningful:
//
//   flutter run -d macos --profile \
//     --dart-define=MODE=auto --dart-define=LABEL=master
//
// In MODE=auto it runs every scenario back-to-back, prints one
// `BENCH_RESULT {json}` line per scenario, then exits the process. In
// MODE=interactive (default) it shows a live HUD and lets you switch scenarios
// by hand.
//
//   PR #2213 -> scenario "markers"   (cache zoom-independent marker projection)
//   PR #2212 -> scenario "polylines" (cache projected bbox for culling)
//   PR #2211 -> scenario "polygons"  (avoid O(n^2) hole-point iteration)
//
// The geometry mirrors benchmark/feature_layer_benchmark_test.dart exactly
// (same seeds, counts, spreads, zooms) so the numbers are directly comparable.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'exit_io.dart' if (dart.library.html) 'exit_stub.dart';

const _center = LatLng(-37.8136, 144.9631);

// ---- config via --dart-define ----------------------------------------------
const _mode = String.fromEnvironment('MODE', defaultValue: 'interactive');
const _label = String.fromEnvironment('LABEL', defaultValue: 'unlabelled');
const _scenarioFilter = String.fromEnvironment('SCENARIO', defaultValue: 'all');
const _warmupMs = int.fromEnvironment('WARMUP_MS', defaultValue: 1500);
const _measureMs = int.fromEnvironment('MEASURE_MS', defaultValue: 6000);

// Workload sizes. Defaults mirror benchmark/feature_layer_benchmark_test.dart.
// Override via --dart-define to amplify a scenario until its optimisation
// dominates the frame (useful on fast desktops where the default per-frame
// cost is otherwise lost in scheduling noise).
const _markerCount = int.fromEnvironment('MARKER_COUNT', defaultValue: 10000);
const _plCount = int.fromEnvironment('PL_COUNT', defaultValue: 600);
const _plPts = int.fromEnvironment('PL_PTS', defaultValue: 60);
const _pgCount = int.fromEnvironment('PG_COUNT', defaultValue: 200);
const _pgPts = int.fromEnvironment('PG_PTS', defaultValue: 40);
const _pgHoles = int.fromEnvironment('PG_HOLES', defaultValue: 3);
const _pgHolePts = int.fromEnvironment('PG_HOLE_PTS', defaultValue: 20);
// PR #2211's O(n^2) path is only reached through the alternative renderer
// (the default renderer projects each ring separately, so its `elementAt`
// stays O(1)). useAltRendering is a real user-facing option, so the demo
// enables it for the polygon scenario.
const _pgAlt = bool.fromEnvironment('PG_ALT', defaultValue: true);

void main() => runApp(const _BenchApp());

// ---- geometry helpers (mirrors the test harness) ---------------------------
List<LatLng> _randomWalk(
  math.Random rng,
  LatLng start,
  int count, [
  double stepDeg = 0.0004,
]) {
  final points = <LatLng>[];
  var lat = start.latitude;
  var lng = start.longitude;
  for (var i = 0; i < count; i++) {
    lat += (rng.nextDouble() - 0.5) * stepDeg;
    lng += (rng.nextDouble() - 0.5) * stepDeg;
    points.add(LatLng(lat, lng));
  }
  return points;
}

LatLng _randomNear(math.Random rng, LatLng base, double spreadDeg) => LatLng(
      base.latitude + (rng.nextDouble() - 0.5) * spreadDeg,
      base.longitude + (rng.nextDouble() - 0.5) * spreadDeg,
    );

// ---- scenarios -------------------------------------------------------------
class Scenario {
  Scenario({
    required this.id,
    required this.pr,
    required this.title,
    required this.zoom,
    required this.panRadiusDeg,
    required this.buildLayer,
  });

  final String id;
  final String pr;
  final String title;
  final double zoom;
  final double panRadiusDeg;

  /// Builds the layer once. The returned widget instance is reused for every
  /// frame of the scenario, which is what lets the projection/bbox caches in
  /// the optimised layers actually pay off (a fresh widget instance would
  /// invalidate them every frame, exactly as it did before the PRs).
  final Widget Function() buildLayer;
}

List<Scenario> _buildScenarios() {
  return [
    // PR #2213 — 10k markers, mostly culled, panning. The hot path is the
    // per-marker LatLng->screen projection done every frame.
    Scenario(
      id: 'markers',
      pr: '#2213',
      title: '$_markerCount markers (mostly culled), panning',
      zoom: 16,
      panRadiusDeg: 0.02,
      buildLayer: () {
        final rng = math.Random(3);
        final markers = [
          for (var i = 0; i < _markerCount; i++)
            Marker(
              point: _randomNear(rng, _center, 1),
              width: 20,
              height: 20,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  color: Color(0xAA2196F3),
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ];
        return MarkerLayer(markers: markers);
      },
    ),
    // PR #2212 — 600 polylines x 60 points, all visible, panning. The hot path
    // is the per-frame culling scan over every point.
    Scenario(
      id: 'polylines',
      pr: '#2212',
      title: '$_plCount polylines x $_plPts pts (all visible), panning',
      zoom: 13,
      panRadiusDeg: 0.01,
      buildLayer: () {
        final rng = math.Random(42);
        final polylines = [
          for (var i = 0; i < _plCount; i++)
            Polyline<Object>(
              points: _randomWalk(rng, _randomNear(rng, _center, 0.02), _plPts),
              strokeWidth: 2,
              color: Colors.blue,
            ),
        ];
        return PolylineLayer(polylines: polylines);
      },
    ),
    // PR #2211 — 200 polygons with holes, panning. The hot path is
    // getOffsetsXY + earcut input building, which was O(n^2) per frame.
    Scenario(
      id: 'polygons',
      pr: '#2211',
      title: '$_pgCount polygons x ${_pgPts}pts + $_pgHoles holes, panning',
      zoom: 13,
      panRadiusDeg: 0.01,
      buildLayer: () {
        final rng = math.Random(7);
        final polygons = [
          for (var i = 0; i < _pgCount; i++)
            () {
              final base = _randomNear(rng, _center, 0.02);
              return Polygon<Object>(
                points: _randomWalk(rng, base, _pgPts),
                holePointsList: [
                  for (var h = 0; h < _pgHoles; h++)
                    _randomWalk(rng, _randomNear(rng, base, 0.001),
                        _pgHolePts, 0.0001),
                ],
                color: Colors.green.withValues(alpha: 0.5),
                borderColor: Colors.green.shade900,
                borderStrokeWidth: 1,
              );
            }(),
        ];
        return PolygonLayer(polygons: polygons, useAltRendering: _pgAlt);
      },
    ),
  ].where((s) => _scenarioFilter == 'all' || s.id == _scenarioFilter).toList();
}

// ---- HUD / result model ----------------------------------------------------
class HudData {
  const HudData({
    required this.scenarioTitle,
    required this.phase,
    required this.buildMs,
    required this.rasterMs,
    required this.fps,
  });
  final String scenarioTitle;
  final String phase;
  final double buildMs;
  final double rasterMs;
  final double fps;

  static const empty = HudData(
    scenarioTitle: '',
    phase: 'starting',
    buildMs: 0,
    rasterMs: 0,
    fps: 0,
  );
}

class _BenchApp extends StatelessWidget {
  const _BenchApp();
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'flutter_map perf demo',
        home: const _BenchHome(),
      );
}

class _BenchHome extends StatefulWidget {
  const _BenchHome();
  @override
  State<_BenchHome> createState() => _BenchHomeState();
}

class _BenchHomeState extends State<_BenchHome>
    with SingleTickerProviderStateMixin {
  final _scenarios = _buildScenarios();
  final _mapController = MapController();
  final _hud = ValueNotifier<HudData>(HudData.empty);

  late final Ticker _ticker;

  int _scenarioIndex = 0;

  // The stable map subtree for the current scenario. Rebuilt only when the
  // scenario changes — never per frame — so the optimised layers keep their
  // caches across camera moves.
  late Widget _mapWidget;

  // ---- timing capture ----
  bool _collecting = false;
  final _buildUs = <int>[];
  final _rasterUs = <int>[];

  // ---- phase state ----
  // The map controller is only wired up after the first frame builds, so we
  // must not drive the camera until then.
  bool _ready = false;
  Duration _lastElapsed = Duration.zero;
  Duration _phaseStart = Duration.zero;
  bool _warming = true;
  bool _running = _mode == 'auto';
  final _results = <Map<String, Object>>[];

  @override
  void initState() {
    super.initState();
    _mapWidget = _composeMap(_scenarios[_scenarioIndex]);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _ticker = createTicker(_onTick)..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ready = true;
      _resetCameraForScenario();
      _phaseStart = _lastElapsed;
    });
    if (_mode == 'auto') {
      debugPrint('BENCH_BEGIN label=$_label scenarios='
          '${_scenarios.map((s) => s.id).join(",")} '
          'warmupMs=$_warmupMs measureMs=$_measureMs');
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    _hud.dispose();
    super.dispose();
  }

  Scenario get _scenario => _scenarios[_scenarioIndex];

  Widget _composeMap(Scenario s) => FlutterMap(
        mapController: _mapController,
        options: MapOptions(
          initialCenter: _center,
          initialZoom: s.zoom,
          // Disable user gestures so they can't perturb the automated run.
          interactionOptions:
              const InteractionOptions(flags: InteractiveFlag.none),
        ),
        children: [s.buildLayer()],
      );

  void _resetCameraForScenario() {
    _mapController.move(_center, _scenario.zoom);
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!_collecting) return;
    for (final t in timings) {
      _buildUs.add(t.buildDuration.inMicroseconds);
      _rasterUs.add(t.rasterDuration.inMicroseconds);
    }
  }

  void _onTick(Duration elapsed) {
    _lastElapsed = elapsed;
    if (!_ready) {
      _publishHud('starting');
      return;
    }
    // Smooth circular pan that never repeats the exact previous camera, so the
    // map can't short-circuit a frame as "unchanged".
    final t = elapsed.inMicroseconds / 1e6;
    final r = _scenario.panRadiusDeg;
    final lat = _center.latitude + r * math.sin(t * 1.7);
    final lng = _center.longitude + r * math.cos(t * 1.3) + 1e-7 * t;
    _mapController.move(LatLng(lat, lng), _scenario.zoom);

    if (!_running) {
      _publishHud('idle');
      return;
    }

    final sincePhase = elapsed - _phaseStart;
    if (_warming) {
      _collecting = false;
      _publishHud('warmup');
      if (sincePhase.inMilliseconds >= _warmupMs) {
        _warming = false;
        _buildUs.clear();
        _rasterUs.clear();
        _collecting = true;
        _phaseStart = elapsed;
      }
    } else {
      _publishHud('measuring');
      if (sincePhase.inMilliseconds >= _measureMs) {
        _collecting = false;
        _finishScenario();
        _advanceScenario(elapsed);
      }
    }
  }

  void _publishHud(String phase) {
    // Cheap rolling readout from the most recent samples; does not rebuild the
    // map (only the HUD's ValueListenableBuilder reacts).
    final b = _buildUs.isEmpty ? 0.0 : _buildUs.last / 1000;
    final raster = _rasterUs.isEmpty ? 0.0 : _rasterUs.last / 1000;
    final last = _buildUs.isEmpty ? 0 : _buildUs.last + _rasterUs.last;
    final fps = last <= 0 ? 0.0 : (1e6 / last).clamp(0, 240);
    _hud.value = HudData(
      scenarioTitle: '${_scenario.pr}  ${_scenario.title}',
      phase: phase,
      buildMs: b,
      rasterMs: raster,
      fps: fps.toDouble(),
    );
  }

  void _finishScenario() {
    final build = _Stats.of(_buildUs);
    final raster = _Stats.of(_rasterUs);
    final frames = _buildUs.length;
    final measureSec = _measureMs / 1000;
    final fps = frames / measureSec;
    // A frame is "janky" if total CPU+GPU time blew the 60Hz budget.
    var jank = 0;
    for (var i = 0; i < _buildUs.length; i++) {
      if ((_buildUs[i] + _rasterUs[i]) > 16667) jank++;
    }
    final result = <String, Object>{
      'label': _label,
      'scenario': _scenario.id,
      'pr': _scenario.pr,
      'title': _scenario.title,
      'frames': frames,
      'fps': double.parse(fps.toStringAsFixed(1)),
      'build_ms_avg': build.avg,
      'build_ms_p50': build.p50,
      'build_ms_p95': build.p95,
      'build_ms_p99': build.p99,
      'build_ms_max': build.max,
      'raster_ms_avg': raster.avg,
      'raster_ms_p95': raster.p95,
      'jank_frames': jank,
    };
    _results.add(result);
    debugPrint('BENCH_RESULT ${jsonEncode(result)}');
  }

  void _advanceScenario(Duration elapsed) {
    if (_scenarioIndex + 1 < _scenarios.length) {
      setState(() {
        _scenarioIndex++;
        _mapWidget = _composeMap(_scenario);
      });
      _resetCameraForScenario();
      _warming = true;
      _phaseStart = elapsed;
    } else {
      _running = false;
      debugPrint('BENCH_END label=$_label results=${jsonEncode(_results)}');
      if (_mode == 'auto') {
        // Give the log a moment to flush, then quit.
        Future.delayed(const Duration(milliseconds: 300), exitApp);
      }
    }
  }

  void _startManualRun() {
    _buildUs.clear();
    _rasterUs.clear();
    _warming = true;
    _running = true;
    _phaseStart = _lastElapsed;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: _mapWidget),
          Positioned(
            left: 8,
            top: 8,
            child: _Hud(
              hud: _hud,
              label: _label,
              isAuto: _mode == 'auto',
              onRun: _startManualRun,
              onNext: _mode == 'auto'
                  ? null
                  : () {
                      setState(() {
                        _scenarioIndex =
                            (_scenarioIndex + 1) % _scenarios.length;
                        _mapWidget = _composeMap(_scenario);
                      });
                      _resetCameraForScenario();
                    },
            ),
          ),
        ],
      ),
    );
  }
}

class _Hud extends StatelessWidget {
  const _Hud({
    required this.hud,
    required this.label,
    required this.isAuto,
    required this.onRun,
    required this.onNext,
  });
  final ValueNotifier<HudData> hud;
  final String label;
  final bool isAuto;
  final VoidCallback onRun;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.66),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ValueListenableBuilder<HudData>(
          valueListenable: hud,
          builder: (context, d, _) {
            const style = TextStyle(
              color: Colors.white,
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.4,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('label: $label', style: style),
                Text(d.scenarioTitle, style: style),
                Text('phase: ${d.phase}', style: style),
                Text('build : ${d.buildMs.toStringAsFixed(2)} ms', style: style),
                Text('raster: ${d.rasterMs.toStringAsFixed(2)} ms',
                    style: style),
                Text('~fps  : ${d.fps.toStringAsFixed(0)}', style: style),
                if (!isAuto) ...[
                  const SizedBox(height: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FilledButton(
                        onPressed: onRun,
                        child: const Text('Measure'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: onNext,
                        child: const Text('Next scenario'),
                      ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Stats {
  const _Stats({
    required this.avg,
    required this.p50,
    required this.p95,
    required this.p99,
    required this.max,
  });
  final double avg, p50, p95, p99, max;

  static _Stats of(List<int> us) {
    if (us.isEmpty) {
      return const _Stats(avg: 0, p50: 0, p95: 0, p99: 0, max: 0);
    }
    final sorted = [...us]..sort();
    double pct(double p) {
      final idx = ((sorted.length - 1) * p).round();
      return sorted[idx] / 1000;
    }

    final sum = sorted.fold<int>(0, (a, b) => a + b);
    double r(double v) => double.parse(v.toStringAsFixed(3));
    return _Stats(
      avg: r(sum / sorted.length / 1000),
      p50: r(pct(0.50)),
      p95: r(pct(0.95)),
      p99: r(pct(0.99)),
      max: r(sorted.last / 1000),
    );
  }
}
