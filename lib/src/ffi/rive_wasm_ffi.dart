import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:rive_native/rive_luau.dart' show ConsoleEntry;
import 'package:rive_native/rive_native.dart';
import 'package:rive_native/rive_wasm_scripting.dart';
import 'package:rive_native/src/console_reader.dart';
import 'package:rive_native/src/ffi/dynamic_library_helper.dart';
import 'package:rive_native/src/ffi/rive_ffi.dart';
import 'package:rive_native/src/ffi/rive_ffi_reference.dart';
import 'package:rive_native/src/ffi/rive_renderer_ffi.dart';
import 'package:rive_native/src/wasm_node_sources.dart';
import 'package:rive_native/utilities.dart';

// Every lookup below is a lazy top level, resolved on first use, so a Luau
// flavored library never has these symbols looked up.
final DynamicLibrary _nativeLib = DynamicLibraryHelper.nativeLib;

typedef _Ptr = Pointer<Void>;

final _Ptr Function(
  Pointer<Uint8>,
  int,
  _Ptr,
  Pointer<NativeFunction<Void Function()>>,
)
_vmBoot = _nativeLib
    .lookup<
      NativeFunction<
        _Ptr Function(
          Pointer<Uint8>,
          Uint64,
          _Ptr,
          Pointer<NativeFunction<Void Function()>>,
        )
      >
    >('riveWasmVMBoot')
    .asFunction();
final Pointer<Utf8> Function() _vmBootError = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function()>>('riveWasmVMBootError')
    .asFunction();
final void Function(_Ptr) _vmDelete = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveWasmVMDelete')
    .asFunction();
final void Function(_Ptr) _vmReleaseConsole = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveWasmVMReleaseConsole')
    .asFunction();
final Pointer<Uint8> Function(_Ptr) _vmConsoleData = _nativeLib
    .lookup<NativeFunction<Pointer<Uint8> Function(_Ptr)>>(
      'riveWasmVMConsoleData',
    )
    .asFunction();
final int Function(_Ptr) _vmConsoleSize = _nativeLib
    .lookup<NativeFunction<Uint64 Function(_Ptr)>>('riveWasmVMConsoleSize')
    .asFunction();
final void Function(_Ptr) _vmConsoleClear = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveWasmVMConsoleClear')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _vmLastError = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>('riveWasmVMLastError')
    .asFunction();
final void Function(_Ptr, double) _vmDisplayScale = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Float)>>(
      'riveWasmVMDisplayScale',
    )
    .asFunction();
final void Function(_Ptr, int) _vmSetExecutionTimeout = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Int32)>>(
      'riveWasmVMSetExecutionTimeout',
    )
    .asFunction();
typedef _InputBytesNative =
    Uint32 Function(
      _Ptr,
      Pointer<Utf8>,
      Uint32,
      Pointer<Utf8>,
      Uint32,
      Uint32,
      Pointer<Uint8>,
      Uint32,
    );
// Null on a native lib built before them, whose VMs read no buffers.
final void Function(Pointer<NativeFunction<_InputBytesNative>>)?
_initInputBytesCallback =
    _nativeLib.providesSymbol('riveWasmInitInputBytesCallback')
    ? _nativeLib
          .lookup<
            NativeFunction<
              Void Function(Pointer<NativeFunction<_InputBytesNative>>)
            >
          >('riveWasmInitInputBytesCallback')
          .asFunction()
    : null;
final void Function(_Ptr, int)? _vmServeInputBytes =
    _nativeLib.providesSymbol('riveWasmVMServeInputBytes')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(_Ptr, Uint8)>>(
            'riveWasmVMServeInputBytes',
          )
          .asFunction()
    : null;

// Each serving VM's provider, by its pointer.
final _inputBytesProviders =
    <int, Uint8List? Function(String objectId, String path)>{};
bool _inputBytesCallbackInstalled = false;

// The full byte count every time, the bytes from offset as many as fit.
int _inputBytes(
  _Ptr vm,
  Pointer<Utf8> objectId,
  int objectIdLength,
  Pointer<Utf8> path,
  int pathLength,
  int offset,
  Pointer<Uint8> out,
  int outCount,
) {
  final provider = _inputBytesProviders[vm.address];
  if (provider == null) {
    return 0;
  }
  final bytes = provider(
    objectId.toDartString(length: objectIdLength),
    path.toDartString(length: pathLength),
  );
  if (bytes == null) {
    return 0;
  }
  if (offset < bytes.length && outCount > 0) {
    final count = bytes.length - offset < outCount
        ? bytes.length - offset
        : outCount;
    out.asTypedList(count).setRange(0, count, bytes, offset);
  }
  return bytes.length;
}

// Null on a native lib built before it, whose VMs fetch as the host allows.
final void Function(_Ptr, int)? _vmAllowFetch =
    _nativeLib.providesSymbol('riveWasmVMAllowFetch')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(_Ptr, Uint8)>>(
            'riveWasmVMAllowFetch',
          )
          .asFunction()
    : null;
// Null on a native lib built before it, whose VMs boot under the default.
final void Function(int)? _setDefaultExecutionTimeout =
    _nativeLib.providesSymbol('riveWasmSetDefaultExecutionTimeout')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(Int32)>>(
            'riveWasmSetDefaultExecutionTimeout',
          )
          .asFunction()
    : null;
// No fallback, so a library without it fails rather than leaving an editor
// unbounded.
final void Function(int) _requireBounds = _nativeLib
    .lookup<NativeFunction<Void Function(Uint8)>>('riveWasmRequireBounds')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Uint8>, int)
_vmRegisterShaderRstb = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Uint8>, Uint64)>
    >('riveWasmVMRegisterShaderRstb')
    .asFunction();
final int Function(_Ptr, int, Pointer<Uint8>, int) _vmRunHook = _nativeLib
    .lookup<
      NativeFunction<Int32 Function(_Ptr, Int32, Pointer<Uint8>, Uint64)>
    >('riveWasmVMRunHook')
    .asFunction();
final Pointer<Uint8> Function() _vmExported = _nativeLib
    .lookup<NativeFunction<Pointer<Uint8> Function()>>('riveWasmVMExported')
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>) _vmHasShaderRstb = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>)>>(
      'riveWasmVMHasShaderRstb',
    )
    .asFunction();
final void Function(_Ptr, int) _vmSetPlaying = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Uint8)>>('riveWasmVMSetPlaying')
    .asFunction();
// Null on a native lib built before AOT, which then stays on interp.
final int Function(_Ptr)? _vmExecutionTier =
    _nativeLib.providesSymbol('riveWasmVMExecutionTier')
    ? _nativeLib
          .lookup<NativeFunction<Uint8 Function(_Ptr)>>(
            'riveWasmVMExecutionTier',
          )
          .asFunction()
    : null;
final void Function(Pointer<Utf8>, Pointer<Utf8>)? _configureAot =
    _nativeLib.providesSymbol('riveWasmConfigureAot')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(Pointer<Utf8>, Pointer<Utf8>)>>(
            'riveWasmConfigureAot',
          )
          .asFunction()
    : null;
final void Function() _pollAsyncWork = _nativeLib
    .lookup<NativeFunction<Void Function()>>('riveWasmPollAsyncWork')
    .asFunction();
// Null on a native lib built before it, which reports nothing pending.
final bool Function()? _hasPendingAsyncWork =
    _nativeLib.providesSymbol('riveWasmHasPendingAsyncWork')
    ? _nativeLib
          .lookup<NativeFunction<Bool Function()>>(
            'riveWasmHasPendingAsyncWork',
          )
          .asFunction()
    : null;

final void Function(Pointer<Void>, Pointer<Void>) riveFileAdoptWasmScriptingVM =
    _nativeLib
        .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>(
          'riveFileAdoptWasmScriptingVM',
        )
        .asFunction();
final Pointer<Void> Function(Pointer<Void>) riveFileWasmScriptingVM = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveFileWasmScriptingVM')
    .asFunction();
final bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
riveFileRegisterWasmScript = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveFileRegisterWasmScript',
    )
    .asFunction();

final _Ptr Function(_Ptr, int) _hostCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr, Uint8)>>(
      'riveScriptedHostCreate',
    )
    .asFunction();
final void Function(_Ptr) _hostDelete = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveScriptedHostDelete')
    .asFunction();
// Null on a native lib built before it, whose scripts get no artboard.
final void Function(_Ptr, _Ptr, int, int)? _hostSetStageNodes =
    _nativeLib.providesSymbol('riveScriptedHostSetStageNodes')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(_Ptr, _Ptr, Uint32, Uint32)>>(
            'riveScriptedHostSetStageNodes',
          )
          .asFunction()
    : null;
final void Function(_Ptr, _Ptr) _hostSetDataContext = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>(
      'riveScriptedHostSetDataContext',
    )
    .asFunction();
final void Function(_Ptr, int) _hostSetImplementedMethods = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Int32)>>(
      'riveScriptedHostSetImplementedMethods',
    )
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>) _hostInstantiate = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>)>>(
      'riveScriptedHostInstantiate',
    )
    .asFunction();
final bool Function(_Ptr) _hostUserInit = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveScriptedHostUserInit')
    .asFunction();
final bool Function(_Ptr) _hostActive = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveScriptedHostActive')
    .asFunction();
final bool Function(_Ptr) _hostTakeNeedsUpdate = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>(
      'riveScriptedHostTakeNeedsUpdate',
    )
    .asFunction();
final bool Function(_Ptr) _hostTakeDisplayScaleChanged = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>(
      'riveScriptedHostTakeDisplayScaleChanged',
    )
    .asFunction();
final bool Function(_Ptr, double) _hostAdvance = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Float)>>(
      'riveScriptedHostAdvance',
    )
    .asFunction();
final void Function(_Ptr) _hostUpdate = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveScriptedHostUpdate')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _hostTrigger = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveScriptedHostTrigger',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, double) _hostSetNumberInput =
    _nativeLib
        .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Float)>>(
          'riveScriptedHostSetNumberInput',
        )
        .asFunction();
final void Function(_Ptr, Pointer<Utf8>, int) _hostSetIntegerInput = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Int32)>>(
      'riveScriptedHostSetIntegerInput',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, int) _hostSetBooleanInput = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Uint8)>>(
      'riveScriptedHostSetBooleanInput',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Uint8>, int)
_hostSetBytesInput = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Uint8>, Uint32)>
    >('riveScriptedHostSetBytesInput')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, double, double, double)
_hostSetVectorInput = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Float, Float, Float)>
    >('riveScriptedHostSetVectorInput')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_hostSetStringInput = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveScriptedHostSetStringInput',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, _Ptr) _hostSetViewModelInput =
    _nativeLib
        .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, _Ptr)>>(
          'riveScriptedHostSetViewModelInput',
        )
        .asFunction();
// Null on a native lib built before NodeRef inputs.
final void Function(_Ptr, Pointer<Utf8>, int)? _hostSetNodeRefInput =
    _nativeLib.providesSymbol('riveScriptedHostSetNodeRefInput')
    ? _nativeLib
          .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Uint32)>>(
            'riveScriptedHostSetNodeRefInput',
          )
          .asFunction()
    : null;
final void Function(_Ptr, Pointer<Utf8>, _Ptr) _hostSetArtboardInput =
    _nativeLib
        .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, _Ptr)>>(
          'riveScriptedHostSetArtboardInput',
        )
        .asFunction();
final void Function(_Ptr, _Ptr) _hostDraw = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>('riveScriptedHostDraw')
    .asFunction();
final int Function(_Ptr, Pointer<Utf8>, int, double, double, int, double)
_hostPointerEvent = _nativeLib
    .lookup<
      NativeFunction<
        Uint8 Function(_Ptr, Pointer<Utf8>, Int32, Float, Float, Int32, Float)
      >
    >('riveScriptedHostPointerEvent')
    .asFunction();
final bool Function(_Ptr, int, int, int, int) _hostKeyboardEvent = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Uint32, Uint8, Uint8, Uint8)>>(
      'riveScriptedHostKeyboardEvent',
    )
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>) _hostTextEvent = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>)>>(
      'riveScriptedHostTextEvent',
    )
    .asFunction();

typedef _GamepadEventNative =
    Bool Function(
      _Ptr,
      Pointer<Utf8>,
      Uint8,
      Int32,
      Uint32,
      Uint32,
      Pointer<Float>,
      Uint32,
      Pointer<Float>,
      Uint32,
      Uint8,
      Uint8,
      Uint8,
      Float,
    );
typedef _GamepadEventDart =
    bool Function(
      _Ptr,
      Pointer<Utf8>,
      int,
      int,
      int,
      int,
      Pointer<Float>,
      int,
      Pointer<Float>,
      int,
      int,
      int,
      int,
      double,
    );
final _GamepadEventDart _hostGamepadEvent = _nativeLib
    .lookup<NativeFunction<_GamepadEventNative>>('riveScriptedHostGamepadEvent')
    .asFunction();

final int Function(_Ptr, int, double, double, double, double, int, double)
_hostListenerPointer = _nativeLib
    .lookup<
      NativeFunction<
        Uint8 Function(_Ptr, Uint8, Float, Float, Float, Float, Int32, Float)
      >
    >('riveScriptedHostListenerPointer')
    .asFunction();
final int Function(_Ptr, int, int, int, int) _hostListenerKeyboard = _nativeLib
    .lookup<NativeFunction<Uint8 Function(_Ptr, Uint32, Uint8, Uint8, Uint8)>>(
      'riveScriptedHostListenerKeyboard',
    )
    .asFunction();
final int Function(_Ptr, Pointer<Utf8>) _hostListenerTextInput = _nativeLib
    .lookup<NativeFunction<Uint8 Function(_Ptr, Pointer<Utf8>)>>(
      'riveScriptedHostListenerTextInput',
    )
    .asFunction();
final void Function(_Ptr, int) _hostListenerFocus = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Uint8)>>(
      'riveScriptedHostListenerFocus',
    )
    .asFunction();
final void Function(_Ptr, double) _hostListenerReportedEvent = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Float)>>(
      'riveScriptedHostListenerReportedEvent',
    )
    .asFunction();
final void Function(_Ptr) _hostListenerViewModelChange = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>(
      'riveScriptedHostListenerViewModelChange',
    )
    .asFunction();
final void Function(_Ptr) _hostListenerNone = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveScriptedHostListenerNone')
    .asFunction();

typedef _ListenerGamepadNative =
    Void Function(
      _Ptr,
      Uint8,
      Int32,
      Uint32,
      Uint32,
      Pointer<Float>,
      Uint32,
      Pointer<Float>,
      Uint32,
      Uint8,
      Uint8,
      Uint8,
      Float,
    );
typedef _ListenerGamepadDart =
    void Function(
      _Ptr,
      int,
      int,
      int,
      int,
      Pointer<Float>,
      int,
      Pointer<Float>,
      int,
      int,
      int,
      int,
      double,
    );
final _ListenerGamepadDart _hostListenerGamepad = _nativeLib
    .lookup<NativeFunction<_ListenerGamepadNative>>(
      'riveScriptedHostListenerGamepad',
    )
    .asFunction();

final int Function(_Ptr, Pointer<Utf8>, int, double, Pointer<Utf8>, int, int)
_hostDataConvert = _nativeLib
    .lookup<
      NativeFunction<
        Uint8 Function(
          _Ptr,
          Pointer<Utf8>,
          Uint8,
          Float,
          Pointer<Utf8>,
          Uint8,
          Int32,
        )
      >
    >('riveScriptedHostDataConvert')
    .asFunction();
final double Function(_Ptr) _hostConvertNumber = _nativeLib
    .lookup<NativeFunction<Float Function(_Ptr)>>(
      'riveScriptedHostConvertNumber',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _hostConvertString = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveScriptedHostConvertString',
    )
    .asFunction();
final bool Function(_Ptr) _hostConvertBoolean = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>(
      'riveScriptedHostConvertBoolean',
    )
    .asFunction();
final int Function(_Ptr) _hostConvertColor = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr)>>(
      'riveScriptedHostConvertColor',
    )
    .asFunction();

typedef _PathEffectNative =
    _Ptr Function(
      _Ptr,
      _Ptr,
      _Ptr,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Uint32,
      Float,
      Float,
      Uint32,
    );
typedef _PathEffectDart =
    _Ptr Function(
      _Ptr,
      _Ptr,
      _Ptr,
      int,
      int,
      int,
      int,
      int,
      double,
      double,
      int,
    );
final _PathEffectDart _hostPathEffect = _nativeLib
    .lookup<NativeFunction<_PathEffectNative>>('riveScriptedHostPathEffect')
    .asFunction();

typedef _NodeReadNative = Void Function(Uint32, Pointer<Float>);
typedef _NodeSetNative = Void Function(Uint32, Uint32, Float, Float);
typedef _NodePathNative = _Ptr Function(Uint32);
typedef _NodeParentNative = Uint32 Function(Uint32);
typedef _NodeChildrenNative = Uint32 Function(Uint32, Pointer<Uint32>, Uint32);
typedef _InitNodeCallbacksNative =
    Void Function(
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeSetNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodePathNative>>,
      Pointer<NativeFunction<_NodeParentNative>>,
      Pointer<NativeFunction<_NodeChildrenNative>>,
    );
typedef _InitNodeCallbacksDart =
    void Function(
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeSetNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
      Pointer<NativeFunction<_NodePathNative>>,
      Pointer<NativeFunction<_NodeParentNative>>,
      Pointer<NativeFunction<_NodeChildrenNative>>,
    );
// Null on a native lib built before it, whose path effects get no node.
final _InitNodeCallbacksDart? _initNodeCallbacks =
    _nativeLib.providesSymbol('riveWasmInitNodeCallbacks')
    ? _nativeLib
          .lookup<NativeFunction<_InitNodeCallbacksNative>>(
            'riveWasmInitNodeCallbacks',
          )
          .asFunction()
    : null;

// Null on a native lib built before it, where no NodeRef reads a node.
final void Function(Pointer<NativeFunction<_NodeParentNative>>)?
_initNodeResolveRefCallback =
    _nativeLib.providesSymbol('riveWasmInitNodeResolveRefCallback')
    ? _nativeLib
          .lookup<
            NativeFunction<
              Void Function(Pointer<NativeFunction<_NodeParentNative>>)
            >
          >('riveWasmInitNodeResolveRefCallback')
          .asFunction()
    : null;

typedef _NodeNameNative = Uint32 Function(Uint32, Pointer<Uint8>, Uint32);
typedef _NodeFindNative = Uint32 Function(Uint32, Pointer<Utf8>, Uint32);
typedef _InitNodeQueryCallbacksNative =
    Void Function(
      Pointer<NativeFunction<_NodeNameNative>>,
      Pointer<NativeFunction<_NodeFindNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
    );
typedef _InitNodeQueryCallbacksDart =
    void Function(
      Pointer<NativeFunction<_NodeNameNative>>,
      Pointer<NativeFunction<_NodeFindNative>>,
      Pointer<NativeFunction<_NodeReadNative>>,
    );
// Null on a native lib built before them, whose nodes have no names.
final _InitNodeQueryCallbacksDart? _initNodeQueryCallbacks =
    _nativeLib.providesSymbol('riveWasmInitNodeQueryCallbacks')
    ? _nativeLib
          .lookup<NativeFunction<_InitNodeQueryCallbacksNative>>(
            'riveWasmInitNodeQueryCallbacks',
          )
          .asFunction()
    : null;

// Null on a native lib built before it, whose nodes read no box.
final void Function(Pointer<NativeFunction<_NodeReadNative>>)?
    _initNodeBoundsCallback =
    _nativeLib.providesSymbol('riveWasmInitNodeBoundsCallback')
        ? _nativeLib
            .lookup<
                NativeFunction<
                    Void Function(Pointer<NativeFunction<_NodeReadNative>>)>>(
              'riveWasmInitNodeBoundsCallback',
            )
            .asFunction()
        : null;

bool _nodeCallbacksInstalled = false;

void setWasmNodeRefSource(WasmNodeSource? source) {
  WasmNodeSources.nodeRefs = source;
  if (source != null) {
    _installNodeCallbacks();
  }
}

void _installNodeCallbacks() {
  if (_nodeCallbacksInstalled) {
    return;
  }
  _nodeCallbacksInstalled = true;
  _initNodeCallbacks?.call(
    Pointer.fromFunction<_NodeReadNative>(_nodeTransform),
    Pointer.fromFunction<_NodeReadNative>(_nodeWorldTransform),
    Pointer.fromFunction<_NodeSetNative>(_nodeSet),
    Pointer.fromFunction<_NodeReadNative>(_nodeSetWorldTransform),
    Pointer.fromFunction<_NodeReadNative>(_nodeDecompose),
    Pointer.fromFunction<_NodePathNative>(_nodePath),
    Pointer.fromFunction<_NodeParentNative>(_nodeParent, 0),
    Pointer.fromFunction<_NodeChildrenNative>(_nodeChildren, 0),
  );
  _initNodeResolveRefCallback?.call(
    Pointer.fromFunction<_NodeParentNative>(_nodeResolveRef, 0),
  );
  _initNodeQueryCallbacks?.call(
    Pointer.fromFunction<_NodeNameNative>(_nodeName, 0),
    Pointer.fromFunction<_NodeFindNative>(_nodeFind, 0),
    Pointer.fromFunction<_NodeReadNative>(_nodeArtboardMetrics),
  );
  _initNodeBoundsCallback?.call(
    Pointer.fromFunction<_NodeReadNative>(_nodeBounds),
  );
}

int _nodeResolveRef(int ref) => WasmNodeSources.resolveRef(ref);

void _nodeTransform(int node, Pointer<Float> out) =>
    WasmNodeSources.transform(node, out.asTypedList(5));

void _nodeWorldTransform(int node, Pointer<Float> out) =>
    WasmNodeSources.worldTransform(node, out.asTypedList(6));

void _nodeSet(int node, int field, double v0, double v1) =>
    WasmNodeSources.set(node, field, v0, v1);

void _nodeSetWorldTransform(int node, Pointer<Float> values) =>
    WasmNodeSources.setWorldTransform(node, values.asTypedList(6));

void _nodeDecompose(int node, Pointer<Float> world) =>
    WasmNodeSources.decompose(node, world.asTypedList(6));

_Ptr _nodePath(int node) {
  final path = WasmNodeSources.path(node);
  return path is FFIRenderPath ? path.pointer : nullptr;
}

int _nodeParent(int node) => WasmNodeSources.parent(node);

int _nodeChildren(int node, Pointer<Uint32> out, int outCount) {
  final ids = WasmNodeSources.children(node);
  if (ids.length <= outCount) {
    out.asTypedList(outCount).setAll(0, ids);
  }
  return ids.length;
}

// Retrying: the full length every time, the bytes only when they fit.
int _nodeName(int node, Pointer<Uint8> out, int outCount) {
  final bytes = utf8.encode(WasmNodeSources.name(node));
  if (bytes.length <= outCount && bytes.isNotEmpty) {
    out.asTypedList(outCount).setAll(0, bytes);
  }
  return bytes.length;
}

int _nodeFind(int node, Pointer<Utf8> name, int length) =>
    WasmNodeSources.find(node, name.toDartString(length: length));

void _nodeArtboardMetrics(int node, Pointer<Float> out) =>
    WasmNodeSources.artboardMetrics(node, out.asTypedList(6));

void _nodeBounds(int node, Pointer<Float> out) =>
    WasmNodeSources.bounds(node, out.asTypedList(4));

final bool Function(_Ptr, Pointer<Utf8>, Pointer<Float>, int, Pointer<Float>)
_hostNumberMethod = _nativeLib
    .lookup<
      NativeFunction<
        Bool Function(
          _Ptr,
          Pointer<Utf8>,
          Pointer<Float>,
          Uint32,
          Pointer<Float>,
        )
      >
    >('riveScriptedHostNumberMethod')
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>) _hostBooleanMethod = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>)>>(
      'riveScriptedHostBooleanMethod',
    )
    .asFunction();
final void Function(_Ptr, double, double) _hostLayoutResize = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Float, Float)>>(
      'riveScriptedHostLayoutResize',
    )
    .asFunction();
final bool Function(_Ptr, Pointer<Float>) _hostLayoutMeasure = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Float>)>>(
      'riveScriptedHostLayoutMeasure',
    )
    .asFunction();

bool get wasmScriptingAvailableNative =>
    _nativeLib.providesSymbol('riveWasmVMBoot');

WasmVMBoot bootWasmScriptingVM(Uint8List module, Factory riveFactory) {
  final bytes = malloc.allocate<Uint8>(module.length);
  bytes.asTypedList(module.length).setAll(0, module);
  final vm = WasmScriptingVMFFI._();
  final pointer = _vmBoot(
    bytes,
    module.length,
    (riveFactory as FFIFactory).pointer,
    vm._callback!.nativeFunction,
  );
  malloc.free(bytes);
  if (pointer == nullptr) {
    vm._closeCallback();
    return WasmVMBoot(error: _vmBootError().toDartString());
  }
  vm._pointer = pointer;
  return WasmVMBoot(vm: vm);
}

void pollWasmAsyncWorkNative() => _pollAsyncWork();

bool hasPendingWasmAsyncWorkNative() => _hasPendingAsyncWork?.call() ?? false;

void setDefaultWasmExecutionTimeoutNative(int timeoutMs) =>
    _setDefaultExecutionTimeout?.call(timeoutMs);

void requireWasmBoundsNative(bool on) {
  if (wasmScriptingAvailableNative) {
    _requireBounds(on ? 1 : 0);
  }
}

void configureWasmAotNative(String wamrcPath, String cacheDir) {
  final configureAot = _configureAot;
  if (configureAot == null) {
    return;
  }
  final wamrc = wamrcPath.toNativeUtf8();
  final cache = cacheDir.toNativeUtf8();
  configureAot(wamrc, cache);
  malloc.free(wamrc);
  malloc.free(cache);
}

class WasmScriptingVMFFI extends WasmScriptingVM implements RiveFFIReference {
  _Ptr _pointer = nullptr;
  NativeCallable<Void Function()>? _callback;
  bool _adopted = false;
  final _bufferedEntries = <ConsoleEntry>[];

  // Must be .listener (async): the callback fires from inside a module call.
  WasmScriptingVMFFI._() {
    _callback = NativeCallable<Void Function()>.listener(
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      consoleHasData.notifyListeners,
    );
  }

  void _closeCallback() {
    _callback?.close();
    _callback = null;
  }

  @override
  Pointer<Void> get pointer => _pointer;

  @override
  bool get isDisposed => _pointer == nullptr;

  /// Called by the file that takes ownership.
  void markAdopted() => _adopted = true;

  bool _readNativeConsole(List<ConsoleEntry> entries) {
    if (isDisposed) {
      return false;
    }
    final size = _vmConsoleSize(_pointer);
    if (size == 0) {
      return false;
    }
    final data = _vmConsoleData(_pointer).asTypedList(size);
    final reader = BinaryReader.fromList(Uint8List.fromList(data));
    _vmConsoleClear(_pointer);
    return readConsoleEntries(reader, entries);
  }

  @override
  bool readConsole(List<ConsoleEntry> entries) {
    bool read = _bufferedEntries.isNotEmpty;
    if (read) {
      entries.addAll(_bufferedEntries);
      _bufferedEntries.clear();
    }
    return _readNativeConsole(entries) || read;
  }

  @override
  void writeConsole(ConsoleEntry entry) {
    _readNativeConsole(_bufferedEntries);
    _bufferedEntries.add(entry);
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    consoleHasData.notifyListeners();
  }

  @override
  String get lastError =>
      isDisposed ? '' : _vmLastError(_pointer).toDartString();

  @override
  WasmExecutionTier get executionTier {
    final executionTier = _vmExecutionTier;
    return isDisposed || executionTier == null
        ? WasmExecutionTier.interp
        : WasmExecutionTier.values[executionTier(_pointer)];
  }

  @override
  void displayScale(double scale) {
    if (!isDisposed) {
      _vmDisplayScale(_pointer, scale);
    }
  }

  @override
  void setExecutionTimeout(int timeoutMs) {
    if (!isDisposed) {
      _vmSetExecutionTimeout(_pointer, timeoutMs);
    }
  }

  @override
  void allowFetch(bool allowed) {
    if (!isDisposed) {
      _vmAllowFetch?.call(_pointer, allowed ? 1 : 0);
    }
  }

  @override
  void serveInputBytes(
    Uint8List? Function(String objectId, String path)? provider,
  ) {
    final serve = _vmServeInputBytes;
    if (isDisposed || serve == null) {
      return;
    }
    if (provider == null) {
      _inputBytesProviders.remove(_pointer.address);
      serve(_pointer, 0);
      return;
    }
    if (!_inputBytesCallbackInstalled) {
      _inputBytesCallbackInstalled = true;
      _initInputBytesCallback?.call(
        Pointer.fromFunction<_InputBytesNative>(_inputBytes, 0),
      );
    }
    _inputBytesProviders[_pointer.address] = provider;
    serve(_pointer, 1);
  }

  @override
  void registerShaderRstb(String name, Uint8List bytes) {
    if (isDisposed) {
      return;
    }
    final nameNative = name.toNativeUtf8();
    final bytesNative = malloc.allocate<Uint8>(bytes.length);
    bytesNative.asTypedList(bytes.length).setAll(0, bytes);
    _vmRegisterShaderRstb(_pointer, nameNative, bytesNative, bytes.length);
    malloc.free(bytesNative);
    malloc.free(nameNative);
  }

  @override
  ScriptHookResult runScriptHook(ScriptHook hook, Uint8List request) {
    if (isDisposed || request.isEmpty) {
      return (status: hookMissing, bytes: Uint8List(0));
    }
    final native = malloc.allocate<Uint8>(request.length);
    native.asTypedList(request.length).setAll(0, request);
    final status = _vmRunHook(_pointer, hook.index, native, request.length);
    malloc.free(native);
    return (
      status: status,
      bytes: status <= 0
          ? Uint8List(0)
          : Uint8List.fromList(_vmExported().asTypedList(status)),
    );
  }

  @override
  bool hasShaderRstb(String name) {
    if (isDisposed) {
      return false;
    }
    final nameNative = name.toNativeUtf8();
    final has = _vmHasShaderRstb(_pointer, nameNative);
    malloc.free(nameNative);
    return has;
  }

  @override
  void setPlaying(bool playing) {
    if (!isDisposed) {
      _vmSetPlaying(_pointer, playing ? 1 : 0);
    }
  }

  @override
  void dispose() {
    if (isDisposed) {
      return;
    }
    if (_adopted) {
      _vmReleaseConsole(_pointer);
    } else {
      _vmDelete(_pointer);
    }
    _pointer = nullptr;
    _closeCallback();
  }
}

ScriptedHost? makeScriptedHost(File file, int protocol) {
  final pointer = _hostCreate((file as FFIRiveFile).pointer, protocol);
  if (pointer == nullptr) {
    return null;
  }
  return ScriptedHostFFI._(pointer);
}

T _withUtf8<T>(String value, T Function(Pointer<Utf8>) body) {
  final native = value.toNativeUtf8(allocator: calloc);
  try {
    return body(native);
  } finally {
    calloc.free(native);
  }
}

T _withFloats<T>(List<double> values, T Function(Pointer<Float>, int) body) {
  final native = calloc.allocate<Float>(
    values.isEmpty ? sizeOf<Float>() : values.length * sizeOf<Float>(),
  );
  try {
    native.asTypedList(values.isEmpty ? 1 : values.length).setAll(0, values);
    return body(native, values.length);
  } finally {
    calloc.free(native);
  }
}

class ScriptedHostFFI extends ScriptedHost {
  _Ptr _pointer;
  ScriptedHostFFI._(this._pointer);

  // The key the source lent by setStageNodes is registered under, 0 for none.
  int _stageNodesKey = 0;

  @override
  void dispose() {
    if (_pointer == nullptr) {
      return;
    }
    _hostDelete(_pointer);
    _pointer = nullptr;
    WasmNodeSources.unregister(_stageNodesKey);
    _stageNodesKey = 0;
  }

  @override
  void setStageNodes(
    Factory factory,
    WasmNodeSource? nodes, {
    int artboard = 0,
    int self = 0,
  }) {
    final setStageNodes = _hostSetStageNodes;
    if (_pointer == nullptr || setStageNodes == null) {
      return;
    }
    WasmNodeSources.unregister(_stageNodesKey);
    _stageNodesKey = 0;
    if (nodes != null) {
      _installNodeCallbacks();
      _stageNodesKey = WasmNodeSources.register(nodes);
    }
    setStageNodes(
      _pointer,
      (factory as FFIFactory).pointer,
      WasmNodeSources.encode(_stageNodesKey, artboard),
      WasmNodeSources.encode(_stageNodesKey, self),
    );
  }

  @override
  void setDataContext(InternalDataContext? dataContext) => _hostSetDataContext(
    _pointer,
    dataContext == null
        ? nullptr
        : (dataContext as FFIRiveInternalDataContext).pointer,
  );

  @override
  void setImplementedMethods(int bits) =>
      _hostSetImplementedMethods(_pointer, bits);

  @override
  bool instantiate(String moduleName) =>
      _withUtf8(moduleName, (name) => _hostInstantiate(_pointer, name));

  @override
  bool userInit() => _hostUserInit(_pointer);

  @override
  bool get isActive => _pointer != nullptr && _hostActive(_pointer);

  @override
  bool takeNeedsUpdate() => _hostTakeNeedsUpdate(_pointer);

  @override
  bool takeDisplayScaleChanged() => _hostTakeDisplayScaleChanged(_pointer);

  @override
  bool advance(double elapsedSeconds) => _hostAdvance(_pointer, elapsedSeconds);

  @override
  void update() => _hostUpdate(_pointer);

  @override
  void trigger(String name) =>
      _withUtf8(name, (native) => _hostTrigger(_pointer, native));

  @override
  void setNumberInput(String name, double value) =>
      _withUtf8(name, (native) => _hostSetNumberInput(_pointer, native, value));

  @override
  void setIntegerInput(String name, int value) => _withUtf8(
    name,
    (native) => _hostSetIntegerInput(_pointer, native, value),
  );

  @override
  void setBooleanInput(String name, bool value) => _withUtf8(
    name,
    (native) => _hostSetBooleanInput(_pointer, native, value ? 1 : 0),
  );

  @override
  void setStringInput(String name, String value) => _withUtf8(
    name,
    (native) =>
        _withUtf8(value, (text) => _hostSetStringInput(_pointer, native, text)),
  );

  @override
  void setBytesInput(String name, Uint8List bytes) => _withUtf8(
    name,
    (native) => _withBytes(
      bytes,
      (data, length) => _hostSetBytesInput(_pointer, native, data, length),
    ),
  );

  @override
  void setVectorInput(String name, double x, double y, double z) => _withUtf8(
    name,
    (native) => _hostSetVectorInput(_pointer, native, x, y, z),
  );

  @override
  void setViewModelInput(String name, InternalViewModelInstanceValue value) =>
      _withUtf8(
        name,
        (native) => _hostSetViewModelInput(
          _pointer,
          native,
          Pointer<Void>.fromAddress(value.instancePointerAddress),
        ),
      );

  @override
  void setNodeRefInput(String name, int id) {
    final setter = _hostSetNodeRefInput;
    if (setter == null) {
      return;
    }
    _withUtf8(name, (native) => setter(_pointer, native, id));
  }

  @override
  void setArtboardInput(String name, Artboard artboard) => _withUtf8(
    name,
    (native) => _hostSetArtboardInput(
      _pointer,
      native,
      (artboard as FFIRiveArtboard).pointer,
    ),
  );

  @override
  void draw(Renderer renderer) =>
      _hostDraw(_pointer, (renderer as RiveFFIReference).pointer);

  @override
  HitResult? pointerEvent(
    String method,
    int pointerId,
    Vec2D localPosition, {
    required int hitType,
    required double timeStamp,
  }) {
    final result = _withUtf8(
      method,
      (native) => _hostPointerEvent(
        _pointer,
        native,
        pointerId,
        localPosition.x,
        localPosition.y,
        hitType,
        timeStamp,
      ),
    );
    return result == 0 ? null : HitResult.values[result - 1];
  }

  @override
  bool keyboardEvent(int key, int modifiers, bool isPressed, bool isRepeat) =>
      _hostKeyboardEvent(
        _pointer,
        key,
        modifiers,
        isPressed ? 1 : 0,
        isRepeat ? 1 : 0,
      );

  @override
  bool textEvent(String text) =>
      _withUtf8(text, (native) => _hostTextEvent(_pointer, native));

  @override
  bool gamepadEvent(String method, GamepadWire gamepad) => _withUtf8(
    method,
    (native) => _withFloats(
      gamepad.buttonValues,
      (buttons, buttonCount) => _withFloats(
        gamepad.axes,
        (axes, axisCount) => _hostGamepadEvent(
          _pointer,
          native,
          gamepad.kind,
          gamepad.deviceId,
          gamepad.buttonMask & 0xFFFFFFFF,
          (gamepad.buttonMask >> 32) & 0xFFFFFFFF,
          buttons,
          buttonCount,
          axes,
          axisCount,
          gamepad.mapping,
          gamepad.changeKind,
          gamepad.changeIndex,
          gamepad.changeValue,
        ),
      ),
    ),
  );

  @override
  HitResult listenerPointer(
    int pointerId,
    Vec2D position,
    Vec2D previousPosition,
    int hitType,
    double timeStamp,
  ) =>
      HitResult.values[_hostListenerPointer(
        _pointer,
        pointerId,
        position.x,
        position.y,
        previousPosition.x,
        previousPosition.y,
        hitType,
        timeStamp,
      )];

  @override
  HitResult listenerKeyboard(
    int key,
    int modifiers,
    bool isPressed,
    bool isRepeat,
  ) =>
      HitResult.values[_hostListenerKeyboard(
        _pointer,
        key,
        modifiers,
        isPressed ? 1 : 0,
        isRepeat ? 1 : 0,
      )];

  @override
  HitResult listenerTextInput(String text) =>
      HitResult.values[_withUtf8(
        text,
        (native) => _hostListenerTextInput(_pointer, native),
      )];

  @override
  void listenerFocus(bool isFocus) =>
      _hostListenerFocus(_pointer, isFocus ? 1 : 0);

  @override
  void listenerReportedEvent(double delaySeconds) =>
      _hostListenerReportedEvent(_pointer, delaySeconds);

  @override
  void listenerViewModelChange() => _hostListenerViewModelChange(_pointer);

  @override
  void listenerNone() => _hostListenerNone(_pointer);

  @override
  void listenerGamepad(GamepadWire gamepad) => _withFloats(
    gamepad.buttonValues,
    (buttons, buttonCount) => _withFloats(
      gamepad.axes,
      (axes, axisCount) => _hostListenerGamepad(
        _pointer,
        gamepad.kind,
        gamepad.deviceId,
        gamepad.buttonMask & 0xFFFFFFFF,
        (gamepad.buttonMask >> 32) & 0xFFFFFFFF,
        buttons,
        buttonCount,
        axes,
        axisCount,
        gamepad.mapping,
        gamepad.changeKind,
        gamepad.changeIndex,
        gamepad.changeValue,
      ),
    ),
  );

  @override
  ScriptDataResult dataConvert(
    String method,
    ScriptDataKind kind, {
    double number = 0,
    String text = '',
    bool boolean = false,
    int color = 0,
  }) {
    final resultKind = _withUtf8(
      method,
      (native) => _withUtf8(
        text,
        (nativeText) => _hostDataConvert(
          _pointer,
          native,
          kind.index,
          number,
          nativeText,
          boolean ? 1 : 0,
          color,
        ),
      ),
    );
    return switch (ScriptDataKind.values[resultKind]) {
      ScriptDataKind.number => ScriptDataResult(
        kind: ScriptDataKind.number,
        number: _hostConvertNumber(_pointer),
      ),
      ScriptDataKind.string => ScriptDataResult(
        kind: ScriptDataKind.string,
        string: _hostConvertString(_pointer).toDartString(),
      ),
      ScriptDataKind.boolean => ScriptDataResult(
        kind: ScriptDataKind.boolean,
        boolean: _hostConvertBoolean(_pointer),
      ),
      ScriptDataKind.color => ScriptDataResult(
        kind: ScriptDataKind.color,
        color: _hostConvertColor(_pointer),
      ),
      ScriptDataKind.none => const ScriptDataResult(),
    };
  }

  @override
  RenderPath? pathEffect(
    Factory factory,
    RenderPath source,
    PathEffectPaint paint, {
    WasmNodeSource? nodes,
    int shape = 0,
  }) {
    if (nodes != null) {
      _installNodeCallbacks();
    }
    final key = nodes == null ? 0 : WasmNodeSources.register(nodes);
    final Pointer<Void> result;
    try {
      result = _hostPathEffect(
        _pointer,
        (factory as FFIFactory).pointer,
        (source as FFIRenderPath).pointer,
        paint.isStroke ? 1 : 0,
        paint.cap,
        paint.join,
        paint.blendMode,
        paint.color,
        paint.thickness,
        paint.feather,
        WasmNodeSources.encode(key, shape),
      );
    } finally {
      WasmNodeSources.unregister(key);
    }
    if (result == nullptr) {
      return null;
    }
    return FFIRenderPath.fromPointer(factory, result);
  }

  @override
  double? numberMethod(String name, List<double> args) {
    final out = calloc.allocate<Float>(sizeOf<Float>());
    try {
      final ok = _withUtf8(
        name,
        (native) => _withFloats(
          args,
          (values, count) =>
              _hostNumberMethod(_pointer, native, values, count, out),
        ),
      );
      return ok ? out.value : null;
    } finally {
      calloc.free(out);
    }
  }

  @override
  bool booleanMethod(String name) =>
      _withUtf8(name, (native) => _hostBooleanMethod(_pointer, native));

  @override
  void layoutResize(double width, double height) =>
      _hostLayoutResize(_pointer, width, height);

  @override
  Vec2D? layoutMeasure() {
    final out = calloc.allocate<Float>(2 * sizeOf<Float>());
    try {
      if (!_hostLayoutMeasure(_pointer, out)) {
        return null;
      }
      return Vec2D.fromValues(out[0], out[1]);
    } finally {
      calloc.free(out);
    }
  }
}

// ---- editor views ----------------------------------------------------------

final _Ptr Function(_Ptr) _emCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveEditorModuleCreate')
    .asFunction();
final void Function(_Ptr) _emDelete = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveEditorModuleDelete')
    .asFunction();
final void Function(_Ptr, _Ptr) _emSetFile = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>(
      'riveEditorModuleSetFile',
    )
    .asFunction();
final void Function(_Ptr, _Ptr) _emSetHostFile = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>(
      'riveEditorModuleSetHostFile',
    )
    .asFunction();
final void Function(_Ptr) _evDelete = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveEditorViewDelete')
    .asFunction();
final bool Function(_Ptr) _evHasView = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveEditorViewHasView')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _evStatus = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveEditorViewStatus',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _evSetSurfaces = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveEditorViewSetSurfaces',
    )
    .asFunction();
final double Function(_Ptr, double, double) _evMeasure = _nativeLib
    .lookup<NativeFunction<Float Function(_Ptr, Float, Float)>>(
      'riveEditorViewMeasure',
    )
    .asFunction();
final double Function(_Ptr) _evMeasuredHeight = _nativeLib
    .lookup<NativeFunction<Float Function(_Ptr)>>(
      'riveEditorViewMeasuredHeight',
    )
    .asFunction();
final void Function(_Ptr, double, double) _evResize = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Float, Float)>>(
      'riveEditorViewResize',
    )
    .asFunction();
final bool Function(_Ptr, double) _evAdvance = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Float)>>('riveEditorViewAdvance')
    .asFunction();
final void Function(_Ptr, _Ptr) _evDraw = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, _Ptr)>>('riveEditorViewDraw')
    .asFunction();
final bool Function(_Ptr, int, int, double, double, int, int) _evPointer =
    _nativeLib
        .lookup<
          NativeFunction<
            Bool Function(_Ptr, Uint8, Int32, Float, Float, Int32, Uint32)
          >
        >('riveEditorViewPointer')
        .asFunction();
final void Function(_Ptr, int, double, double, double, double) _evScroll =
    _nativeLib
        .lookup<
          NativeFunction<Void Function(_Ptr, Int32, Float, Float, Float, Float)>
        >('riveEditorViewScroll')
        .asFunction();
final bool Function(_Ptr, int, int, bool, bool) _evKey = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Int32, Int32, Bool, Bool)>>(
      'riveEditorViewKey',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _evText = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveEditorViewText',
    )
    .asFunction();
final void Function(_Ptr, bool) _evEditDone = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Bool)>>('riveEditorViewEditDone')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_evEditCreated = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveEditorViewEditCreated',
    )
    .asFunction();
final void Function(_Ptr) _evTick = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveEditorViewTick')
    .asFunction();
final bool Function(_Ptr) _evTakeRedraw = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveEditorViewTakeRedraw')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _evTakeUrl = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveEditorViewTakeUrl',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _evTakeCopy = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveEditorViewTakeCopy',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _evTakeSelect = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveEditorViewTakeSelect',
    )
    .asFunction();
final bool Function(_Ptr) _evTakePaste = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveEditorViewTakePaste')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _evTakeCursor = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveEditorViewTakeCursor',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _evPasted = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveEditorViewPasted',
    )
    .asFunction();
final int Function(_Ptr) _evFields = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr)>>('riveEditorViewFields')
    .asFunction();
final int Function(_Ptr) _evFieldsVersion = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr)>>('riveEditorViewFieldsVersion')
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int, int) _evFieldInfo = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32, Int32)>>(
      'riveEditorViewFieldInfo',
    )
    .asFunction();
final int Function(_Ptr, int) _evFieldHintCount = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr, Int32)>>(
      'riveEditorViewFieldHintCount',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int, int, bool) _evFieldHint = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32, Int32, Bool)>>(
      'riveEditorViewFieldHint',
    )
    .asFunction();
final int Function(_Ptr, int) _evFieldBinding = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr, Int32)>>(
      'riveEditorViewFieldBinding',
    )
    .asFunction();
final double Function(_Ptr, int) _evFieldValue = _nativeLib
    .lookup<NativeFunction<Double Function(_Ptr, Int32)>>(
      'riveEditorViewFieldValue',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int) _evFieldString = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32)>>(
      'riveEditorViewFieldString',
    )
    .asFunction();
final void Function(_Ptr, int, double) _evSetField = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Int32, Double)>>(
      'riveEditorViewSetField',
    )
    .asFunction();
final void Function(_Ptr, int, Pointer<Utf8>) _evSetFieldString = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Int32, Pointer<Utf8>)>>(
      'riveEditorViewSetFieldString',
    )
    .asFunction();
final void Function(_Ptr, int, int) _evFieldGesture = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Int32, Int32)>>(
      'riveEditorViewFieldGesture',
    )
    .asFunction();

final int Function() _editorApiVersion = _nativeLib
    .lookup<NativeFunction<Int32 Function()>>('riveEditorApiVersion')
    .asFunction();
final int Function() _editorApiMinimum = _nativeLib
    .lookup<NativeFunction<Int32 Function()>>('riveEditorApiMinimum')
    .asFunction();

int get editorApiVersionNative => _editorApiVersion();
int get editorApiMinimumNative => _editorApiMinimum();

EditorModule? makeEditorModuleNative(WasmScriptingVM vm) {
  final native = vm as WasmScriptingVMFFI;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _emCreate(native.pointer);
  if (pointer == nullptr) {
    return null;
  }
  // The module owns the VM from here on; Dart keeps its console.
  native.markAdopted();
  return EditorModuleFFI._(pointer);
}

FormatView? makeFormatViewNative(EditorModule module) {
  final native = module as EditorModuleFFI;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _fvCreate(native._pointer);
  return pointer == nullptr ? null : FormatViewFFI._(pointer);
}

ObjectView? makeObjectViewNative(EditorModule module) {
  final native = module as EditorModuleFFI;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _ovCreate(native._pointer);
  return pointer == nullptr ? null : ObjectViewFFI._(pointer);
}

StageView? makeStageViewNative(EditorModule module) {
  final native = module as EditorModuleFFI;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _svCreate(native._pointer);
  return pointer == nullptr ? null : StageViewFFI._(pointer);
}

PopoutView? makePopoutViewNative(EditorModule module) {
  final native = module as EditorModuleFFI;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _pvCreate(native._pointer);
  return pointer == nullptr ? null : PopoutViewFFI._(pointer);
}

class EditorModuleFFI extends EditorModule {
  _Ptr _pointer;
  EditorModuleFFI._(this._pointer);

  @override
  bool get isDisposed => _pointer == nullptr;

  @override
  void dispose() {
    if (isDisposed) {
      return;
    }
    _emDelete(_pointer);
    _pointer = nullptr;
  }

  @override
  void setFile(File? file) {
    if (!isDisposed) {
      _emSetFile(
        _pointer,
        file == null ? nullptr : (file as FFIRiveFile).pointer,
      );
    }
  }

  @override
  void setHostFile(File? file) {
    if (!isDisposed) {
      _emSetHostFile(
        _pointer,
        file == null ? nullptr : (file as FFIRiveFile).pointer,
      );
    }
  }
}

T _withBytes<T>(Uint8List bytes, T Function(Pointer<Uint8>, int) body) {
  final native = calloc.allocate<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  try {
    native.asTypedList(bytes.isEmpty ? 1 : bytes.length).setAll(0, bytes);
    return body(native, bytes.length);
  } finally {
    calloc.free(native);
  }
}

mixin EditorViewFFI on EditorView {
  _Ptr _pointer = nullptr;

  bool get _live => _pointer != nullptr;

  @override
  void dispose() {
    if (!_live) {
      return;
    }
    _evDelete(_pointer);
    _pointer = nullptr;
  }

  @override
  bool get hasView => _live && _evHasView(_pointer);

  @override
  bool hitTest(double x, double y) => _live && _evHitTest(_pointer, x, y);

  @override
  String get status => _live ? _evStatus(_pointer).toDartString() : '';

  @override
  void resize(double width, double height) {
    if (_live) {
      _evResize(_pointer, width, height);
    }
  }

  @override
  void setSurfaces(List<String> surfaces) {
    if (_live) {
      _withUtf8(surfaces.join('\n'), (names) {
        _evSetSurfaces(_pointer, names);
        return true;
      });
    }
  }

  @override
  ({double width, double height}) measure(double width, double height) {
    if (!_live) {
      return (width: 0, height: 0);
    }
    final measuredWidth = _evMeasure(_pointer, width, height);
    return (width: measuredWidth, height: _evMeasuredHeight(_pointer));
  }

  @override
  bool advance(double seconds) => _live && _evAdvance(_pointer, seconds);

  @override
  void draw(Renderer renderer) {
    if (_live) {
      _evDraw(_pointer, (renderer as RiveFFIReference).pointer);
    }
  }

  @override
  bool pointer(
    int kind,
    int pointerId,
    double x,
    double y, {
    int button = 0,
    int modifiers = 0,
  }) => _live && _evPointer(_pointer, kind, pointerId, x, y, button, modifiers);

  @override
  void scroll(int pointerId, double x, double y, double dx, double dy) {
    if (_live) {
      _evScroll(_pointer, pointerId, x, y, dx, dy);
    }
  }

  @override
  bool key(
    int key,
    int modifiers, {
    required bool isPressed,
    bool isRepeat = false,
  }) => _live && _evKey(_pointer, key, modifiers, isPressed, isRepeat);

  @override
  void text(String text) {
    if (_live) {
      _withUtf8(text, (native) => _evText(_pointer, native));
    }
  }

  @override
  void editDone(bool applied) {
    if (_live) {
      _evEditDone(_pointer, applied);
    }
  }

  @override
  void editCreated(String editId, String id) {
    if (_live) {
      _withUtf8(
        editId,
        (temp) => _withUtf8(id, (real) {
          _evEditCreated(_pointer, temp, real);
        }),
      );
    }
  }

  @override
  void tick() {
    if (_live) {
      _evTick(_pointer);
    }
  }

  @override
  bool takeRedraw() => _live && _evTakeRedraw(_pointer);

  @override
  String takeUrl() => _live ? _evTakeUrl(_pointer).toDartString() : '';

  @override
  String? takeCopy() {
    if (!_live) {
      return null;
    }
    final text = _evTakeCopy(_pointer);
    return text == nullptr ? null : text.toDartString();
  }

  @override
  List<String>? takeSelect() {
    if (!_live) {
      return null;
    }
    final ids = _evTakeSelect(_pointer);
    if (ids == nullptr) {
      return null;
    }
    final text = ids.toDartString();
    return text.isEmpty ? const [] : text.split('\n');
  }

  @override
  bool takePasteRequest() => _live && _evTakePaste(_pointer);

  @override
  String? takeCursor() {
    if (!_live) {
      return null;
    }
    final name = _evTakeCursor(_pointer);
    return name == nullptr ? null : name.toDartString();
  }

  @override
  void pasted(String text) {
    if (_live) {
      _withUtf8(text, (native) {
        _evPasted(_pointer, native);
        return true;
      });
    }
  }

  @override
  List<EditorField> fields() {
    if (!_live) {
      return const [];
    }
    final count = _evFields(_pointer);
    return [
      for (var i = 0; i < count; i++)
        EditorField(
          name: _evFieldInfo(_pointer, i, 0).toDartString(),
          type: _evFieldInfo(_pointer, i, 1).toDartString(),
          label: _evFieldInfo(_pointer, i, 2).toDartString(),
          hints: [
            for (var h = 0; h < _evFieldHintCount(_pointer, i); h++)
              (
                _evFieldHint(_pointer, i, h, false).toDartString(),
                _evFieldHint(_pointer, i, h, true).toDartString(),
              ),
          ],
          bound: _evFieldBinding(_pointer, i) != 0,
          writable: _evFieldBinding(_pointer, i) == 2,
        ),
    ];
  }

  @override
  int get fieldsVersion => _live ? _evFieldsVersion(_pointer) : 0;

  @override
  double fieldValue(int index) => _live ? _evFieldValue(_pointer, index) : 0;

  @override
  String fieldText(int index) =>
      _live ? _evFieldString(_pointer, index).toDartString() : '';

  @override
  void setField(int index, double value) {
    if (_live) {
      _evSetField(_pointer, index, value);
    }
  }

  @override
  void setFieldText(int index, String text) {
    if (_live) {
      _withUtf8(text, (native) => _evSetFieldString(_pointer, index, native));
    }
  }

  @override
  void fieldGesture(int index, EditorFieldGesture phase) {
    if (_live) {
      _evFieldGesture(_pointer, index, phase.index);
    }
  }
}

// ---- format views ----------------------------------------------------------

final _Ptr Function(_Ptr) _fvCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveFormatViewCreate')
    .asFunction();
final bool Function(
  _Ptr,
  Pointer<Utf8>,
  Pointer<Utf8>,
  bool,
  Pointer<Uint8>,
  int,
  Pointer<Utf8>,
  Pointer<Utf8>,
)
_fvOpen = _nativeLib
    .lookup<
      NativeFunction<
        Bool Function(
          _Ptr,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Bool,
          Pointer<Uint8>,
          Uint32,
          Pointer<Utf8>,
          Pointer<Utf8>,
        )
      >
    >('riveFormatViewOpen')
    .asFunction();
final void Function(_Ptr, Pointer<Uint8>, int) _fvSetDocument = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Uint8>, Uint32)>>(
      'riveFormatViewSetDocument',
    )
    .asFunction();
final void Function(_Ptr) _fvProblemsBegin = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveFormatViewProblemsBegin')
    .asFunction();
final void Function(_Ptr, int, int, int, int, bool, Pointer<Utf8>)
_fvProblemsAdd = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(_Ptr, Uint32, Uint32, Uint32, Uint32, Bool, Pointer<Utf8>)
      >
    >('riveFormatViewProblemsAdd')
    .asFunction();
final void Function(_Ptr) _fvProblemsEnd = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveFormatViewProblemsEnd')
    .asFunction();
final bool Function(_Ptr) _fvTakeEdit = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveFormatViewTakeEdit')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _fvEditLabel = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveFormatViewEditLabel',
    )
    .asFunction();
final Pointer<Uint8> Function(_Ptr) _fvEditText = _nativeLib
    .lookup<NativeFunction<Pointer<Uint8> Function(_Ptr)>>(
      'riveFormatViewEditText',
    )
    .asFunction();
final int Function(_Ptr) _fvEditTextLength = _nativeLib
    .lookup<NativeFunction<Uint32 Function(_Ptr)>>(
      'riveFormatViewEditTextLength',
    )
    .asFunction();
final bool Function(_Ptr) _fvEditValid = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveFormatViewEditValid')
    .asFunction();

final _Ptr Function(_Ptr) _ovCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveObjectViewCreate')
    .asFunction();
final void Function(_Ptr) _ovObjectsBegin = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewObjectsBegin')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_ovObjectsAdd = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewObjectsAdd',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, double) _ovObjectsNumber = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Double)>>(
      'riveObjectViewObjectsNumber',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_ovObjectsText = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewObjectsText',
    )
    .asFunction();
final void Function(_Ptr, double, double, double, double) _ovObjectsBounds =
    _nativeLib
        .lookup<
          NativeFunction<Void Function(_Ptr, Double, Double, Double, Double)>
        >('riveObjectViewObjectsBounds')
        .asFunction();
final bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_ovOpenCommand = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewOpenCommand',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _ovSelected = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
        'riveObjectViewSelected')
    .asFunction();
final void Function(_Ptr) _ovObjectsAreFile = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewObjectsAreFile')
    .asFunction();
final void Function(_Ptr) _ovRunCommand = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewRunCommand')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _ovTakeWindow = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveObjectViewTakeWindow',
    )
    .asFunction();
final int Function(_Ptr, int) _ovEditKind = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr, Int32)>>(
      'riveObjectViewEditKind',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, int, double, Pointer<Utf8>)
_ovObjectsKey = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(_Ptr, Pointer<Utf8>, Int32, Double, Pointer<Utf8>)
      >
    >('riveObjectViewObjectsKey')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, double, int, double)
_ovTimeline = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Double, Int32, Double)>
    >('riveObjectViewTimeline')
    .asFunction();
final void Function(
  _Ptr,
  Pointer<Utf8>,
  Pointer<Utf8>,
  double,
  double,
  double,
  double,
)
_ovArtboard = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(
          _Ptr,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Double,
          Double,
          Double,
          Double,
        )
      >
    >('riveObjectViewArtboard')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _ovObjectsParent = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveObjectViewObjectsParent',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _ovObjectsScript = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveObjectViewObjectsScript',
    )
    .asFunction();
// A string input when the last argument is not null.
final void Function(_Ptr, Pointer<Utf8>, double, Pointer<Utf8>)
_ovObjectsInput = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Double, Pointer<Utf8>)>
    >('riveObjectViewObjectsInput')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_ovObjectsBind = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewObjectsBind',
    )
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, int, double, Pointer<Utf8>)
_ovObjectsInputKey = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(_Ptr, Pointer<Utf8>, Int32, Double, Pointer<Utf8>)
      >
    >('riveObjectViewObjectsInputKey')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)
_ovObjectsInputBind = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewObjectsInputBind',
    )
    .asFunction();
final double Function(_Ptr, int) _ovEditX = _nativeLib
    .lookup<NativeFunction<Double Function(_Ptr, Int32)>>('riveObjectViewEditX')
    .asFunction();
final double Function(_Ptr, int) _ovEditY = _nativeLib
    .lookup<NativeFunction<Double Function(_Ptr, Int32)>>('riveObjectViewEditY')
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>) _ovOpen = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewOpen',
    )
    .asFunction();
final void Function(_Ptr) _ovObjectsSend = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewObjectsSend')
    .asFunction();
final bool Function(_Ptr) _ovTakeEdit = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveObjectViewTakeEdit')
    .asFunction();
final Pointer<Utf8> Function(_Ptr) _ovEditLabel = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr)>>(
      'riveObjectViewEditLabel',
    )
    .asFunction();
final bool Function(_Ptr) _ovEditValid = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveObjectViewEditValid')
    .asFunction();
final int Function(_Ptr) _ovEditChanges = _nativeLib
    .lookup<NativeFunction<Int32 Function(_Ptr)>>('riveObjectViewEditChanges')
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int) _ovEditObject = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32)>>(
      'riveObjectViewEditObject',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int) _ovEditProperty = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32)>>(
      'riveObjectViewEditProperty',
    )
    .asFunction();
final bool Function(_Ptr, int) _ovEditIsText = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Int32)>>(
      'riveObjectViewEditIsText',
    )
    .asFunction();
final double Function(_Ptr, int) _ovEditNumber = _nativeLib
    .lookup<NativeFunction<Double Function(_Ptr, Int32)>>(
      'riveObjectViewEditNumber',
    )
    .asFunction();
final Pointer<Utf8> Function(_Ptr, int) _ovEditText = _nativeLib
    .lookup<NativeFunction<Pointer<Utf8> Function(_Ptr, Int32)>>(
      'riveObjectViewEditText',
    )
    .asFunction();

final _Ptr Function(_Ptr) _svCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveStageViewCreate')
    .asFunction();
final void Function(
  _Ptr,
  Pointer<Utf8>,
  Pointer<Utf8>,
  double,
  double,
  double,
  double,
  double,
  bool,
)
_svState = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(
          _Ptr,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Double,
          Double,
          Double,
          Double,
          Double,
          Bool,
        )
      >
    >('riveStageViewState')
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>) _svOpen = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveStageViewOpen',
    )
    .asFunction();
final void Function(_Ptr) _svSend = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveStageViewSend')
    .asFunction();

class StageViewFFI extends StageView with EditorViewFFI {
  StageViewFFI._(_Ptr pointer) {
    _pointer = pointer;
  }

  void _handOver(EditorStage stage) => _withUtf8(
    stage.artboard,
    (artboard) => _withUtf8(
      stage.animation,
      (animation) => _svState(
        _pointer,
        artboard,
        animation,
        stage.time,
        stage.fps,
        stage.x,
        stage.y,
        stage.zoom,
        stage.playing,
      ),
    ),
  );

  @override
  bool open({
    required String overlayScriptId,
    required EditorStage stage,
    List<String> artboards = const [],
  }) {
    if (!_live) {
      return false;
    }
    _handOver(stage);
    return _withUtf8(
      overlayScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _svOpen(_pointer, id, names),
      ),
    );
  }

  @override
  void setStage(EditorStage stage) {
    if (_live) {
      _handOver(stage);
      _svSend(_pointer);
    }
  }
}

final bool Function(_Ptr, double, double) _evHitTest = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Float, Float)>>(
      'riveEditorViewHitTest',
    )
    .asFunction();

final _Ptr Function(_Ptr) _pvCreate = _nativeLib
    .lookup<NativeFunction<_Ptr Function(_Ptr)>>('riveEditorPopoutCreate')
    .asFunction();
final bool Function(_Ptr, _Ptr, Pointer<Utf8>) _pvOpen = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, _Ptr, Pointer<Utf8>)>>(
      'riveEditorPopoutOpen',
    )
    .asFunction();
final double Function(_Ptr) _pvCanvas = _nativeLib
    .lookup<NativeFunction<Float Function(_Ptr)>>('riveEditorPopoutCanvas')
    .asFunction();
final double Function(_Ptr) _pvCanvasHeight = _nativeLib
    .lookup<NativeFunction<Float Function(_Ptr)>>(
      'riveEditorPopoutCanvasHeight',
    )
    .asFunction();
final bool Function(_Ptr) _pvTakeClose = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveEditorPopoutTakeClose')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>) _pvCloseFor = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Pointer<Utf8>)>>(
      'riveEditorPopoutCloseFor',
    )
    .asFunction();

class PopoutViewFFI extends PopoutView with EditorViewFFI {
  PopoutViewFFI._(_Ptr pointer) {
    _pointer = pointer;
  }

  @override
  bool open(EditorView owner, String name) {
    if (!_live || owner is! EditorViewFFI || !owner._live) {
      return false;
    }
    return _withUtf8(name, (text) => _pvOpen(_pointer, owner._pointer, text));
  }

  @override
  ({double width, double height}) canvasSize() {
    if (!_live) {
      return (width: 0, height: 0);
    }
    final width = _pvCanvas(_pointer);
    return (width: width, height: _pvCanvasHeight(_pointer));
  }

  @override
  bool takeCloseRequest() => _live && _pvTakeClose(_pointer);

  @override
  void closeFor(String reason) {
    if (_live) {
      _withUtf8(reason, (text) {
        _pvCloseFor(_pointer, text);
        return true;
      });
    }
  }
}

final void Function(
  _Ptr,
  Pointer<Utf8>,
  Pointer<Utf8>,
  double,
  double,
  double,
  double,
  double,
  bool,
)
_ovStage = _nativeLib
    .lookup<
      NativeFunction<
        Void Function(
          _Ptr,
          Pointer<Utf8>,
          Pointer<Utf8>,
          Double,
          Double,
          Double,
          Double,
          Double,
          Bool,
        )
      >
    >('riveObjectViewStage')
    .asFunction();
final bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>) _ovOpenTool = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Utf8>, Pointer<Utf8>)>>(
      'riveObjectViewOpenTool',
    )
    .asFunction();
final void Function(_Ptr) _ovSendStage = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewSendStage')
    .asFunction();
final bool Function(_Ptr) _ovTakeToolEnd = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveObjectViewTakeToolEnd')
    .asFunction();
final void Function(_Ptr) _ovToolDeactivated = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>(
      'riveObjectViewToolDeactivated',
    )
    .asFunction();
final double Function(_Ptr) _ovToolPickRadius = _nativeLib
    .lookup<NativeFunction<Double Function(_Ptr)>>(
      'riveObjectViewToolPickRadius',
    )
    .asFunction();
final void Function(_Ptr) _ovToolHitsBegin = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr)>>('riveObjectViewToolHitsBegin')
    .asFunction();
final void Function(_Ptr, Pointer<Utf8>, int, int, double)
_ovToolHit = _nativeLib
    .lookup<
      NativeFunction<Void Function(_Ptr, Pointer<Utf8>, Int32, Int32, Double)>
    >('riveObjectViewToolHit')
    .asFunction();

final int Function(_Ptr) _ovToolInput = _nativeLib
    .lookup<NativeFunction<Uint32 Function(_Ptr)>>('riveObjectViewToolInput')
    .asFunction();
final bool Function(_Ptr) _ovToolSnaps = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr)>>('riveObjectViewToolSnaps')
    .asFunction();
final void Function(_Ptr, double, double) _ovToolSnap = _nativeLib
    .lookup<NativeFunction<Void Function(_Ptr, Double, Double)>>(
      'riveObjectViewToolSnap',
    )
    .asFunction();
final bool Function(_Ptr, Pointer<Double>) _ovTakeToolSnapFrom = _nativeLib
    .lookup<NativeFunction<Bool Function(_Ptr, Pointer<Double>)>>(
      'riveObjectViewTakeToolSnapFrom',
    )
    .asFunction();

class ObjectViewFFI extends ObjectView with EditorViewFFI {
  ObjectViewFFI._(_Ptr pointer) {
    _pointer = pointer;
  }

  void _handOver(List<EditorObject> objects) {
    _ovObjectsBegin(_pointer);
    for (final object in objects) {
      _withUtf8(
        object.id,
        (id) =>
            _withUtf8(object.type, (type) => _ovObjectsAdd(_pointer, id, type)),
      );
      for (final key in object.keys) {
        _withUtf8(
          key.property,
          (property) => _withUtf8(
            key.interpolation,
            (interpolation) => _ovObjectsKey(
              _pointer,
              property,
              key.frame,
              key.value,
              interpolation,
            ),
          ),
        );
      }
      if (object.parent.isNotEmpty) {
        _withUtf8(
          object.parent,
          (parent) => _ovObjectsParent(_pointer, parent),
        );
      }
      final bounds = object.bounds;
      if (bounds != null) {
        _ovObjectsBounds(_pointer, bounds[0], bounds[1], bounds[2], bounds[3]);
      }
      if (object.script.isNotEmpty) {
        _withUtf8(
          object.script,
          (script) => _ovObjectsScript(_pointer, script),
        );
      }
      object.inputs.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _ovObjectsInput(_pointer, native, value, nullptr),
        ),
      );
      object.inputTexts.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _withUtf8(
            value,
            (text) => _ovObjectsInput(_pointer, native, 0, text),
          ),
        ),
      );
      object.binds.forEach(
        (name, path) => _withUtf8(
          name,
          (native) =>
              _withUtf8(path, (text) => _ovObjectsBind(_pointer, native, text)),
        ),
      );
      for (final key in object.inputKeys) {
        _withUtf8(
          key.property,
          (path) => _withUtf8(
            key.interpolation,
            (interpolation) => _ovObjectsInputKey(
              _pointer,
              path,
              key.frame,
              key.value,
              interpolation,
            ),
          ),
        );
      }
      object.inputBinds.forEach(
        (name, path) => _withUtf8(
          name,
          (native) => _withUtf8(
            path,
            (text) => _ovObjectsInputBind(_pointer, native, text),
          ),
        ),
      );
      object.numbers.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _ovObjectsNumber(_pointer, native, value),
        ),
      );
      object.texts.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _withUtf8(
            value,
            (text) => _ovObjectsText(_pointer, native, text),
          ),
        ),
      );
    }
  }

  @override
  bool open({
    required String inspectorScriptId,
    required List<EditorObject> objects,
    List<String> artboards = const [],
    List<EditorObject>? file,
  }) {
    if (!_live) {
      return false;
    }
    if (file != null) {
      _handOver(file);
      _ovObjectsAreFile(_pointer);
    }
    _handOver(objects);
    return _withUtf8(
      inspectorScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _ovOpen(_pointer, id, names),
      ),
    );
  }

  @override
  bool openCommand({
    required String commandScriptId,
    required List<EditorObject> objects,
    List<String> artboards = const [],
    EditorTimeline? timeline,
    EditorArtboard? artboard,
    List<EditorObject> file = const [],
  }) {
    if (!_live) {
      return false;
    }
    if (file.isNotEmpty) {
      _handOver(file);
      _ovObjectsAreFile(_pointer);
    }
    _handOver(objects);
    if (artboard != null) {
      _withUtf8(
        artboard.id,
        (id) => _withUtf8(
          artboard.name,
          (name) => _ovArtboard(
            _pointer,
            id,
            name,
            artboard.bounds[0],
            artboard.bounds[1],
            artboard.bounds[2],
            artboard.bounds[3],
          ),
        ),
      );
    }
    if (timeline != null) {
      _withUtf8(
        timeline.name,
        (name) => _ovTimeline(
          _pointer,
          name,
          timeline.fps,
          timeline.duration,
          timeline.frame,
        ),
      );
    }
    return _withUtf8(
      commandScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _ovOpenCommand(_pointer, id, names),
      ),
    );
  }

  @override
  void runCommand() {
    if (_live) {
      _ovRunCommand(_pointer);
    }
  }

  @override
  CommandWindowRequest? takeWindowRequest() {
    if (!_live) {
      return null;
    }
    final request = _ovTakeWindow(_pointer);
    return request == nullptr
        ? null
        : CommandWindowRequest.parse(request.toDartString());
  }

  void _handOverStage(EditorStage stage) => _withUtf8(
    stage.artboard,
    (artboard) => _withUtf8(
      stage.animation,
      (animation) => _ovStage(
        _pointer,
        artboard,
        animation,
        stage.time,
        stage.fps,
        stage.x,
        stage.y,
        stage.zoom,
        stage.playing,
      ),
    ),
  );

  @override
  bool openTool({
    required String toolScriptId,
    required List<EditorObject> objects,
    required EditorStage stage,
    List<String> artboards = const [],
    EditorArtboard? artboard,
  }) {
    if (!_live) {
      return false;
    }
    _handOver(objects);
    if (artboard != null) {
      _withUtf8(
        artboard.id,
        (id) => _withUtf8(
          artboard.name,
          (name) => _ovArtboard(
            _pointer,
            id,
            name,
            artboard.bounds[0],
            artboard.bounds[1],
            artboard.bounds[2],
            artboard.bounds[3],
          ),
        ),
      );
    }
    _handOverStage(stage);
    return _withUtf8(
      toolScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _ovOpenTool(_pointer, id, names),
      ),
    );
  }

  @override
  void setToolStage(EditorStage stage) {
    if (_live) {
      _handOverStage(stage);
      _ovSendStage(_pointer);
    }
  }

  @override
  bool takeToolEnd() => _live && _ovTakeToolEnd(_pointer);

  @override
  void toolDeactivated() {
    if (_live) {
      _ovToolDeactivated(_pointer);
    }
  }

  @override
  double toolPickRadius() => _live ? _ovToolPickRadius(_pointer) : 0;

  @override
  void setToolHits(List<EditorHit> hits) {
    if (!_live) {
      return;
    }
    _ovToolHitsBegin(_pointer);
    for (final hit in hits) {
      final id = hit.id.toNativeUtf8(allocator: malloc);
      _ovToolHit(_pointer, id, hit.kind, hit.part, hit.distance);
      malloc.free(id);
    }
  }

  @override
  bool toolSnaps() => _live && _ovToolSnaps(_pointer);

  @override
  int toolInput() => _live ? _ovToolInput(_pointer) : 0;

  @override
  void setToolSnap(double x, double y) {
    if (_live) {
      _ovToolSnap(_pointer, x, y);
    }
  }

  @override
  (double, double)? takeToolSnapFrom() {
    if (!_live) {
      return null;
    }
    final out = malloc<Double>(2);
    try {
      return _ovTakeToolSnapFrom(_pointer, out) ? (out[0], out[1]) : null;
    } finally {
      malloc.free(out);
    }
  }

  @override
  void setSelected(List<String> ids) {
    if (_live) {
      _withUtf8(ids.join('\n'), (lines) => _ovSelected(_pointer, lines));
    }
  }

  @override
  void setObjects(List<EditorObject> objects, {List<EditorObject>? file}) {
    if (_live) {
      if (file != null) {
        _handOver(file);
        _ovObjectsAreFile(_pointer);
      }
      _handOver(objects);
      _ovObjectsSend(_pointer);
    }
  }

  @override
  ObjectViewEdit? takeEdit() {
    if (!_live || !_ovTakeEdit(_pointer)) {
      return null;
    }
    return ObjectViewEdit(_ovEditLabel(_pointer).toDartString(), [
      for (var i = 0; i < _ovEditChanges(_pointer); i++)
        EditorObjectChange(
          _ovEditObject(_pointer, i).toDartString(),
          _ovEditProperty(_pointer, i).toDartString(),
          _ovEditNumber(_pointer, i),
          _ovEditIsText(_pointer, i)
              ? _ovEditText(_pointer, i).toDartString()
              : null,
          kind: EditorObjectChangeKind.values[_ovEditKind(_pointer, i)],
          x: _ovEditX(_pointer, i),
          y: _ovEditY(_pointer, i),
        ),
    ], _ovEditValid(_pointer));
  }
}

class FormatViewFFI extends FormatView with EditorViewFFI {
  FormatViewFFI._(_Ptr pointer) {
    _pointer = pointer;
  }

  @override
  bool open({
    required String formatScriptId,
    required String relPath,
    required bool isText,
    required Uint8List bytes,
    List<String> artboards = const [],
    String surface = 'pane',
  }) {
    if (!_live) {
      return false;
    }
    return _withUtf8(
      formatScriptId,
      (id) => _withUtf8(
        relPath,
        (path) => _withUtf8(
          artboards.join('\n'),
          (names) => _withUtf8(
            surface,
            (kind) => _withBytes(
              bytes,
              (data, length) => _fvOpen(
                _pointer,
                id,
                path,
                isText,
                data,
                length,
                names,
                kind,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void setDocument(Uint8List bytes) {
    if (_live) {
      _withBytes(
        bytes,
        (data, length) => _fvSetDocument(_pointer, data, length),
      );
    }
  }

  @override
  void setProblems(List<FormatViewProblem> problems) {
    if (!_live) {
      return;
    }
    _fvProblemsBegin(_pointer);
    for (final problem in problems) {
      _withUtf8(
        problem.message,
        (message) => _fvProblemsAdd(
          _pointer,
          problem.beginLine,
          problem.beginColumn,
          problem.endLine,
          problem.endColumn,
          problem.warning,
          message,
        ),
      );
    }
    _fvProblemsEnd(_pointer);
  }

  @override
  FormatViewEdit? takeEdit() {
    if (!_live || !_fvTakeEdit(_pointer)) {
      return null;
    }
    final length = _fvEditTextLength(_pointer);
    final bytes = length == 0
        ? Uint8List(0)
        : Uint8List.fromList(_fvEditText(_pointer).asTypedList(length));
    return FormatViewEdit(
      _fvEditLabel(_pointer).toDartString(),
      utf8.decode(bytes, allowMalformed: true),
      _fvEditValid(_pointer),
    );
  }
}
