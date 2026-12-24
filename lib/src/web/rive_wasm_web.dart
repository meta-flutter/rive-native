import 'dart:convert';
import 'dart:js_interop' as js;
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:rive_native/rive_luau.dart' show ConsoleEntry;
import 'package:rive_native/rive_native.dart';
import 'package:rive_native/rive_wasm_scripting.dart';
import 'package:rive_native/src/console_reader.dart';
import 'package:rive_native/src/rive_native_web.dart';
import 'package:rive_native/src/wasm_node_sources.dart';
import 'package:rive_native/src/web/rive_renderer_web.dart';
import 'package:rive_native/src/web/rive_web.dart';
import 'package:rive_native/utilities.dart';

/// Raw exports of the wasm scripting binding; linked only when the module
/// carries them, so a Luau flavored module links fine without.
class WasmScriptingWeb {
  static late js.JSFunction vmBoot;
  static late js.JSFunction vmBootError;
  // Tools builds only.
  static js.JSFunction? vmRegisterShaderRstb;
  static js.JSFunction? vmHasShaderRstb;
  // Edit time hooks, in a build with the editor's tools.
  static js.JSFunction? vmRunHook;
  static js.JSFunction? vmExported;
  static late js.JSFunction vmDelete;
  static late js.JSFunction vmReleaseConsole;
  static late js.JSFunction vmConsoleData;
  static late js.JSFunction vmConsoleSize;
  static late js.JSFunction vmConsoleClear;
  static late js.JSFunction vmLastError;
  static late js.JSFunction vmDisplayScale;
  static late js.JSFunction vmSetExecutionTimeout;
  static js.JSFunction? vmAllowFetch;
  static js.JSFunction? initInputBytesCallback;
  static js.JSFunction? vmServeInputBytes;
  static js.JSFunction? setDefaultExecutionTimeout;
  static late js.JSFunction requireBounds;
  static late js.JSFunction vmSetPlaying;
  static late js.JSFunction pollAsyncWork;
  static js.JSFunction? hasPendingAsyncWork;
  static late js.JSFunction fileAdoptWasmScriptingVM;
  static late js.JSFunction fileWasmScriptingVM;
  static late js.JSFunction fileRegisterWasmScript;
  static late js.JSFunction hostCreate;
  static late js.JSFunction hostDelete;
  static late js.JSFunction hostSetDataContext;
  static late js.JSFunction hostSetImplementedMethods;
  static late js.JSFunction hostInstantiate;
  static late js.JSFunction hostUserInit;
  static late js.JSFunction hostActive;
  static late js.JSFunction hostTakeNeedsUpdate;
  static late js.JSFunction hostTakeDisplayScaleChanged;
  static late js.JSFunction hostAdvance;
  static late js.JSFunction hostUpdate;
  static late js.JSFunction hostTrigger;
  static late js.JSFunction hostSetNumberInput;
  static late js.JSFunction hostSetIntegerInput;
  static late js.JSFunction hostSetBooleanInput;
  static late js.JSFunction hostSetStringInput;
  static late js.JSFunction hostSetBytesInput;
  static late js.JSFunction hostSetViewModelInput;
  static late js.JSFunction hostSetArtboardInput;
  // Null on a module built before NodeRef inputs.
  static js.JSFunction? hostSetNodeRefInput;
  static js.JSFunction? hostSetVectorInput;
  static late js.JSFunction hostDraw;
  static late js.JSFunction hostPointerEvent;
  static late js.JSFunction hostKeyboardEvent;
  static late js.JSFunction hostTextEvent;
  static late js.JSFunction hostGamepadEvent;
  static late js.JSFunction hostListenerPointer;
  static late js.JSFunction hostListenerKeyboard;
  static late js.JSFunction hostListenerTextInput;
  static late js.JSFunction hostListenerFocus;
  static late js.JSFunction hostListenerReportedEvent;
  static late js.JSFunction hostListenerViewModelChange;
  static late js.JSFunction hostListenerNone;
  static late js.JSFunction hostListenerGamepad;
  static late js.JSFunction hostDataConvert;
  static late js.JSFunction hostConvertNumber;
  static late js.JSFunction hostConvertString;
  static late js.JSFunction hostConvertBoolean;
  static late js.JSFunction hostConvertColor;
  static late js.JSFunction hostPathEffect;
  static late js.JSFunction hostNumberMethod;
  static late js.JSFunction hostBooleanMethod;
  static late js.JSFunction hostLayoutResize;
  static late js.JSFunction hostLayoutMeasure;
  // Null on a module built before it, whose path effects get no node.
  static js.JSFunction? initNodeCallbacks;
  static js.JSFunction? initNodeResolveRefCallback;
  // Null on a module built before them, whose nodes have no names and whose
  // scripts get no artboard.
  static js.JSFunction? initNodeQueryCallbacks;
  // Null on a module built before it, whose nodes read no box.
  static js.JSFunction? initNodeBoundsCallback;
  static js.JSFunction? hostSetStageNodes;

  static bool linked = false;

  static void link(js.JSObject module) {
    js.JSFunction raw(String name) => module['_$name'] as js.JSFunction;
    js.JSFunction? optional(String name) => module['_$name'] as js.JSFunction?;
    vmBoot = module['riveWasmVMBoot'] as js.JSFunction;
    vmBootError = raw('riveWasmVMBootError');
    vmRegisterShaderRstb = optional('riveWasmVMRegisterShaderRstb');
    vmHasShaderRstb = optional('riveWasmVMHasShaderRstb');
    vmRunHook = optional('riveWasmVMRunHook');
    vmExported = optional('riveWasmVMExported');
    vmDelete = raw('riveWasmVMDelete');
    vmReleaseConsole = raw('riveWasmVMReleaseConsole');
    vmConsoleData = raw('riveWasmVMConsoleData');
    vmConsoleSize = raw('riveWasmVMConsoleSize');
    vmConsoleClear = raw('riveWasmVMConsoleClear');
    vmLastError = raw('riveWasmVMLastError');
    vmDisplayScale = raw('riveWasmVMDisplayScale');
    vmSetExecutionTimeout = raw('riveWasmVMSetExecutionTimeout');
    vmAllowFetch = optional('riveWasmVMAllowFetch');
    initInputBytesCallback =
        module['riveWasmInitInputBytesCallback'] as js.JSFunction?;
    vmServeInputBytes = optional('riveWasmVMServeInputBytes');
    setDefaultExecutionTimeout = optional('riveWasmSetDefaultExecutionTimeout');
    requireBounds = raw('riveWasmRequireBounds');
    vmSetPlaying = raw('riveWasmVMSetPlaying');
    pollAsyncWork = raw('riveWasmPollAsyncWork');
    hasPendingAsyncWork = optional('riveWasmHasPendingAsyncWork');
    fileAdoptWasmScriptingVM = raw('riveFileAdoptWasmScriptingVM');
    fileWasmScriptingVM = raw('riveFileWasmScriptingVM');
    fileRegisterWasmScript = raw('riveFileRegisterWasmScript');
    hostCreate = raw('riveScriptedHostCreate');
    hostDelete = raw('riveScriptedHostDelete');
    hostSetDataContext = raw('riveScriptedHostSetDataContext');
    hostSetImplementedMethods = raw('riveScriptedHostSetImplementedMethods');
    hostInstantiate = raw('riveScriptedHostInstantiate');
    hostUserInit = raw('riveScriptedHostUserInit');
    hostActive = raw('riveScriptedHostActive');
    hostTakeNeedsUpdate = raw('riveScriptedHostTakeNeedsUpdate');
    hostTakeDisplayScaleChanged = raw(
      'riveScriptedHostTakeDisplayScaleChanged',
    );
    hostAdvance = raw('riveScriptedHostAdvance');
    hostUpdate = raw('riveScriptedHostUpdate');
    hostTrigger = raw('riveScriptedHostTrigger');
    hostSetNumberInput = raw('riveScriptedHostSetNumberInput');
    hostSetIntegerInput = raw('riveScriptedHostSetIntegerInput');
    hostSetBooleanInput = raw('riveScriptedHostSetBooleanInput');
    hostSetStringInput = raw('riveScriptedHostSetStringInput');
    hostSetBytesInput = raw('riveScriptedHostSetBytesInput');
    hostSetViewModelInput = raw('riveScriptedHostSetViewModelInput');
    hostSetArtboardInput = raw('riveScriptedHostSetArtboardInput');
    hostSetNodeRefInput = optional('riveScriptedHostSetNodeRefInput');
    hostSetVectorInput = optional('riveScriptedHostSetVectorInput');
    hostDraw = raw('riveScriptedHostDraw');
    hostPointerEvent = raw('riveScriptedHostPointerEvent');
    hostKeyboardEvent = raw('riveScriptedHostKeyboardEvent');
    hostTextEvent = raw('riveScriptedHostTextEvent');
    hostGamepadEvent = raw('riveScriptedHostGamepadEvent');
    hostListenerPointer = raw('riveScriptedHostListenerPointer');
    hostListenerKeyboard = raw('riveScriptedHostListenerKeyboard');
    hostListenerTextInput = raw('riveScriptedHostListenerTextInput');
    hostListenerFocus = raw('riveScriptedHostListenerFocus');
    hostListenerReportedEvent = raw('riveScriptedHostListenerReportedEvent');
    hostListenerViewModelChange = raw(
      'riveScriptedHostListenerViewModelChange',
    );
    hostListenerNone = raw('riveScriptedHostListenerNone');
    hostListenerGamepad = raw('riveScriptedHostListenerGamepad');
    hostDataConvert = raw('riveScriptedHostDataConvert');
    hostConvertNumber = raw('riveScriptedHostConvertNumber');
    hostConvertString = raw('riveScriptedHostConvertString');
    hostConvertBoolean = raw('riveScriptedHostConvertBoolean');
    hostConvertColor = raw('riveScriptedHostConvertColor');
    hostPathEffect = raw('riveScriptedHostPathEffect');
    hostNumberMethod = raw('riveScriptedHostNumberMethod');
    hostBooleanMethod = raw('riveScriptedHostBooleanMethod');
    hostLayoutResize = raw('riveScriptedHostLayoutResize');
    hostLayoutMeasure = raw('riveScriptedHostLayoutMeasure');
    initNodeCallbacks = module['riveWasmInitNodeCallbacks'] as js.JSFunction?;
    initNodeResolveRefCallback =
        module['riveWasmInitNodeResolveRefCallback'] as js.JSFunction?;
    initNodeQueryCallbacks =
        module['riveWasmInitNodeQueryCallbacks'] as js.JSFunction?;
    initNodeBoundsCallback =
        module['riveWasmInitNodeBoundsCallback'] as js.JSFunction?;
    hostSetStageNodes = optional('riveScriptedHostSetStageNodes');
    linked = true;
  }
}

int _int(js.JSAny? value) => (value as js.JSNumber).toDartInt;
double _double(js.JSAny? value) => (value as js.JSNumber).toDartDouble;
bool _bool(js.JSAny? value) => _int(value) != 0;

T _withUtf8<T>(String value, T Function(js.JSAny pointer) body) {
  final buffer = value.toWasmUtf8();
  try {
    return body(buffer.pointer);
  } finally {
    buffer.dispose();
  }
}

T _withFloats<T>(List<double> values, T Function(js.JSAny pointer) body) {
  final buffer = WasmBuffer((values.isEmpty ? 1 : values.length) * 4);
  try {
    final data = buffer.data;
    Float32List.view(
      data.buffer,
      data.offsetInBytes,
      values.length,
    ).setAll(0, values);
    return body(buffer.pointer);
  } finally {
    buffer.dispose();
  }
}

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
  WasmScriptingWeb.initNodeCallbacks?.callAsFunctionEx(
    null,
    _nodeTransform.toJS,
    _nodeWorldTransform.toJS,
    _nodeSet.toJS,
    _nodeSetWorldTransform.toJS,
    _nodeDecompose.toJS,
    _nodePath.toJS,
    _nodeParent.toJS,
    _nodeChildren.toJS,
  );
  WasmScriptingWeb.initNodeResolveRefCallback?.callAsFunction(
    null,
    _nodeResolveRef.toJS,
  );
  WasmScriptingWeb.initNodeQueryCallbacks?.callAsFunctionEx(
    null,
    _nodeName.toJS,
    _nodeFind.toJS,
    _nodeArtboardMetrics.toJS,
  );
  WasmScriptingWeb.initNodeBoundsCallback?.callAsFunction(
    null,
    _nodeBounds.toJS,
  );
}

int _nodeResolveRef(int ref) => WasmNodeSources.resolveRef(ref);

// Each serving VM's provider, by its pointer.
final _inputBytesProviders =
    <int, Uint8List? Function(String objectId, String path)>{};
bool _inputBytesCallbackInstalled = false;

String _heapText(int pointer, int length) =>
    length == 0 ? '' : utf8.decode(RiveWasm.heap(pointer, length));

// The full byte count every time, the bytes from offset as many as fit.
int _inputBytes(
  int vm,
  int objectId,
  int objectIdLength,
  int path,
  int pathLength,
  int offset,
  int out,
  int outCount,
) {
  final provider = _inputBytesProviders[vm];
  if (provider == null) {
    return 0;
  }
  final bytes = provider(
    _heapText(objectId, objectIdLength),
    _heapText(path, pathLength),
  );
  if (bytes == null) {
    return 0;
  }
  if (offset < bytes.length && outCount > 0) {
    final count = bytes.length - offset < outCount
        ? bytes.length - offset
        : outCount;
    RiveWasm.heap(out, count).setRange(0, count, bytes, offset);
  }
  return bytes.length;
}

Float32List _heapFloats(int pointer, int count) {
  final bytes = RiveWasm.heap(pointer, count * 4);
  return Float32List.view(bytes.buffer, bytes.offsetInBytes, count);
}

void _nodeTransform(int node, int out) =>
    WasmNodeSources.transform(node, _heapFloats(out, 5));

void _nodeWorldTransform(int node, int out) =>
    WasmNodeSources.worldTransform(node, _heapFloats(out, 6));

void _nodeSet(int node, int field, double v0, double v1) =>
    WasmNodeSources.set(node, field, v0, v1);

void _nodeSetWorldTransform(int node, int values) =>
    WasmNodeSources.setWorldTransform(node, _heapFloats(values, 6));

void _nodeDecompose(int node, int world) =>
    WasmNodeSources.decompose(node, _heapFloats(world, 6));

js.JSAny? _nodePath(int node) {
  final path = WasmNodeSources.path(node);
  return path is WebRenderPath ? path.pointer ?? 0.toJS : 0.toJS;
}

int _nodeParent(int node) => WasmNodeSources.parent(node);

int _nodeChildren(int node, int out, int outCount) {
  final ids = WasmNodeSources.children(node);
  if (ids.length <= outCount && ids.isNotEmpty) {
    final bytes = RiveWasm.heap(out, outCount * 4);
    Uint32List.view(bytes.buffer, bytes.offsetInBytes, outCount).setAll(0, ids);
  }
  return ids.length;
}

// Retrying: the full length every time, the bytes only when they fit.
int _nodeName(int node, int out, int outCount) {
  final bytes = utf8.encode(WasmNodeSources.name(node));
  if (bytes.length <= outCount && bytes.isNotEmpty) {
    RiveWasm.heap(out, outCount).setAll(0, bytes);
  }
  return bytes.length;
}

int _nodeFind(int node, int name, int length) => WasmNodeSources.find(
  node,
  length == 0 ? '' : utf8.decode(RiveWasm.heap(name, length)),
);

void _nodeArtboardMetrics(int node, int out) =>
    WasmNodeSources.artboardMetrics(node, _heapFloats(out, 6));

void _nodeBounds(int node, int out) =>
    WasmNodeSources.bounds(node, _heapFloats(out, 4));

bool get wasmScriptingAvailableNative => WasmScriptingWeb.linked;

WasmVMBoot bootWasmScriptingVM(Uint8List module, Factory riveFactory) {
  if (!WasmScriptingWeb.linked) {
    return WasmVMBoot(error: 'the wasm module carries no wasm scripting VM');
  }
  final bytes = WasmBuffer.fromBytes(module);
  final vm = WasmScriptingVMWasm._();
  final pointer = _int(
    WasmScriptingWeb.vmBoot.callAsFunction(
      null,
      bytes.pointer,
      module.length.toJS,
      (riveFactory as WebFactory).pointer,
      vm.notifyConsoleHasData.toJS,
    ),
  );
  bytes.dispose();
  if (pointer == 0) {
    return WasmVMBoot(
      error: RiveWasm.toDartString(
        _int(WasmScriptingWeb.vmBootError.callAsFunction(null)),
      ),
    );
  }
  vm._pointer = pointer;
  return WasmVMBoot(vm: vm);
}

// The browser compiles modules itself; there is no wamrc to point at.
void configureWasmAotNative(String wamrcPath, String cacheDir) {}

void pollWasmAsyncWorkNative() {
  if (WasmScriptingWeb.linked) {
    WasmScriptingWeb.pollAsyncWork.callAsFunction(null);
  }
}

bool hasPendingWasmAsyncWorkNative() {
  final hasPending = WasmScriptingWeb.hasPendingAsyncWork;
  return WasmScriptingWeb.linked &&
      hasPending != null &&
      _bool(hasPending.callAsFunction(null));
}

void setDefaultWasmExecutionTimeoutNative(int timeoutMs) {
  if (WasmScriptingWeb.linked) {
    WasmScriptingWeb.setDefaultExecutionTimeout?.callAsFunction(
      null,
      timeoutMs.toJS,
    );
  }
}

void requireWasmBoundsNative(bool on) {
  if (WasmScriptingWeb.linked) {
    WasmScriptingWeb.requireBounds.callAsFunction(null, (on ? 1 : 0).toJS);
  }
}

class WasmScriptingVMWasm extends WasmScriptingVM {
  int _pointer = 0;
  bool _adopted = false;
  final _bufferedEntries = <ConsoleEntry>[];

  WasmScriptingVMWasm._();

  @js.JSExport()
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  void notifyConsoleHasData() => consoleHasData.notifyListeners();

  int get pointer => _pointer;

  @override
  bool get isDisposed => _pointer == 0;

  void markAdopted() => _adopted = true;

  bool _readNativeConsole(List<ConsoleEntry> entries) {
    if (isDisposed) {
      return false;
    }
    final size = _int(
      WasmScriptingWeb.vmConsoleSize.callAsFunction(null, _pointer.toJS),
    );
    if (size == 0) {
      return false;
    }
    final data = _int(
      WasmScriptingWeb.vmConsoleData.callAsFunction(null, _pointer.toJS),
    );
    final reader = BinaryReader.fromList(
      Uint8List.fromList(RiveWasm.heap(data, size)),
    );
    WasmScriptingWeb.vmConsoleClear.callAsFunction(null, _pointer.toJS);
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
    notifyConsoleHasData();
  }

  @override
  String get lastError => isDisposed
      ? ''
      : RiveWasm.toDartString(
          _int(
            WasmScriptingWeb.vmLastError.callAsFunction(null, _pointer.toJS),
          ),
        );

  @override
  void displayScale(double scale) {
    if (!isDisposed) {
      WasmScriptingWeb.vmDisplayScale.callAsFunction(
        null,
        _pointer.toJS,
        scale.toJS,
      );
    }
  }

  @override
  WasmExecutionTier get executionTier => WasmExecutionTier.browser;

  @override
  void registerShaderRstb(String name, Uint8List bytes) {
    final register = WasmScriptingWeb.vmRegisterShaderRstb;
    if (isDisposed || register == null) {
      return;
    }
    final buffer = WasmBuffer.fromBytes(bytes);
    _withUtf8(
      name,
      (native) => register.callAsFunctionEx(
        null,
        _pointer.toJS,
        native,
        buffer.pointer,
        bytes.length.toJS,
      ),
    );
    buffer.dispose();
  }

  @override
  ScriptHookResult runScriptHook(ScriptHook hook, Uint8List request) {
    final run = WasmScriptingWeb.vmRunHook;
    final exported = WasmScriptingWeb.vmExported;
    // A build without the editor's tools runs no edit time hook.
    if (isDisposed || request.isEmpty || run == null || exported == null) {
      return (status: hookMissing, bytes: Uint8List(0));
    }
    final buffer = WasmBuffer.fromBytes(request);
    final status = _int(
      run.callAsFunctionEx(
        null,
        _pointer.toJS,
        hook.index.toJS,
        buffer.pointer,
        request.length.toJS,
      ),
    );
    buffer.dispose();
    if (status <= 0) {
      return (status: status, bytes: Uint8List(0));
    }
    final data = _int(exported.callAsFunction(null));
    return (
      status: status,
      bytes: Uint8List.fromList(RiveWasm.heap(data, status)),
    );
  }

  @override
  bool hasShaderRstb(String name) {
    final has = WasmScriptingWeb.vmHasShaderRstb;
    return !isDisposed &&
        has != null &&
        _withUtf8(
              name,
              (native) =>
                  _int(has.callAsFunctionEx(null, _pointer.toJS, native)),
            ) !=
            0;
  }

  @override
  void allowFetch(bool allowed) {
    if (!isDisposed) {
      WasmScriptingWeb.vmAllowFetch?.callAsFunction(
        null,
        _pointer.toJS,
        (allowed ? 1 : 0).toJS,
      );
    }
  }

  @override
  void serveInputBytes(
    Uint8List? Function(String objectId, String path)? provider,
  ) {
    final serve = WasmScriptingWeb.vmServeInputBytes;
    if (isDisposed || serve == null) {
      return;
    }
    if (provider == null) {
      _inputBytesProviders.remove(_pointer);
      serve.callAsFunction(null, _pointer.toJS, 0.toJS);
      return;
    }
    if (!_inputBytesCallbackInstalled) {
      _inputBytesCallbackInstalled = true;
      WasmScriptingWeb.initInputBytesCallback?.callAsFunction(
        null,
        _inputBytes.toJS,
      );
    }
    _inputBytesProviders[_pointer] = provider;
    serve.callAsFunction(null, _pointer.toJS, 1.toJS);
  }

  @override
  void setExecutionTimeout(int timeoutMs) {
    if (!isDisposed) {
      WasmScriptingWeb.vmSetExecutionTimeout.callAsFunction(
        null,
        _pointer.toJS,
        timeoutMs.toJS,
      );
    }
  }

  @override
  void setPlaying(bool playing) {
    if (!isDisposed) {
      WasmScriptingWeb.vmSetPlaying.callAsFunction(
        null,
        _pointer.toJS,
        (playing ? 1 : 0).toJS,
      );
    }
  }

  @override
  void dispose() {
    if (isDisposed) {
      return;
    }
    if (_adopted) {
      WasmScriptingWeb.vmReleaseConsole.callAsFunction(null, _pointer.toJS);
    } else {
      WasmScriptingWeb.vmDelete.callAsFunction(null, _pointer.toJS);
    }
    _pointer = 0;
  }
}

ScriptedHost? makeScriptedHost(File file, int protocol) {
  if (!WasmScriptingWeb.linked) {
    return null;
  }
  final pointer = _int(
    WasmScriptingWeb.hostCreate.callAsFunction(
      null,
      (file as WebRiveFile).pointer.toJS,
      protocol.toJS,
    ),
  );
  return pointer == 0 ? null : ScriptedHostWasm._(pointer);
}

class ScriptedHostWasm extends ScriptedHost {
  int _pointer;
  ScriptedHostWasm._(this._pointer);

  js.JSAny get _ptr => _pointer.toJS;

  // The key the source lent by setStageNodes is registered under, 0 for none.
  int _stageNodesKey = 0;

  @override
  void dispose() {
    if (_pointer == 0) {
      return;
    }
    WasmScriptingWeb.hostDelete.callAsFunction(null, _ptr);
    _pointer = 0;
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
    final setStageNodes = WasmScriptingWeb.hostSetStageNodes;
    if (_pointer == 0 || setStageNodes == null) {
      return;
    }
    WasmNodeSources.unregister(_stageNodesKey);
    _stageNodesKey = 0;
    if (nodes != null) {
      _installNodeCallbacks();
      _stageNodesKey = WasmNodeSources.register(nodes);
    }
    setStageNodes.callAsFunctionEx(
      null,
      _ptr,
      (factory as WebFactory).pointer,
      WasmNodeSources.encode(_stageNodesKey, artboard).toJS,
      WasmNodeSources.encode(_stageNodesKey, self).toJS,
    );
  }

  @override
  void setDataContext(InternalDataContext? dataContext) =>
      WasmScriptingWeb.hostSetDataContext.callAsFunction(
        null,
        _ptr,
        (dataContext == null ? 0 : (dataContext as WebRiveDataContext).pointer)
            .toJS,
      );

  @override
  void setImplementedMethods(int bits) => WasmScriptingWeb
      .hostSetImplementedMethods
      .callAsFunction(null, _ptr, bits.toJS);

  @override
  bool instantiate(String moduleName) => _withUtf8(
    moduleName,
    (name) => _bool(
      WasmScriptingWeb.hostInstantiate.callAsFunction(null, _ptr, name),
    ),
  );

  @override
  bool userInit() =>
      _bool(WasmScriptingWeb.hostUserInit.callAsFunction(null, _ptr));

  @override
  bool get isActive =>
      _pointer != 0 &&
      _bool(WasmScriptingWeb.hostActive.callAsFunction(null, _ptr));

  @override
  bool takeNeedsUpdate() =>
      _bool(WasmScriptingWeb.hostTakeNeedsUpdate.callAsFunction(null, _ptr));

  @override
  bool takeDisplayScaleChanged() => _bool(
    WasmScriptingWeb.hostTakeDisplayScaleChanged.callAsFunction(null, _ptr),
  );

  @override
  bool advance(double elapsedSeconds) => _bool(
    WasmScriptingWeb.hostAdvance.callAsFunction(
      null,
      _ptr,
      elapsedSeconds.toJS,
    ),
  );

  @override
  void update() => WasmScriptingWeb.hostUpdate.callAsFunction(null, _ptr);

  @override
  void trigger(String name) => _withUtf8(
    name,
    (native) => WasmScriptingWeb.hostTrigger.callAsFunction(null, _ptr, native),
  );

  @override
  void setNumberInput(String name, double value) => _withUtf8(
    name,
    (native) => WasmScriptingWeb.hostSetNumberInput.callAsFunction(
      null,
      _ptr,
      native,
      value.toJS,
    ),
  );

  @override
  void setIntegerInput(String name, int value) => _withUtf8(
    name,
    (native) => WasmScriptingWeb.hostSetIntegerInput.callAsFunction(
      null,
      _ptr,
      native,
      value.toJS,
    ),
  );

  @override
  void setBooleanInput(String name, bool value) => _withUtf8(
    name,
    (native) => WasmScriptingWeb.hostSetBooleanInput.callAsFunction(
      null,
      _ptr,
      native,
      (value ? 1 : 0).toJS,
    ),
  );

  @override
  void setBytesInput(String name, Uint8List bytes) => _withUtf8(name, (native) {
    final buffer = WasmBuffer(bytes.isEmpty ? 1 : bytes.length);
    try {
      buffer.data.setAll(0, bytes);
      WasmScriptingWeb.hostSetBytesInput.callAsFunction(
        null,
        _ptr,
        native,
        buffer.pointer,
        bytes.length.toJS,
      );
    } finally {
      buffer.dispose();
    }
  });

  @override
  void setStringInput(String name, String value) => _withUtf8(
    name,
    (native) => _withUtf8(
      value,
      (text) => WasmScriptingWeb.hostSetStringInput.callAsFunction(
        null,
        _ptr,
        native,
        text,
      ),
    ),
  );

  @override
  void setViewModelInput(String name, InternalViewModelInstanceValue value) =>
      _withUtf8(
        name,
        (native) => WasmScriptingWeb.hostSetViewModelInput.callAsFunction(
          null,
          _ptr,
          native,
          value.instancePointerAddress.toJS,
        ),
      );

  @override
  void setVectorInput(String name, double x, double y, double z) {
    final setter = WasmScriptingWeb.hostSetVectorInput;
    if (setter == null) {
      return;
    }
    _withUtf8(
      name,
      (native) =>
          setter.callAsFunctionEx(null, _ptr, native, x.toJS, y.toJS, z.toJS),
    );
  }

  @override
  void setNodeRefInput(String name, int id) {
    final setter = WasmScriptingWeb.hostSetNodeRefInput;
    if (setter == null) {
      return;
    }
    _withUtf8(
      name,
      (native) => setter.callAsFunction(null, _ptr, native, id.toJS),
    );
  }

  @override
  void setArtboardInput(String name, Artboard artboard) => _withUtf8(
    name,
    (native) => WasmScriptingWeb.hostSetArtboardInput.callAsFunction(
      null,
      _ptr,
      native,
      (artboard as WebRiveArtboard).pointer.toJS,
    ),
  );

  @override
  void draw(Renderer renderer) => WasmScriptingWeb.hostDraw.callAsFunction(
    null,
    _ptr,
    (renderer as WebRiveRenderer).jsRendererPtr,
  );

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
      (native) => _int(
        WasmScriptingWeb.hostPointerEvent.callAsFunctionEx(
          null,
          _ptr,
          native,
          pointerId.toJS,
          localPosition.x.toJS,
          localPosition.y.toJS,
          hitType.toJS,
          timeStamp.toJS,
        ),
      ),
    );
    return result == 0 ? null : HitResult.values[result - 1];
  }

  @override
  bool keyboardEvent(int key, int modifiers, bool isPressed, bool isRepeat) =>
      _bool(
        WasmScriptingWeb.hostKeyboardEvent.callAsFunctionEx(
          null,
          _ptr,
          key.toJS,
          modifiers.toJS,
          (isPressed ? 1 : 0).toJS,
          (isRepeat ? 1 : 0).toJS,
        ),
      );

  @override
  bool textEvent(String text) => _withUtf8(
    text,
    (native) => _bool(
      WasmScriptingWeb.hostTextEvent.callAsFunction(null, _ptr, native),
    ),
  );

  @override
  bool gamepadEvent(String method, GamepadWire gamepad) => _withUtf8(
    method,
    (native) => _withFloats(
      gamepad.buttonValues,
      (buttons) => _withFloats(
        gamepad.axes,
        (axes) => _bool(
          WasmScriptingWeb.hostGamepadEvent.callAsFunctionEx(
            null,
            _ptr,
            native,
            gamepad.kind.toJS,
            gamepad.deviceId.toJS,
            (gamepad.buttonMask & 0xFFFFFFFF).toJS,
            ((gamepad.buttonMask >> 32) & 0xFFFFFFFF).toJS,
            buttons,
            gamepad.buttonValues.length.toJS,
            axes,
            gamepad.axes.length.toJS,
            gamepad.mapping.toJS,
            gamepad.changeKind.toJS,
            gamepad.changeIndex.toJS,
            gamepad.changeValue.toJS,
          ),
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
      HitResult.values[_int(
        WasmScriptingWeb.hostListenerPointer.callAsFunctionEx(
          null,
          _ptr,
          pointerId.toJS,
          position.x.toJS,
          position.y.toJS,
          previousPosition.x.toJS,
          previousPosition.y.toJS,
          hitType.toJS,
          timeStamp.toJS,
        ),
      )];

  @override
  HitResult listenerKeyboard(
    int key,
    int modifiers,
    bool isPressed,
    bool isRepeat,
  ) =>
      HitResult.values[_int(
        WasmScriptingWeb.hostListenerKeyboard.callAsFunctionEx(
          null,
          _ptr,
          key.toJS,
          modifiers.toJS,
          (isPressed ? 1 : 0).toJS,
          (isRepeat ? 1 : 0).toJS,
        ),
      )];

  @override
  HitResult listenerTextInput(String text) =>
      HitResult.values[_withUtf8(
        text,
        (native) => _int(
          WasmScriptingWeb.hostListenerTextInput.callAsFunction(
            null,
            _ptr,
            native,
          ),
        ),
      )];

  @override
  void listenerFocus(bool isFocus) => WasmScriptingWeb.hostListenerFocus
      .callAsFunction(null, _ptr, (isFocus ? 1 : 0).toJS);

  @override
  void listenerReportedEvent(double delaySeconds) => WasmScriptingWeb
      .hostListenerReportedEvent
      .callAsFunction(null, _ptr, delaySeconds.toJS);

  @override
  void listenerViewModelChange() =>
      WasmScriptingWeb.hostListenerViewModelChange.callAsFunction(null, _ptr);

  @override
  void listenerNone() =>
      WasmScriptingWeb.hostListenerNone.callAsFunction(null, _ptr);

  @override
  void listenerGamepad(GamepadWire gamepad) => _withFloats(
    gamepad.buttonValues,
    (buttons) => _withFloats(
      gamepad.axes,
      (axes) => WasmScriptingWeb.hostListenerGamepad.callAsFunctionEx(
        null,
        _ptr,
        gamepad.kind.toJS,
        gamepad.deviceId.toJS,
        (gamepad.buttonMask & 0xFFFFFFFF).toJS,
        ((gamepad.buttonMask >> 32) & 0xFFFFFFFF).toJS,
        buttons,
        gamepad.buttonValues.length.toJS,
        axes,
        gamepad.axes.length.toJS,
        gamepad.mapping.toJS,
        gamepad.changeKind.toJS,
        gamepad.changeIndex.toJS,
        gamepad.changeValue.toJS,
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
        (nativeText) => _int(
          WasmScriptingWeb.hostDataConvert.callAsFunctionEx(
            null,
            _ptr,
            native,
            kind.index.toJS,
            number.toJS,
            nativeText,
            (boolean ? 1 : 0).toJS,
            color.toJS,
          ),
        ),
      ),
    );
    return switch (ScriptDataKind.values[resultKind]) {
      ScriptDataKind.number => ScriptDataResult(
        kind: ScriptDataKind.number,
        number: _double(
          WasmScriptingWeb.hostConvertNumber.callAsFunction(null, _ptr),
        ),
      ),
      ScriptDataKind.string => ScriptDataResult(
        kind: ScriptDataKind.string,
        string: RiveWasm.toDartString(
          _int(WasmScriptingWeb.hostConvertString.callAsFunction(null, _ptr)),
        ),
      ),
      ScriptDataKind.boolean => ScriptDataResult(
        kind: ScriptDataKind.boolean,
        boolean: _bool(
          WasmScriptingWeb.hostConvertBoolean.callAsFunction(null, _ptr),
        ),
      ),
      ScriptDataKind.color => ScriptDataResult(
        kind: ScriptDataKind.color,
        color: _int(
          WasmScriptingWeb.hostConvertColor.callAsFunction(null, _ptr),
        ),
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
    final js.JSAny? result;
    try {
      result = WasmScriptingWeb.hostPathEffect.callAsFunctionEx(
        null,
        _ptr,
        (factory as WebFactory).pointer,
        (source as WebRenderPath).pointer,
        (paint.isStroke ? 1 : 0).toJS,
        paint.cap.toJS,
        paint.join.toJS,
        paint.blendMode.toJS,
        paint.color.toJS,
        paint.thickness.toJS,
        paint.feather.toJS,
        WasmNodeSources.encode(key, shape).toJS,
      );
    } finally {
      WasmNodeSources.unregister(key);
    }
    if (_int(result) == 0) {
      return null;
    }
    return WebRenderPath.fromPointer(factory, result);
  }

  @override
  double? numberMethod(String name, List<double> args) {
    final out = WasmBuffer(4);
    try {
      final ok = _withUtf8(
        name,
        (native) => _withFloats(
          args,
          (values) => _bool(
            WasmScriptingWeb.hostNumberMethod.callAsFunctionEx(
              null,
              _ptr,
              native,
              values,
              args.length.toJS,
              out.pointer,
            ),
          ),
        ),
      );
      if (!ok) {
        return null;
      }
      final data = out.data;
      return Float32List.view(data.buffer, data.offsetInBytes, 1)[0];
    } finally {
      out.dispose();
    }
  }

  @override
  bool booleanMethod(String name) => _withUtf8(
    name,
    (native) => _bool(
      WasmScriptingWeb.hostBooleanMethod.callAsFunction(null, _ptr, native),
    ),
  );

  @override
  void layoutResize(double width, double height) => WasmScriptingWeb
      .hostLayoutResize
      .callAsFunction(null, _ptr, width.toJS, height.toJS);

  @override
  Vec2D? layoutMeasure() {
    final out = WasmBuffer(8);
    try {
      if (!_bool(
        WasmScriptingWeb.hostLayoutMeasure.callAsFunction(
          null,
          _ptr,
          out.pointer,
        ),
      )) {
        return null;
      }
      final data = out.data;
      final floats = Float32List.view(data.buffer, data.offsetInBytes, 2);
      return Vec2D.fromValues(floats[0], floats[1]);
    } finally {
      out.dispose();
    }
  }
}

// ---- editor views -----------------------------------------------------------
// The views an edit-time module (rive/editor) makes for the editor's surfaces,
// driven by the same rive::EditorViewHost as natively, over the module's raw
// exports (riveEditorModule*, riveEditorView*, riveObjectView* and the rest;
// rive_wasm_ffi.dart's editor views are the same calls). A build without the
// editor's tools has none of them, and makes no view.

js.JSAny? _view(String name, List<js.JSAny?> args) =>
    RiveWasm.module!.callMethodVarArgs<js.JSAny?>('_$name'.toJS, args);

bool get _viewsLinked =>
    RiveWasm.module?.hasProperty('_riveEditorModuleCreate'.toJS).toDart ??
    false;

// The text at a char* the module returned; empty for null.
String _text(js.JSAny? pointer) {
  final address = _int(pointer);
  return address == 0 ? '' : RiveWasm.toDartString(address);
}

String? _textOrNull(js.JSAny? pointer) {
  final address = _int(pointer);
  return address == 0 ? null : RiveWasm.toDartString(address);
}

T _withViewBytes<T>(Uint8List bytes, T Function(js.JSAny pointer) body) {
  final buffer = WasmBuffer(bytes.isEmpty ? 1 : bytes.length);
  try {
    buffer.data.setRange(0, bytes.length, bytes);
    return body(buffer.pointer);
  } finally {
    buffer.dispose();
  }
}

int get editorApiVersionNative =>
    _viewsLinked ? _int(_view('riveEditorApiVersion', const [])) : 0;
int get editorApiMinimumNative =>
    _viewsLinked ? _int(_view('riveEditorApiMinimum', const [])) : 0;

EditorModule? makeEditorModuleNative(WasmScriptingVM vm) {
  final native = vm as WasmScriptingVMWasm;
  if (!_viewsLinked || native.isDisposed) {
    return null;
  }
  final pointer = _int(_view('riveEditorModuleCreate', [native.pointer.toJS]));
  if (pointer == 0) {
    return null;
  }
  // The module owns the VM from here on; Dart keeps its console.
  native.markAdopted();
  return EditorModuleWasm._(pointer);
}

FormatView? makeFormatViewNative(EditorModule module) {
  final native = module as EditorModuleWasm;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _int(_view('riveFormatViewCreate', [native._pointer.toJS]));
  return pointer == 0 ? null : FormatViewWasm._(pointer);
}

ObjectView? makeObjectViewNative(EditorModule module) {
  final native = module as EditorModuleWasm;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _int(_view('riveObjectViewCreate', [native._pointer.toJS]));
  return pointer == 0 ? null : ObjectViewWasm._(pointer);
}

StageView? makeStageViewNative(EditorModule module) {
  final native = module as EditorModuleWasm;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _int(_view('riveStageViewCreate', [native._pointer.toJS]));
  return pointer == 0 ? null : StageViewWasm._(pointer);
}

PopoutView? makePopoutViewNative(EditorModule module) {
  final native = module as EditorModuleWasm;
  if (native.isDisposed) {
    return null;
  }
  final pointer = _int(_view('riveEditorPopoutCreate', [native._pointer.toJS]));
  return pointer == 0 ? null : PopoutViewWasm._(pointer);
}

class EditorModuleWasm extends EditorModule {
  int _pointer;
  EditorModuleWasm._(this._pointer);

  @override
  bool get isDisposed => _pointer == 0;

  @override
  void dispose() {
    if (isDisposed) {
      return;
    }
    _view('riveEditorModuleDelete', [_pointer.toJS]);
    _pointer = 0;
  }

  @override
  void setFile(File? file) {
    if (!isDisposed) {
      _view('riveEditorModuleSetFile', [
        _pointer.toJS,
        (file == null ? 0 : (file as WebRiveFile).pointer).toJS,
      ]);
    }
  }

  @override
  void setHostFile(File? file) {
    if (!isDisposed) {
      _view('riveEditorModuleSetHostFile', [
        _pointer.toJS,
        (file == null ? 0 : (file as WebRiveFile).pointer).toJS,
      ]);
    }
  }
}

mixin EditorViewWasm on EditorView {
  int _pointer = 0;

  bool get _live => _pointer != 0;

  js.JSAny? _call(String name, [List<js.JSAny?> args = const []]) =>
      _view(name, [_pointer.toJS, ...args]);

  @override
  void dispose() {
    if (!_live) {
      return;
    }
    _call('riveEditorViewDelete');
    _pointer = 0;
  }

  @override
  bool get hasView => _live && _bool(_call('riveEditorViewHasView'));

  @override
  bool hitTest(double x, double y) =>
      _live && _bool(_call('riveEditorViewHitTest', [x.toJS, y.toJS]));

  @override
  String get status => _live ? _text(_call('riveEditorViewStatus')) : '';

  @override
  void resize(double width, double height) {
    if (_live) {
      _call('riveEditorViewResize', [width.toJS, height.toJS]);
    }
  }

  @override
  void setSurfaces(List<String> surfaces) {
    if (_live) {
      _withUtf8(
        surfaces.join('\n'),
        (names) => _call('riveEditorViewSetSurfaces', [names]),
      );
    }
  }

  @override
  ({double width, double height}) measure(double width, double height) {
    if (!_live) {
      return (width: 0, height: 0);
    }
    final measuredWidth = _double(
      _call('riveEditorViewMeasure', [width.toJS, height.toJS]),
    );
    return (
      width: measuredWidth,
      height: _double(_call('riveEditorViewMeasuredHeight')),
    );
  }

  @override
  bool advance(double seconds) =>
      _live && _bool(_call('riveEditorViewAdvance', [seconds.toJS]));

  @override
  void draw(Renderer renderer) {
    if (_live) {
      _call('riveEditorViewDraw', [
        (renderer as WebRiveRenderer).jsRendererPtr,
      ]);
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
  }) =>
      _live &&
      _bool(
        _call('riveEditorViewPointer', [
          kind.toJS,
          pointerId.toJS,
          x.toJS,
          y.toJS,
          button.toJS,
          modifiers.toJS,
        ]),
      );

  @override
  void scroll(int pointerId, double x, double y, double dx, double dy) {
    if (_live) {
      _call('riveEditorViewScroll', [
        pointerId.toJS,
        x.toJS,
        y.toJS,
        dx.toJS,
        dy.toJS,
      ]);
    }
  }

  @override
  bool key(
    int key,
    int modifiers, {
    required bool isPressed,
    bool isRepeat = false,
  }) =>
      _live &&
      _bool(
        _call('riveEditorViewKey', [
          key.toJS,
          modifiers.toJS,
          isPressed.toJS,
          isRepeat.toJS,
        ]),
      );

  @override
  void text(String text) {
    if (_live) {
      _withUtf8(text, (native) => _call('riveEditorViewText', [native]));
    }
  }

  @override
  void editDone(bool applied) {
    if (_live) {
      _call('riveEditorViewEditDone', [applied.toJS]);
    }
  }

  @override
  void editCreated(String editId, String id) {
    if (_live) {
      _withUtf8(
        editId,
        (temp) => _withUtf8(
          id,
          (real) => _call('riveEditorViewEditCreated', [temp, real]),
        ),
      );
    }
  }

  @override
  void tick() {
    if (_live) {
      _call('riveEditorViewTick');
    }
  }

  @override
  bool takeRedraw() => _live && _bool(_call('riveEditorViewTakeRedraw'));

  @override
  String takeUrl() => _live ? _text(_call('riveEditorViewTakeUrl')) : '';

  @override
  String? takeCopy() =>
      _live ? _textOrNull(_call('riveEditorViewTakeCopy')) : null;

  @override
  List<String>? takeSelect() {
    if (!_live) {
      return null;
    }
    final text = _textOrNull(_call('riveEditorViewTakeSelect'));
    if (text == null) {
      return null;
    }
    return text.isEmpty ? const [] : text.split('\n');
  }

  @override
  bool takePasteRequest() => _live && _bool(_call('riveEditorViewTakePaste'));

  @override
  String? takeCursor() =>
      _live ? _textOrNull(_call('riveEditorViewTakeCursor')) : null;

  @override
  void pasted(String text) {
    if (_live) {
      _withUtf8(text, (native) => _call('riveEditorViewPasted', [native]));
    }
  }

  @override
  List<EditorField> fields() {
    if (!_live) {
      return const [];
    }
    final count = _int(_call('riveEditorViewFields'));
    String info(int index, int which) =>
        _text(_call('riveEditorViewFieldInfo', [index.toJS, which.toJS]));
    return [
      for (var i = 0; i < count; i++)
        EditorField(
          name: info(i, 0),
          type: info(i, 1),
          label: info(i, 2),
          hints: [
            for (
              var h = 0;
              h < _int(_call('riveEditorViewFieldHintCount', [i.toJS]));
              h++
            )
              (
                _text(
                  _call('riveEditorViewFieldHint', [
                    i.toJS,
                    h.toJS,
                    false.toJS,
                  ]),
                ),
                _text(
                  _call('riveEditorViewFieldHint', [i.toJS, h.toJS, true.toJS]),
                ),
              ),
          ],
          bound: _int(_call('riveEditorViewFieldBinding', [i.toJS])) != 0,
          writable: _int(_call('riveEditorViewFieldBinding', [i.toJS])) == 2,
        ),
    ];
  }

  @override
  int get fieldsVersion =>
      _live ? _int(_call('riveEditorViewFieldsVersion')) : 0;

  @override
  double fieldValue(int index) =>
      _live ? _double(_call('riveEditorViewFieldValue', [index.toJS])) : 0;

  @override
  String fieldText(int index) =>
      _live ? _text(_call('riveEditorViewFieldString', [index.toJS])) : '';

  @override
  void setField(int index, double value) {
    if (_live) {
      _call('riveEditorViewSetField', [index.toJS, value.toJS]);
    }
  }

  @override
  void setFieldText(int index, String text) {
    if (_live) {
      _withUtf8(
        text,
        (native) => _call('riveEditorViewSetFieldString', [index.toJS, native]),
      );
    }
  }

  @override
  void fieldGesture(int index, EditorFieldGesture phase) {
    if (_live) {
      _call('riveEditorViewFieldGesture', [index.toJS, phase.index.toJS]);
    }
  }
}

class StageViewWasm extends StageView with EditorViewWasm {
  StageViewWasm._(int pointer) {
    _pointer = pointer;
  }

  void _handOver(EditorStage stage) => _withUtf8(
    stage.artboard,
    (artboard) => _withUtf8(
      stage.animation,
      (animation) => _call('riveStageViewState', [
        artboard,
        animation,
        stage.time.toJS,
        stage.fps.toJS,
        stage.x.toJS,
        stage.y.toJS,
        stage.zoom.toJS,
        stage.playing.toJS,
      ]),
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
        (names) => _bool(_call('riveStageViewOpen', [id, names])),
      ),
    );
  }

  @override
  void setStage(EditorStage stage) {
    if (_live) {
      _handOver(stage);
      _call('riveStageViewSend');
    }
  }
}

class PopoutViewWasm extends PopoutView with EditorViewWasm {
  PopoutViewWasm._(int pointer) {
    _pointer = pointer;
  }

  @override
  bool open(EditorView owner, String name) {
    if (!_live || owner is! EditorViewWasm || !owner._live) {
      return false;
    }
    return _withUtf8(
      name,
      (text) =>
          _bool(_call('riveEditorPopoutOpen', [owner._pointer.toJS, text])),
    );
  }

  @override
  ({double width, double height}) canvasSize() {
    if (!_live) {
      return (width: 0, height: 0);
    }
    final width = _double(_call('riveEditorPopoutCanvas'));
    return (
      width: width,
      height: _double(_call('riveEditorPopoutCanvasHeight')),
    );
  }

  @override
  bool takeCloseRequest() => _live && _bool(_call('riveEditorPopoutTakeClose'));

  @override
  void closeFor(String reason) {
    if (_live) {
      _withUtf8(reason, (text) => _call('riveEditorPopoutCloseFor', [text]));
    }
  }
}

class ObjectViewWasm extends ObjectView with EditorViewWasm {
  ObjectViewWasm._(int pointer) {
    _pointer = pointer;
  }

  void _handOver(List<EditorObject> objects) {
    _call('riveObjectViewObjectsBegin');
    for (final object in objects) {
      _withUtf8(
        object.id,
        (id) => _withUtf8(
          object.type,
          (type) => _call('riveObjectViewObjectsAdd', [id, type]),
        ),
      );
      for (final key in object.keys) {
        _withUtf8(
          key.property,
          (property) => _withUtf8(
            key.interpolation,
            (interpolation) => _call('riveObjectViewObjectsKey', [
              property,
              key.frame.toJS,
              key.value.toJS,
              interpolation,
            ]),
          ),
        );
      }
      if (object.parent.isNotEmpty) {
        _withUtf8(
          object.parent,
          (parent) => _call('riveObjectViewObjectsParent', [parent]),
        );
      }
      final bounds = object.bounds;
      if (bounds != null) {
        _call('riveObjectViewObjectsBounds', [
          bounds[0].toJS,
          bounds[1].toJS,
          bounds[2].toJS,
          bounds[3].toJS,
        ]);
      }
      if (object.script.isNotEmpty) {
        _withUtf8(
          object.script,
          (script) => _call('riveObjectViewObjectsScript', [script]),
        );
      }
      object.inputs.forEach(
        (name, value) => _withUtf8(
          name,
          (native) =>
              _call('riveObjectViewObjectsInput', [native, value.toJS, 0.toJS]),
        ),
      );
      object.inputTexts.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _withUtf8(
            value,
            (text) =>
                _call('riveObjectViewObjectsInput', [native, 0.toJS, text]),
          ),
        ),
      );
      object.binds.forEach(
        (name, path) => _withUtf8(
          name,
          (native) => _withUtf8(
            path,
            (text) => _call('riveObjectViewObjectsBind', [native, text]),
          ),
        ),
      );
      for (final key in object.inputKeys) {
        _withUtf8(
          key.property,
          (path) => _withUtf8(
            key.interpolation,
            (interpolation) => _call('riveObjectViewObjectsInputKey', [
              path,
              key.frame.toJS,
              key.value.toJS,
              interpolation,
            ]),
          ),
        );
      }
      object.inputBinds.forEach(
        (name, path) => _withUtf8(
          name,
          (native) => _withUtf8(
            path,
            (text) => _call('riveObjectViewObjectsInputBind', [native, text]),
          ),
        ),
      );
      object.numbers.forEach(
        (name, value) => _withUtf8(
          name,
          (native) =>
              _call('riveObjectViewObjectsNumber', [native, value.toJS]),
        ),
      );
      object.texts.forEach(
        (name, value) => _withUtf8(
          name,
          (native) => _withUtf8(
            value,
            (text) => _call('riveObjectViewObjectsText', [native, text]),
          ),
        ),
      );
    }
  }

  void _handOverArtboard(EditorArtboard artboard) => _withUtf8(
    artboard.id,
    (id) => _withUtf8(
      artboard.name,
      (name) => _call('riveObjectViewArtboard', [
        id,
        name,
        artboard.bounds[0].toJS,
        artboard.bounds[1].toJS,
        artboard.bounds[2].toJS,
        artboard.bounds[3].toJS,
      ]),
    ),
  );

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
      _call('riveObjectViewObjectsAreFile');
    }
    _handOver(objects);
    return _withUtf8(
      inspectorScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _bool(_call('riveObjectViewOpen', [id, names])),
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
      _call('riveObjectViewObjectsAreFile');
    }
    _handOver(objects);
    if (artboard != null) {
      _handOverArtboard(artboard);
    }
    if (timeline != null) {
      _withUtf8(
        timeline.name,
        (name) => _call('riveObjectViewTimeline', [
          name,
          timeline.fps.toJS,
          timeline.duration.toJS,
          timeline.frame.toJS,
        ]),
      );
    }
    return _withUtf8(
      commandScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _bool(_call('riveObjectViewOpenCommand', [id, names])),
      ),
    );
  }

  @override
  void runCommand() {
    if (_live) {
      _call('riveObjectViewRunCommand');
    }
  }

  @override
  CommandWindowRequest? takeWindowRequest() {
    final request =
        _live ? _textOrNull(_call('riveObjectViewTakeWindow')) : null;
    return request == null ? null : CommandWindowRequest.parse(request);
  }

  void _handOverStage(EditorStage stage) => _withUtf8(
    stage.artboard,
    (artboard) => _withUtf8(
      stage.animation,
      (animation) => _call('riveObjectViewStage', [
        artboard,
        animation,
        stage.time.toJS,
        stage.fps.toJS,
        stage.x.toJS,
        stage.y.toJS,
        stage.zoom.toJS,
        stage.playing.toJS,
      ]),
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
      _handOverArtboard(artboard);
    }
    _handOverStage(stage);
    return _withUtf8(
      toolScriptId,
      (id) => _withUtf8(
        artboards.join('\n'),
        (names) => _bool(_call('riveObjectViewOpenTool', [id, names])),
      ),
    );
  }

  @override
  void setToolStage(EditorStage stage) {
    if (_live) {
      _handOverStage(stage);
      _call('riveObjectViewSendStage');
    }
  }

  @override
  bool takeToolEnd() => _live && _bool(_call('riveObjectViewTakeToolEnd'));

  @override
  void toolDeactivated() {
    if (_live) {
      _call('riveObjectViewToolDeactivated');
    }
  }

  @override
  double toolPickRadius() =>
      _live ? _double(_call('riveObjectViewToolPickRadius')) : 0;

  @override
  void setToolHits(List<EditorHit> hits) {
    if (!_live) {
      return;
    }
    _call('riveObjectViewToolHitsBegin');
    for (final hit in hits) {
      _withUtf8(
        hit.id,
        (id) => _call('riveObjectViewToolHit', [
          id,
          hit.kind.toJS,
          hit.part.toJS,
          hit.distance.toJS,
        ]),
      );
    }
  }

  @override
  bool toolSnaps() => _live && _bool(_call('riveObjectViewToolSnaps'));

  @override
  int toolInput() => _live ? _int(_call('riveObjectViewToolInput')) : 0;

  @override
  void setToolSnap(double x, double y) {
    if (_live) {
      _call('riveObjectViewToolSnap', [x.toJS, y.toJS]);
    }
  }

  @override
  (double, double)? takeToolSnapFrom() {
    if (!_live) {
      return null;
    }
    final out = WasmBuffer(16);
    try {
      if (!_bool(_call('riveObjectViewTakeToolSnapFrom', [out.pointer]))) {
        return null;
      }
      final data = ByteData.sublistView(out.data);
      return (
        data.getFloat64(0, Endian.little),
        data.getFloat64(8, Endian.little),
      );
    } finally {
      out.dispose();
    }
  }

  @override
  void setSelected(List<String> ids) {
    if (_live) {
      _withUtf8(
        ids.join('\n'),
        (lines) => _call('riveObjectViewSelected', [lines]),
      );
    }
  }

  @override
  void setObjects(List<EditorObject> objects, {List<EditorObject>? file}) {
    if (_live) {
      if (file != null) {
        _handOver(file);
        _call('riveObjectViewObjectsAreFile');
      }
      _handOver(objects);
      _call('riveObjectViewObjectsSend');
    }
  }

  @override
  ObjectViewEdit? takeEdit() {
    if (!_live || !_bool(_call('riveObjectViewTakeEdit'))) {
      return null;
    }
    final count = _int(_call('riveObjectViewEditChanges'));
    return ObjectViewEdit(_text(_call('riveObjectViewEditLabel')), [
      for (var i = 0; i < count; i++)
        EditorObjectChange(
          _text(_call('riveObjectViewEditObject', [i.toJS])),
          _text(_call('riveObjectViewEditProperty', [i.toJS])),
          _double(_call('riveObjectViewEditNumber', [i.toJS])),
          _bool(_call('riveObjectViewEditIsText', [i.toJS]))
              ? _text(_call('riveObjectViewEditText', [i.toJS]))
              : null,
          kind: EditorObjectChangeKind
              .values[_int(_call('riveObjectViewEditKind', [i.toJS]))],
          x: _double(_call('riveObjectViewEditX', [i.toJS])),
          y: _double(_call('riveObjectViewEditY', [i.toJS])),
        ),
    ], _bool(_call('riveObjectViewEditValid')));
  }
}

class FormatViewWasm extends FormatView with EditorViewWasm {
  FormatViewWasm._(int pointer) {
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
            (kind) => _withViewBytes(
              bytes,
              (data) => _bool(
                _call('riveFormatViewOpen', [
                  id,
                  path,
                  isText.toJS,
                  data,
                  bytes.length.toJS,
                  names,
                  kind,
                ]),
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
      _withViewBytes(
        bytes,
        (data) => _call('riveFormatViewSetDocument', [data, bytes.length.toJS]),
      );
    }
  }

  @override
  void setProblems(List<FormatViewProblem> problems) {
    if (!_live) {
      return;
    }
    _call('riveFormatViewProblemsBegin');
    for (final problem in problems) {
      _withUtf8(
        problem.message,
        (message) => _call('riveFormatViewProblemsAdd', [
          problem.beginLine.toJS,
          problem.beginColumn.toJS,
          problem.endLine.toJS,
          problem.endColumn.toJS,
          problem.warning.toJS,
          message,
        ]),
      );
    }
    _call('riveFormatViewProblemsEnd');
  }

  @override
  FormatViewEdit? takeEdit() {
    if (!_live || !_bool(_call('riveFormatViewTakeEdit'))) {
      return null;
    }
    final length = _int(_call('riveFormatViewEditTextLength'));
    final bytes = length == 0
        ? Uint8List(0)
        : Uint8List.fromList(
            RiveWasm.heap(_int(_call('riveFormatViewEditText')), length),
          );
    return FormatViewEdit(
      _text(_call('riveFormatViewEditLabel')),
      utf8.decode(bytes, allowMalformed: true),
      _bool(_call('riveFormatViewEditValid')),
    );
  }
}
