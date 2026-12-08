import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';

import 'log.dart';

/// Optional frame-time telemetry for performance work.
///
/// Enabled by running the app with `ACERVO_PERF_LOG=1`. It works in release
/// builds (no DevTools connection needed) and stays completely off otherwise,
/// so a shipped build can be measured without a special compile.
///
/// Every [_flushInterval] the collected [FrameTiming]s are reduced to
/// p50/p95/p99 for both threads and written to the normal app log:
///
/// ```
/// [PERF] 10s frames=601 ui p50=2.4 p95=7.1 p99=9.8 ms | raster p50=1.9
///        p95=5.6 p99=11.2 ms | over 10ms: ui=3 raster=17
/// ```
///
/// The `ui` columns are the Dart/UI thread (widget build, layout); the
/// `raster` columns are the GPU/raster thread. A high raster p95 with a low ui
/// p95 points at the renderer/driver, the opposite points at widget work.
class FramePerfLogger {
  FramePerfLogger._();

  static const Duration _flushInterval = Duration(seconds: 10);

  /// 10 ms is the budget of a 100 Hz monitor; 16.7 ms is the classic 60 Hz
  /// budget. Counting both makes it obvious when frames are being produced at
  /// 60 Hz on a faster panel.
  static const int _tightBudgetUs = 10000;
  static const int _looseBudgetUs = 16667;

  static FramePerfLogger? _instance;

  final List<int> _ui = <int>[];
  final List<int> _raster = <int>[];

  /// Starts the logger when the process was launched with `ACERVO_PERF_LOG=1`.
  /// Returns whether it was enabled.
  static bool maybeStart() {
    if (_instance != null) {
      return true;
    }
    if (Platform.environment['ACERVO_PERF_LOG'] != '1') {
      return false;
    }

    final FramePerfLogger logger = FramePerfLogger._();
    SchedulerBinding.instance.addTimingsCallback(logger._onTimings);
    // The logger lives for the whole process, so the periodic timer is not
    // cancelled anywhere: it only exists in this opt-in mode.
    Timer.periodic(_flushInterval, (_) => logger._flush());
    _instance = logger;
    log.info('[PERF] frame timing log enabled (ACERVO_PERF_LOG=1)');
    return true;
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final FrameTiming timing in timings) {
      _ui.add(timing.buildDuration.inMicroseconds);
      _raster.add(timing.rasterDuration.inMicroseconds);
    }
  }

  void _flush() {
    if (_ui.isEmpty) {
      return;
    }

    final List<int> ui = List<int>.of(_ui);
    final List<int> raster = List<int>.of(_raster);
    _ui.clear();
    _raster.clear();

    log.info(
      '[PERF] ${_flushInterval.inSeconds}s frames=${ui.length} '
      '${_summary('ui', ui)} | ${_summary('raster', raster)} '
      '| over 10ms: ui=${_over(ui, _tightBudgetUs)} raster=${_over(raster, _tightBudgetUs)} '
      '| over 16.7ms: ui=${_over(ui, _looseBudgetUs)} raster=${_over(raster, _looseBudgetUs)}',
    );
  }

  static String _summary(String label, List<int> samples) {
    final List<int> sorted = List<int>.of(samples)..sort();
    double ms(int us) => us / 1000.0;
    final String p50 = ms(_percentile(sorted, 0.50)).toStringAsFixed(1);
    final String p95 = ms(_percentile(sorted, 0.95)).toStringAsFixed(1);
    final String p99 = ms(_percentile(sorted, 0.99)).toStringAsFixed(1);
    return '$label p50=$p50 p95=$p95 p99=$p99 ms';
  }

  static int _percentile(List<int> sorted, double fraction) {
    if (sorted.isEmpty) {
      return 0;
    }
    final int index = ((sorted.length - 1) * fraction).round().clamp(0, sorted.length - 1).toInt();
    return sorted[index];
  }

  static int _over(List<int> samples, int budgetUs) {
    int count = 0;
    for (final int sample in samples) {
      if (sample > budgetUs) {
        count++;
      }
    }
    return count;
  }
}

/// Convenience wrapper used from `main()`.
bool maybeStartFramePerfLog() => FramePerfLogger.maybeStart();
