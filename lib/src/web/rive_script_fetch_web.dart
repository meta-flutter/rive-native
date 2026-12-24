import 'dart:js_interop' as js;
import 'dart:js_interop_unsafe';

js.JSFunction? _setEnabled;
js.JSObject? _bridge;

/// Links the script fetch exports and the page side of the transport
/// (platform/wasm/script_fetch.js). Only editor builds of the wasm module
/// carry them.
class ScriptFetchWasm {
  static void link(js.JSObject module) {
    final setEnabled = module['_riveScriptFetchSetEnabled'];
    final bridge = module['scriptFetch'];
    if (setEnabled != null &&
        setEnabled.isA<js.JSFunction>() &&
        bridge != null &&
        bridge.isA<js.JSObject>()) {
      _setEnabled = setEnabled as js.JSFunction;
      _bridge = bridge as js.JSObject;
    }
  }
}

/// Gives scripts' fetch() a network transport, or takes it away, for every
/// script VM on the page. Returns whether scripts can reach the network now.
///
/// Requests go through the proxy page at [webProxy], which the page loads in
/// a hidden iframe with the first request, so they leave from the proxy's
/// origin instead of the editor's. Without one, fetch() keeps rejecting with
/// "disabled".
bool setScriptFetchEnabled(bool enabled, {Uri? webProxy}) {
  final setEnabled = _setEnabled;
  final bridge = _bridge;
  if (setEnabled == null || bridge == null) {
    return false;
  }
  final proxy = enabled ? webProxy?.toString() : null;
  bridge.callMethod('configure'.toJS, proxy?.toJS);
  final result = setEnabled.callAsFunction(null, (proxy != null ? 1 : 0).toJS)
      as js.JSNumber;
  return result.toDartInt != 0;
}
