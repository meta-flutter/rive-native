import 'dart:ffi';

import 'package:rive_native/src/ffi/dynamic_library_helper.dart';

final DynamicLibrary _nativeLib = DynamicLibraryHelper.nativeLib;

// Null in builds without the editor bindings.
final bool Function(bool)? _setEnabled = () {
  try {
    return _nativeLib
        .lookup<NativeFunction<Bool Function(Bool)>>(
            'riveScriptFetchSetEnabled')
        .asFunction<bool Function(bool)>();
  } on ArgumentError {
    return null;
  }
}();

/// Gives scripts' fetch() this platform's network transport, or takes it
/// away, for every script VM in the process. Returns whether scripts can
/// reach the network now: false once disabled, and on platforms without a
/// transport yet, where fetch() keeps rejecting with "disabled". Apple
/// platforms and Windows have one; Linux does not yet.
///
/// [webProxy] is the proxy page web builds send requests through; desktop
/// builds ignore it.
bool setScriptFetchEnabled(bool enabled, {Uri? webProxy}) =>
    _setEnabled?.call(enabled) ?? false;
