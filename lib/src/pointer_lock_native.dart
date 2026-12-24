import 'dart:ffi';
import 'dart:ui' show Offset;

import 'package:ffi/ffi.dart';
import 'package:rive_native/platform.dart';
import 'package:rive_native/src/ffi/dynamic_library_helper.dart';
import 'package:rive_native/src/pointer_lock.dart';

final DynamicLibrary _nativeLib = DynamicLibraryHelper.nativeLib;

// A test must not take the cursor of the machine it runs on.
PointerLockPlatform? makePointerLockPlatform() =>
    !Platform.instance.isTesting && _nativeLib.providesSymbol('rivePointerLock')
    ? _NativePointerLock()
    : null;

class _NativePointerLock extends PointerLockPlatform {
  final void Function(bool locked) _lock = _nativeLib
      .lookup<NativeFunction<Void Function(Bool)>>('rivePointerLock')
      .asFunction();
  final bool Function(Pointer<Float> out) _takeMovement = _nativeLib
      .lookup<NativeFunction<Bool Function(Pointer<Float>)>>(
        'rivePointerLockTakeMovement',
      )
      .asFunction();
  final Pointer<Float> _movement = calloc<Float>(2);

  @override
  Future<bool> lock() async {
    _lock(true);
    return true;
  }

  @override
  void unlock() => _lock(false);

  @override
  Offset takeMovement() {
    if (!_takeMovement(_movement)) {
      // The native side unlocks by itself when nothing takes the movement.
      onLost?.call();
      return Offset.zero;
    }
    return Offset(_movement[0], _movement[1]);
  }
}
