import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:rive_native/rive_native.dart' as rive;

/// Compares the renderers in ivi-homescreen, which passes no arguments to an
/// app, so the settings come from the environment:
///
///   RIVE_FACTORY  rive (default) or flutter
///   RIVE_ASSET    default assets/hunter_x_v2.riv
///   RIVE_COUNT    how many, in a grid (default 1)
///   RIVE_SECONDS  how long to measure, after 3 s (default 10)
///   RIVE_CHURN    1: replace every widget twice a second
///   RIVE_KEEP     1: keep running afterward
final _env = Platform.environment;
final _asset = 'assets/${_env['RIVE_ASSET'] ?? 'hunter_x_v2.riv'}';
final _count = int.parse(_env['RIVE_COUNT'] ?? '1');
final _seconds = int.parse(_env['RIVE_SECONDS'] ?? '10');
final _churn = _env['RIVE_CHURN'] == '1';

/// Frames Rive handed to the engine, or ones that waited for a buffer. The
/// frame rate alone does not show the frames Rive skipped.
int _presented({bool starved = false}) {
  final lib = ffi.DynamicLibrary.open('librive_native_plugin.so');
  if (!lib.providesSymbol('riveIhsFrameCount')) {
    return 0;
  }
  return lib.lookupFunction<ffi.Uint64 Function(ffi.Bool), int Function(bool)>(
    'riveIhsFrameCount',
  )(starved);
}

void _say(String line) => stdout.writeln('[rive_bench] $line');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final init = await rive.RiveNative.init();
  _say(
    'init: ${switch (init) {
      rive.RiveNativeReady() => 'ready',
      rive.RiveRendererUnavailable(:final reason) => 'no Rive renderer: $reason',
      rive.RiveNativeInitFailed(:final message) => 'failed: $message',
    }}',
  );
  final useRive = (_env['RIVE_FACTORY'] ?? 'rive') == 'rive';
  if (init is rive.RiveNativeInitFailed ||
      (useRive && init is! rive.RiveNativeReady)) {
    exit(2);
  }
  runApp(_Bench(useRive ? rive.Factory.rive : rive.Factory.flutter));
}

class _Bench extends StatefulWidget {
  const _Bench(this.factory);
  final rive.Factory factory;

  @override
  State<_Bench> createState() => _BenchState();
}

class _BenchState extends State<_Bench> {
  final List<FrameTiming> _timings = [];
  rive.File? _file;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    unawaited(_run());
  }

  Future<void> _run() async {
    _file = await rive.File.asset(_asset, riveFactory: widget.factory);
    setState(() {});
    if (_churn) {
      Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => setState(() => _generation++),
      );
    }
    await Future<void>.delayed(const Duration(seconds: 3));
    _timings.clear();
    final rss = ProcessInfo.currentRss;
    final presented = _presented();
    final starved = _presented(starved: true);
    final clock = Stopwatch()..start();
    await Future<void>.delayed(Duration(seconds: _seconds));
    final seconds = clock.elapsedMicroseconds / 1e6;
    _report(seconds, rss);
    _say(
      'rive_fps=${((_presented() - presented) / seconds / _count).toStringAsFixed(1)} '
      'each, starved=${_presented(starved: true) - starved}',
    );
    if (_env['RIVE_KEEP'] != '1') {
      exit(0);
    }
  }

  void _report(double seconds, int rssBefore) {
    String stat(Iterable<Duration> values) {
      final us = values.map((d) => d.inMicroseconds).toList()..sort();
      double at(double p) =>
          us.isEmpty ? 0 : us[((us.length - 1) * p).round()] / 1000;
      return 'p50=${at(.5).toStringAsFixed(2)} '
          'p90=${at(.9).toStringAsFixed(2)} '
          'p99=${at(.99).toStringAsFixed(2)} max=${at(1).toStringAsFixed(2)} ms';
    }

    final late = _timings
        .where((t) => t.totalSpan > const Duration(milliseconds: 34))
        .length;
    _say(
      'factory=${_env['RIVE_FACTORY'] ?? 'rive'} asset=$_asset '
      'count=$_count churn=$_churn view=${ui.PlatformDispatcher.instance.views.first.physicalSize}',
    );
    _say(
      'fps=${(_timings.length / seconds).toStringAsFixed(1)} '
      'frames=${_timings.length} over_34ms=$late',
    );
    _say('build  ${stat(_timings.map((t) => t.buildDuration))}');
    _say('raster ${stat(_timings.map((t) => t.rasterDuration))}');
    _say(
      'rss=${ProcessInfo.currentRss >> 20} MB '
      '(${(ProcessInfo.currentRss - rssBefore) >> 20} MB since warm-up)',
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    var columns = 1;
    while (columns * columns < _count) {
      columns++;
    }
    return ColoredBox(
      color: const Color(0xFF202830),
      child: file == null
          ? const SizedBox.expand()
          : Column(
              textDirection: TextDirection.ltr,
              children: [
                for (var row = 0; row * columns < _count; row++)
                  Expanded(
                    child: Row(
                      textDirection: TextDirection.ltr,
                      children: [
                        for (
                          var i = row * columns;
                          i < (row + 1) * columns;
                          i++
                        )
                          Expanded(
                            child: i < _count
                                ? _Player(file, key: ValueKey((i, _generation)))
                                : const SizedBox(),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _Player extends StatefulWidget {
  const _Player(this.file, {super.key});
  final rive.File file;

  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  late final rive.Artboard _artboard = widget.file.artboardAt(0)!;
  late final rive.StateMachinePainter _painter = rive.RivePainter.stateMachine(
    withStateMachine: (stateMachine) {
      final model = widget.file.defaultArtboardViewModel(_artboard);
      final instance = model?.createDefaultInstance();
      if (instance != null) {
        stateMachine.bindViewModelInstance(instance);
      }
    },
  );

  @override
  void dispose() {
    _artboard.dispose();
    _painter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      rive.RiveArtboardWidget(artboard: _artboard, painter: _painter);
}
