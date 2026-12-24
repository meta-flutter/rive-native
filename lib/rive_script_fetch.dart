/// Network access for scripts' fetch(). Editor-only: the native symbols are
/// excluded from flutter_runtime builds, so this library must never be
/// imported from runtime code paths.
library;

export 'src/ffi/rive_script_fetch_ffi.dart'
    if (dart.library.js_interop) 'src/web/rive_script_fetch_web.dart'
    show setScriptFetchEnabled;
