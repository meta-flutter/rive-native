import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:rive_native/src/ffi/dynamic_library_helper.dart';

typedef _Post =
    Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>;

/// Hosts the renderer in ivi-homescreen, where there is no Flutter plugin to
/// answer the `rive_native` method channel. See native/platform/linux/ihs.
class IhsHost {
  /// Null on every other platform and embedder.
  static final IhsHost? instance = _probe();

  static IhsHost? _probe() {
    final lib = DynamicLibraryHelper.nativeLib;
    if (!lib.providesSymbol('riveIhsAvailable') ||
        !lib.lookupFunction<Bool Function(), bool Function()>(
          'riveIhsAvailable',
        )()) {
      return null;
    }
    return IhsHost._(lib);
  }

  IhsHost._(DynamicLibrary lib)
    : _start = lib
          .lookupFunction<
            Void Function(_Post, Int64),
            void Function(_Post, int)
          >('riveIhsStart'),
      _create = lib
          .lookupFunction<
            Void Function(_Post, Int64, Uint32, Uint32),
            void Function(_Post, int, int, int)
          >('riveIhsCreateTexture'),
      _remove = lib.lookupFunction<Void Function(Int64), void Function(int)>(
        'riveIhsRemoveTexture',
      );

  final void Function(_Post, int) _start;
  final void Function(_Post, int, int, int) _create;
  final void Function(int) _remove;

  /// The reply is `[status, a, b]`; status 0 is success.
  Future<List<Object?>> _ask(void Function(int port) call) async {
    final port = ReceivePort('rive_native');
    call(port.sendPort.nativePort);
    return await port.first as List<Object?>;
  }

  /// Makes the render context. Returns why there is none, or null.
  Future<String?> start() async {
    final reply = await _ask((port) => _start(NativeApi.postCObject, port));
    return switch (reply[0]) {
      0 => null,
      1 => 'ivi-homescreen has no engine running, or is too old',
      2 => 'ivi-homescreen is not on an EGL backend',
      _ => 'no OpenGL ES 3.0 context for Rive',
    };
  }

  Future<({int textureId, int renderer})> createTexture(
    int width,
    int height,
  ) async {
    final reply = await _ask(
      (port) => _create(NativeApi.postCObject, port, width, height),
    );
    if (reply[0] != 0) {
      throw StateError('no ${width}x$height texture (status ${reply[0]})');
    }
    return (textureId: reply[1] as int, renderer: reply[2] as int);
  }

  void removeTexture(int id) => _remove(id);
}
