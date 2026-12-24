import 'package:flutter/material.dart';
import 'package:rive_native/rive_native.dart' as rive;

import 'examples/deferred.dart';

/// Dedicated entrypoint that lands straight on the deferred rendering
/// benchmark, for verifying the replay path without navigating the demo list.
/// Run with: flutter run -t lib/main_deferred.dart

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  switch (await rive.RiveNative.init()) {
    case rive.RiveNativeReady():
      break;
    case rive.RiveRendererUnavailable(:final reason):
      // Deferred rendering replays on the Rive renderer only.
      throw StateError('This example needs the Rive renderer: $reason');
    case rive.RiveNativeInitFailed(:final message):
      throw StateError(message);
  }
  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Color(0xFF1D1D1D),
        body: ExampleDeferred(),
      ),
    ),
  );
}
