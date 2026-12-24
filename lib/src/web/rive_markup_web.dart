import 'dart:convert';
import 'dart:js_interop' as js;
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:rive_native/src/rev_to_riv.dart';
import 'package:rive_native/src/rive_native_web.dart';
import 'package:rive_native/src/rml_commit_diff.dart';
import 'package:rive_native/src/rml_files.dart';
import 'package:rive_native/src/rml_problem.dart';

export 'package:rive_native/src/rev_to_riv.dart';
export 'package:rive_native/src/rml_commit_diff.dart';
export 'package:rive_native/src/rml_compile_result.dart';
export 'package:rive_native/src/rml_files.dart';
export 'package:rive_native/src/rml_problem.dart';

late js.JSObject _module;
late js.JSFunction _revToRml;
late js.JSFunction _freeRmlExport;
late js.JSFunction _rmlToRev;
late js.JSFunction _freeRmlCompile;
late js.JSFunction _rmlSchemaDescribe;
late js.JSFunction _rmlSchemaSearch;
late js.JSFunction _rmlSchemaTypes;
late js.JSFunction _freeRmlSchemaText;
late js.JSFunction _rmlInspect;
late js.JSFunction _freeRmlInspect;
late js.JSFunction _rmlCommitDiff;
late js.JSFunction _freeRmlCommitDiff;
late js.JSFunction _rmlToRevFiles;
late js.JSFunction _freeRmlProjectCompile;
late js.JSFunction _rmlCommitDiffFiles;
late js.JSFunction _revPayloadSources;
late js.JSFunction _revToRiv;
late js.JSFunction _freeRmlRiv;
late js.JSFunction _revDocumentDecode;
late js.JSFunction _revDocumentPayloadSources;
late js.JSFunction _revDocumentScriptOrder;
late js.JSFunction _revDocumentExportLog;
late js.JSFunction _revDocumentToRiv;
late js.JSFunction _revDocumentFree;
bool _linked = false;
// Apart from the markup exports, so a module built before the checked export
// still exports markup everywhere else.
js.JSFunction? _revToRmlFilesV2;
js.JSFunction? _freeRmlExportFilesV2;
late js.JSFunction _liveRevCreate;
late js.JSFunction _liveRevFree;
late js.JSFunction _liveRevApply;
late js.JSFunction _liveRevSeed;
late js.JSFunction _liveRevIgnoreKeys;
late js.JSFunction _liveRevWipe;
late js.JSFunction _liveRevRevision;
late js.JSFunction _liveRevObjectCount;
late js.JSFunction _liveRevSnapshot;
late js.JSFunction _liveRevSnapshotFree;
late js.JSFunction _liveRevSnapshotRev;
late js.JSFunction _revDocumentDecodeSnapshot;
bool _liveRevLinked = false;

/// Whether the wasm module carries the markup exports. False in
/// flutter_runtime builds, where rml is excluded (editor-only).
bool get markupAvailable => _linked;

/// Whether the wasm module carries the live copy, which needs markup too.
bool get liveRevAvailable => _liveRevLinked;

// Before the empty-input shortcuts, which would otherwise answer without the
// library and read as "no such type" or a clean document.
void _requireLinked() {
  if (!_linked) {
    throw StateError('markup is not available');
  }
}

/// Links the markup wasm exports. Only present in editor builds of the wasm
/// module (rml is excluded from flutter_runtime builds).
class MarkupWasm {
  static void link(js.JSObject module) {
    // Linking runs again after a failed init, such as when the
    // compatibility build is loaded. A V2 pair kept from the earlier module
    // would call into the wrong heap, whether or not this module links.
    _revToRmlFilesV2 = null;
    _freeRmlExportFilesV2 = null;
    bool callable(js.JSAny? export) =>
        export != null && export.isA<js.JSFunction>();
    final convert = module['revToRmlWasm'];
    final free = module['freeRmlExportWasm'];
    final compile = module['rmlToRevWasm'];
    final freeCompile = module['freeRmlCompileWasm'];
    final describe = module['rmlSchemaDescribeWasm'];
    final search = module['rmlSchemaSearchWasm'];
    final types = module['rmlSchemaTypesWasm'];
    final freeSchemaText = module['freeRmlSchemaTextWasm'];
    final inspect = module['rmlInspectWasm'];
    final freeInspect = module['freeRmlInspectWasm'];
    final commitDiff = module['rmlCommitDiffWasm'];
    final freeCommitDiff = module['freeRmlCommitDiffWasm'];
    final compileFiles = module['rmlToRevFilesWasm'];
    final freeProjectCompile = module['freeRmlProjectCompileWasm'];
    final commitDiffFiles = module['rmlCommitDiffFilesWasm'];
    final payloadSources = module['revPayloadSourcesWasm'];
    final exportRiv = module['revToRivWasm'];
    final freeRiv = module['freeRmlRivWasm'];
    final decodeDocument = module['revDocumentDecodeWasm'];
    final planDocument = module['revDocumentPayloadSourcesWasm'];
    final orderDocument = module['revDocumentScriptOrderWasm'];
    final logDocument = module['revDocumentExportLogWasm'];
    final exportDocument = module['revDocumentToRivWasm'];
    final freeDocument = module['revDocumentFreeWasm'];
    if (!callable(convert) ||
        !callable(free) ||
        !callable(compile) ||
        !callable(freeCompile) ||
        !callable(describe) ||
        !callable(search) ||
        !callable(types) ||
        !callable(freeSchemaText) ||
        !callable(inspect) ||
        !callable(freeInspect) ||
        !callable(commitDiff) ||
        !callable(freeCommitDiff) ||
        !callable(compileFiles) ||
        !callable(freeProjectCompile) ||
        !callable(commitDiffFiles) ||
        !callable(payloadSources) ||
        !callable(exportRiv) ||
        !callable(freeRiv) ||
        !callable(decodeDocument) ||
        !callable(planDocument) ||
        !callable(orderDocument) ||
        !callable(logDocument) ||
        !callable(exportDocument) ||
        !callable(freeDocument)) {
      // flutter_runtime wasm module (rml not compiled in), or a
      // partial/mismatched module: fail closed, markupAvailable stays false.
      return;
    }
    _module = module;
    _revToRml = convert as js.JSFunction;
    _freeRmlExport = free as js.JSFunction;
    _rmlToRev = compile as js.JSFunction;
    _freeRmlCompile = freeCompile as js.JSFunction;
    _rmlSchemaDescribe = describe as js.JSFunction;
    _rmlSchemaSearch = search as js.JSFunction;
    _rmlSchemaTypes = types as js.JSFunction;
    _freeRmlSchemaText = freeSchemaText as js.JSFunction;
    _rmlInspect = inspect as js.JSFunction;
    _freeRmlInspect = freeInspect as js.JSFunction;
    _rmlCommitDiff = commitDiff as js.JSFunction;
    _freeRmlCommitDiff = freeCommitDiff as js.JSFunction;
    _rmlToRevFiles = compileFiles as js.JSFunction;
    _freeRmlProjectCompile = freeProjectCompile as js.JSFunction;
    _rmlCommitDiffFiles = commitDiffFiles as js.JSFunction;
    _revPayloadSources = payloadSources as js.JSFunction;
    _revToRiv = exportRiv as js.JSFunction;
    _freeRmlRiv = freeRiv as js.JSFunction;
    _revDocumentDecode = decodeDocument as js.JSFunction;
    _revDocumentPayloadSources = planDocument as js.JSFunction;
    _revDocumentScriptOrder = orderDocument as js.JSFunction;
    _revDocumentExportLog = logDocument as js.JSFunction;
    _revDocumentToRiv = exportDocument as js.JSFunction;
    _revDocumentFree = freeDocument as js.JSFunction;
    _linked = true;
    _linkRevToRmlFilesV2(module);
    _linkLiveRev(module);
  }

  static void _linkRevToRmlFilesV2(js.JSObject module) {
    final convert = module['revToRmlFilesV2Wasm'];
    final free = module['freeRmlExportFilesV2Wasm'];
    if (convert == null ||
        !convert.isA<js.JSFunction>() ||
        free == null ||
        !free.isA<js.JSFunction>()) {
      return;
    }
    _revToRmlFilesV2 = convert as js.JSFunction;
    _freeRmlExportFilesV2 = free as js.JSFunction;
  }

  // Apart from the markup exports, so a module built before the live copy
  // still exports markup.
  static void _linkLiveRev(js.JSObject module) {
    final functions = <js.JSFunction>[];
    for (final name in const [
      'liveRevCreateWasm',
      'liveRevFreeWasm',
      'liveRevApplyWasm',
      'liveRevSeedWasm',
      'liveRevIgnoreKeysWasm',
      'liveRevWipeWasm',
      'liveRevRevisionWasm',
      'liveRevObjectCountWasm',
      'liveRevSnapshotWasm',
      'liveRevSnapshotFreeWasm',
      'liveRevSnapshotRevWasm',
      'revDocumentDecodeSnapshotWasm',
    ]) {
      final export = module[name];
      if (export == null || !export.isA<js.JSFunction>()) {
        return;
      }
      functions.add(export as js.JSFunction);
    }
    _liveRevCreate = functions[0];
    _liveRevFree = functions[1];
    _liveRevApply = functions[2];
    _liveRevSeed = functions[3];
    _liveRevIgnoreKeys = functions[4];
    _liveRevWipe = functions[5];
    _liveRevRevision = functions[6];
    _liveRevObjectCount = functions[7];
    _liveRevSnapshot = functions[8];
    _liveRevSnapshotFree = functions[9];
    _liveRevSnapshotRev = functions[10];
    _revDocumentDecodeSnapshot = functions[11];
    _liveRevLinked = true;
  }
}

/// Converts the bytes of a .rev file into the equivalent .rml markup
/// document, with every payload embedded. Returns null when the bytes are not
/// a readable .rev.
Uint8List? revToRml(Uint8List revBytes) {
  if (!_linked || revBytes.isEmpty) {
    return null;
  }
  final source = WasmBuffer.fromBytes(revBytes);
  try {
    final response =
        _revToRml.callAsFunction(_module, source.pointer, revBytes.length.toJS)
            as js.JSObject;
    final data = (response['data'] as js.JSNumber).toDartInt;
    final size = (response['size'] as js.JSNumber).toDartInt;
    if (data == 0 || size <= 0) {
      return null;
    }
    try {
      // A view over the wasm heap; copy it out before freeing.
      return Uint8List.fromList(RiveWasm.heap(data, size));
    } finally {
      _freeRmlExport.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}

/// Compiles a .rml markup document into the equivalent .rev bytes -- the
/// inverse of [revToRml]. Every payload the document needs must be embedded
/// in it: a `file=` reference has no directory to resolve against here and
/// compiles as an error.
RmlCompileResult rmlToRev(Uint8List rmlBytes) {
  if (!_linked) {
    return RmlCompileResult.failure(const [
      RmlCompileError(line: 0, message: 'markup is not available'),
    ]);
  }
  if (rmlBytes.isEmpty) {
    return RmlCompileResult.failure(const [
      RmlCompileError(line: 0, message: 'no markup to compile'),
    ]);
  }
  final source = WasmBuffer.fromBytes(rmlBytes);
  try {
    final response =
        _rmlToRev.callAsFunction(_module, source.pointer, rmlBytes.length.toJS)
            as js.JSObject;
    try {
      final data = (response['data'] as js.JSNumber).toDartInt;
      final size = (response['size'] as js.JSNumber).toDartInt;
      if (data != 0 && size > 0) {
        // A view over the wasm heap; copy it out before freeing.
        return RmlCompileResult.success(
          Uint8List.fromList(RiveWasm.heap(data, size)),
        );
      }
      final error = (response['error'] as js.JSNumber).toDartInt;
      final errorSize = (response['errorSize'] as js.JSNumber).toDartInt;
      if (error != 0 && errorSize > 0) {
        return RmlCompileResult.failure(
          RmlCompileError.listFromJson(
            utf8.decode(RiveWasm.heap(error, errorSize), allowMalformed: true),
          ),
        );
      }
      return RmlCompileResult.failure(const [
        RmlCompileError(line: 0, message: 'markup compile failed'),
      ]);
    } finally {
      _freeRmlCompile.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}

/// Reads a {data, size} schema response, freeing it either way: null when
/// there is nothing at `data` (an unknown type, or an empty result).
String? _readSchemaResponse(js.JSObject response) {
  try {
    final data = (response['data'] as js.JSNumber).toDartInt;
    final size = (response['size'] as js.JSNumber).toDartInt;
    if (data == 0 || size <= 0) {
      return null;
    }
    // A view over the wasm heap; copy it out before freeing.
    return utf8.decode(RiveWasm.heap(data, size));
  } finally {
    _freeRmlSchemaText.callAsFunction(_module, response);
  }
}

/// A core type's properties, inherited included: the same answer
/// `rive schema <typeName>` gives. Null for a type that does not exist --
/// [json] does not change that, an unknown type is empty either way.
///
/// [includeEditorOnly] is `--all`; [animatableOnly] and [bindableOnly] narrow
/// to properties that can be keyed or data bound, respectively.
///
/// Throws when [markupAvailable] is false.
String? rmlSchemaDescribe(
  String typeName, {
  bool includeEditorOnly = false,
  bool animatableOnly = false,
  bool bindableOnly = false,
  bool json = false,
}) {
  _requireLinked();
  if (typeName.isEmpty) {
    return null;
  }
  final source = WasmBuffer.fromBytes(utf8.encode(typeName));
  try {
    // callAsFunction tops out at four arguments, so go through call().
    final response =
        _rmlSchemaDescribe.callMethodVarArgs('call'.toJS, [
              _module,
              source.pointer,
              source.size.toJS,
              includeEditorOnly.toJS,
              animatableOnly.toJS,
              bindableOnly.toJS,
              json.toJS,
            ])
            as js.JSObject;
    return _readSchemaResponse(response);
  } finally {
    source.dispose();
  }
}

/// Types and properties whose names contain [text], case-insensitively: the
/// same answer `rive schema --search <text>` gives. Empty when nothing
/// matches -- including an empty [text], which the CLI never passes through
/// to a search either.
///
/// Throws when [markupAvailable] is false.
String rmlSchemaSearch(String text, {bool json = false}) {
  _requireLinked();
  if (text.isEmpty) {
    return json ? '[]\n' : '';
  }
  final source = WasmBuffer.fromBytes(utf8.encode(text));
  try {
    final response =
        _rmlSchemaSearch.callAsFunction(
              _module,
              source.pointer,
              source.size.toJS,
              json.toJS,
            )
            as js.JSObject;
    return _readSchemaResponse(response) ?? '';
  } finally {
    source.dispose();
  }
}

/// Every authorable core type name: the same answer `rive schema --list`
/// gives.
///
/// Throws when [markupAvailable] is false.
String rmlSchemaTypes({bool json = false}) {
  _requireLinked();
  final response =
      _rmlSchemaTypes.callAsFunction(_module, json.toJS) as js.JSObject;
  return _readSchemaResponse(response) ?? '';
}

/// Problems rml's inspect finds in a single RML document: the compiler
/// accepts these but they are wired wrong. Treats [rml] as one document --
/// no fragments, default InspectOptions.
///
/// A document that fails to parse comes back with one problem of kind
/// 'syntax' per parse error rather than throwing -- inspect folds parse
/// failures into the same problems list.
///
/// Throws when [markupAvailable] is false.
List<RmlProblem> rmlInspect(String rml) {
  _requireLinked();
  if (rml.isEmpty) {
    // Mirrors rmlToRev's empty guard: avoids a zero-byte wasm buffer, and an
    // empty document is not well-formed XML either way.
    return const [
      RmlProblem(
        severity: 'error',
        kind: 'syntax',
        message: 'no markup to inspect',
        line: 0,
      ),
    ];
  }
  final source = WasmBuffer.fromBytes(utf8.encode(rml));
  try {
    final response =
        _rmlInspect.callAsFunction(_module, source.pointer, source.size.toJS)
            as js.JSObject;
    final json = () {
      try {
        final data = (response['data'] as js.JSNumber).toDartInt;
        final size = (response['size'] as js.JSNumber).toDartInt;
        if (data == 0 || size <= 0) {
          return '[]';
        }
        // A view over the wasm heap; copy it out before freeing.
        return utf8.decode(RiveWasm.heap(data, size), allowMalformed: true);
      } finally {
        _freeRmlInspect.callAsFunction(_module, response);
      }
    }();
    return RmlProblem.listFromJson(json);
  } finally {
    source.dispose();
  }
}

// An id crosses to wasm as a double, which holds an integer exactly only up
// to 2^53.
void _checkNewId(int value, String name) =>
    RangeError.checkValueInInterval(value, 0, 9007199254740992, name);

/// Diffs a sandbox markup document against its base, both compiled here: the
/// result classifies every change into a ChangeSet the live file can apply,
/// remapping new objects from `(client, firstObject)`. When
/// [markupAvailable] is false, or [base] or [sandbox] is empty, it returns a
/// failure without calling native; an empty [base] is the base's failure.
/// A negative [client] or [firstObject], or one past 2^53, throws an
/// [ArgumentError].
RmlCommitDiff rmlCommitDiff(
  String base,
  String sandbox, {
  required int client,
  required int firstObject,
}) {
  _checkNewId(client, 'client');
  _checkNewId(firstObject, 'firstObject');
  if (!_linked) {
    return const RmlCommitDiff.failure([
      RmlCompileError(line: 0, message: 'markup is not available'),
    ]);
  }
  if (base.isEmpty || sandbox.isEmpty) {
    return RmlCommitDiff.failure(const [
      RmlCompileError(line: 0, message: 'no markup to diff'),
    ], baseFailed: base.isEmpty);
  }
  final baseBuffer = WasmBuffer.fromBytes(utf8.encode(base));
  final sandboxBuffer = WasmBuffer.fromBytes(utf8.encode(sandbox));
  try {
    // callAsFunction tops out at four arguments, so go through call().
    final response =
        _rmlCommitDiff.callMethodVarArgs('call'.toJS, [
              _module,
              baseBuffer.pointer,
              baseBuffer.size.toJS,
              sandboxBuffer.pointer,
              sandboxBuffer.size.toJS,
              client.toJS,
              firstObject.toJS,
            ])
            as js.JSObject;
    try {
      final reportPtr = (response['report'] as js.JSNumber).toDartInt;
      final reportSize = (response['reportSize'] as js.JSNumber).toDartInt;
      final report = reportPtr == 0 || reportSize <= 0
          ? '{}'
          : utf8.decode(
              RiveWasm.heap(reportPtr, reportSize),
              allowMalformed: true,
            );
      final dataPtr = (response['data'] as js.JSNumber).toDartInt;
      final dataSize = (response['size'] as js.JSNumber).toDartInt;
      final changes = dataPtr == 0 || dataSize <= 0
          ? null
          : Uint8List.fromList(RiveWasm.heap(dataPtr, dataSize));
      return RmlCommitDiff.fromJson(report, changes);
    } finally {
      _freeRmlCommitDiff.callAsFunction(_module, response);
    }
  } finally {
    baseBuffer.dispose();
    sandboxBuffer.dispose();
  }
}

/// Converts the bytes of a .rev file into `main.rml`'s markup plus the files
/// it references with `file=`: scripts and shaders with their source, binary
/// assets as byteless files that only name them. Returns null when the bytes
/// are not a readable .rev or [markupAvailable] is false. Throws
/// [RmlIncompleteExport] when the markup has no place for some of the
/// content, and [RmlExportCheckUnavailable] when the wasm module predates
/// that check.
///
/// No file lands on the path `main.rml` or in a top-level folder named
/// `builtins` or `main.rml`; one that would gets another name
/// (`builtins_2/…`).
RmlExportedProject? revToRmlFiles(Uint8List revBytes) {
  if (!_linked || revBytes.isEmpty) {
    return null;
  }
  final convert = _revToRmlFilesV2;
  final free = _freeRmlExportFilesV2;
  if (convert == null || free == null) {
    throw const RmlExportCheckUnavailable();
  }
  final source = WasmBuffer.fromBytes(revBytes);
  try {
    final response =
        convert.callAsFunction(
              _module,
              source.pointer,
              revBytes.length.toJS,
            )
            as js.JSObject;
    try {
      final problems = (response['problems'] as js.JSNumber).toDartInt;
      final problemsSize = (response['problemsSize'] as js.JSNumber).toDartInt;
      if (problems != 0 && problemsSize > 0) {
        throw RmlIncompleteExport(
          RmlIncompleteExport.problemsFromJson(
            utf8.decode(
              RiveWasm.heap(problems, problemsSize),
              allowMalformed: true,
            ),
          ),
        );
      }
      final data = (response['data'] as js.JSNumber).toDartInt;
      final size = (response['size'] as js.JSNumber).toDartInt;
      if (data == 0 || size <= 0) {
        return null;
      }
      // Views over the wasm heap; copy them out before freeing.
      final rml = utf8.decode(RiveWasm.heap(data, size), allowMalformed: true);
      final files = (response['files'] as js.JSNumber).toDartInt;
      final filesSize = (response['filesSize'] as js.JSNumber).toDartInt;
      // Native always sends a bundle, at least its count; none means the
      // copy out failed.
      if (files == 0 || filesSize <= 0) {
        return null;
      }
      final bundle = Uint8List.fromList(RiveWasm.heap(files, filesSize));
      try {
        return RmlExportedProject(
          rml: rml,
          files: decodeRmlExportedFiles(bundle),
        );
      } on FormatException {
        return null;
      }
    } finally {
      free.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}

/// Compiles [rml] against [files]: text files are served as they are, and a
/// file with null bytes is present but compiles without contents. A `file=`
/// the list does not hold is an error naming the asset and path. When
/// [markupAvailable] is false, it returns a failure without calling native.
RmlProjectCompileResult rmlToRevFiles(String rml, List<RmlFileInput> files) {
  if (!_linked) {
    return const RmlProjectCompileResult.failure([
      RmlCompileError(line: 0, message: 'markup is not available'),
    ]);
  }
  if (rml.isEmpty) {
    return const RmlProjectCompileResult.failure([
      RmlCompileError(line: 0, message: 'no markup to compile'),
    ]);
  }
  final source = WasmBuffer.fromBytes(utf8.encode(rml));
  final bundle = WasmBuffer.fromBytes(encodeRmlFileInputs(files));
  try {
    // callAsFunction tops out at four arguments, so go through call().
    final response =
        _rmlToRevFiles.callMethodVarArgs('call'.toJS, [
              _module,
              source.pointer,
              source.size.toJS,
              bundle.pointer,
              bundle.size.toJS,
            ])
            as js.JSObject;
    try {
      final refs = (response['refs'] as js.JSNumber).toDartInt;
      final refsSize = (response['refsSize'] as js.JSNumber).toDartInt;
      final references = refs == 0 || refsSize <= 0
          ? const <RmlFileReference>[]
          : RmlFileReference.listFromJson(
              utf8.decode(RiveWasm.heap(refs, refsSize), allowMalformed: true),
            );
      final data = (response['data'] as js.JSNumber).toDartInt;
      final size = (response['size'] as js.JSNumber).toDartInt;
      if (data != 0 && size > 0) {
        // A view over the wasm heap; copy it out before freeing.
        return RmlProjectCompileResult.success(
          Uint8List.fromList(RiveWasm.heap(data, size)),
          fileReferences: references,
        );
      }
      final error = (response['error'] as js.JSNumber).toDartInt;
      final errorSize = (response['errorSize'] as js.JSNumber).toDartInt;
      if (error != 0 && errorSize > 0) {
        return RmlProjectCompileResult.failure(
          RmlCompileError.listFromJson(
            utf8.decode(RiveWasm.heap(error, errorSize), allowMalformed: true),
          ),
          fileReferences: references,
        );
      }
      return RmlProjectCompileResult.failure(const [
        RmlCompileError(line: 0, message: 'markup compile failed'),
      ], fileReferences: references);
    } finally {
      _freeRmlProjectCompile.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
    bundle.dispose();
  }
}

/// [rmlCommitDiff] over projects: [base] compiles against [baseFiles] and
/// [sandbox] against [sandboxFiles]. A file with null bytes is withheld, so an
/// asset naming it diffs as unchanged without either side holding its bytes.
/// When [markupAvailable] is false, or [base] or [sandbox] is empty, it
/// returns a failure without calling native, and ids are checked, as in
/// [rmlCommitDiff].
RmlCommitDiff rmlCommitDiffFiles({
  required String base,
  required List<RmlFileInput> baseFiles,
  required String sandbox,
  required List<RmlFileInput> sandboxFiles,
  required int client,
  required int firstObject,
}) {
  _checkNewId(client, 'client');
  _checkNewId(firstObject, 'firstObject');
  if (!_linked) {
    return const RmlCommitDiff.failure([
      RmlCompileError(line: 0, message: 'markup is not available'),
    ]);
  }
  if (base.isEmpty || sandbox.isEmpty) {
    return RmlCommitDiff.failure(const [
      RmlCompileError(line: 0, message: 'no markup to diff'),
    ], baseFailed: base.isEmpty);
  }
  final baseBuffer = WasmBuffer.fromBytes(utf8.encode(base));
  final baseFilesBuffer = WasmBuffer.fromBytes(encodeRmlFileInputs(baseFiles));
  final sandboxBuffer = WasmBuffer.fromBytes(utf8.encode(sandbox));
  final sandboxFilesBuffer = WasmBuffer.fromBytes(
    encodeRmlFileInputs(sandboxFiles),
  );
  try {
    // callAsFunction tops out at four arguments, so go through call().
    final response =
        _rmlCommitDiffFiles.callMethodVarArgs('call'.toJS, [
              _module,
              baseBuffer.pointer,
              baseBuffer.size.toJS,
              baseFilesBuffer.pointer,
              baseFilesBuffer.size.toJS,
              sandboxBuffer.pointer,
              sandboxBuffer.size.toJS,
              sandboxFilesBuffer.pointer,
              sandboxFilesBuffer.size.toJS,
              client.toJS,
              firstObject.toJS,
            ])
            as js.JSObject;
    try {
      final reportPtr = (response['report'] as js.JSNumber).toDartInt;
      final reportSize = (response['reportSize'] as js.JSNumber).toDartInt;
      final report = reportPtr == 0 || reportSize <= 0
          ? '{}'
          : utf8.decode(
              RiveWasm.heap(reportPtr, reportSize),
              allowMalformed: true,
            );
      final dataPtr = (response['data'] as js.JSNumber).toDartInt;
      final dataSize = (response['size'] as js.JSNumber).toDartInt;
      final changes = dataPtr == 0 || dataSize <= 0
          ? null
          : Uint8List.fromList(RiveWasm.heap(dataPtr, dataSize));
      return RmlCommitDiff.fromJson(report, changes);
    } finally {
      _freeRmlCommitDiff.callAsFunction(_module, response);
    }
  } finally {
    baseBuffer.dispose();
    baseFilesBuffer.dispose();
    sandboxBuffer.dispose();
    sandboxFilesBuffer.dispose();
  }
}

/// What [revToRiv] needs its caller to make for [rev], whose asset keys carry
/// [scope] when it is a library snapshot. Null when the rev does not decode or
/// [markupAvailable] is false.
RevPayloadPlan? revPayloadSources(Uint8List rev, {String scope = ''}) {
  if (!_linked || rev.isEmpty) {
    return null;
  }
  final scopeBytes = utf8.encode(scope);
  final source = WasmBuffer.fromBytes(rev);
  final scopeSource = WasmBuffer.fromBytes(scopeBytes);
  try {
    final response =
        _revPayloadSources.callAsFunction(
              _module,
              source.pointer,
              rev.length.toJS,
              scopeSource.pointer,
              scopeBytes.length.toJS,
            )
            as js.JSObject;
    return _plan(response);
  } finally {
    scopeSource.dispose();
    source.dispose();
  }
}

RevPayloadPlan? _plan(js.JSObject response) {
  final data = (response['data'] as js.JSNumber).toDartInt;
  final size = (response['size'] as js.JSNumber).toDartInt;
  if (data == 0 || size <= 0) {
    return null;
  }
  try {
    // A view over the wasm heap; copy it out before freeing.
    return decodeRevPayloadPlan(Uint8List.fromList(RiveWasm.heap(data, size)));
  } finally {
    _freeRmlExport.callAsFunction(_module, response);
  }
}

/// Decodes [rev] once, for [revDocumentPayloadSources] and then [revToRiv].
/// The options as the export's request names them, since they decide what
/// the plan lists. Null when the rev does not decode or markup is not linked.
RevDocument? decodeRevDocument(
  Uint8List rev, {
  String scriptLanguage = '',
  Map<String, int> externalMappedIds = const {},
  String mainArtboard = '',
  bool embedAll = false,
  String profile = '',
  bool applyDrafts = true,
}) {
  if (!_linked || rev.isEmpty) {
    return null;
  }
  final options = encodeRevDocumentOptions(
    scriptLanguage,
    externalMappedIds,
    mainArtboard: mainArtboard,
    embedAll: embedAll,
    profile: profile,
    applyDrafts: applyDrafts,
  );
  final source = WasmBuffer.fromBytes(rev);
  final optionSource = WasmBuffer.fromBytes(options);
  try {
    final document =
        (_revDocumentDecode.callAsFunction(
                  _module,
                  source.pointer,
                  rev.length.toJS,
                  optionSource.pointer,
                  options.length.toJS,
                )
                as js.JSNumber)
            .toDartInt;
    return document == 0 ? null : RevDocument(document);
  } finally {
    optionSource.dispose();
    source.dispose();
  }
}

/// As [revPayloadSources], for a document [decodeRevDocument] decoded.
RevPayloadPlan? revDocumentPayloadSources(RevDocument document) => _plan(
  _revDocumentPayloadSources.callAsFunction(_module, document.address.toJS)
      as js.JSObject,
);

/// Links [libraries], the snapshots the plan's requests named, into
/// [document]'s export, and returns the payload key of every script and
/// shader it writes, a library's behind its snapshot's key, in the order the
/// riv holds them, which is the order to sign them in.
List<String> revDocumentScriptOrder(
  RevDocument document, {
  List<RevLibrarySnapshot> libraries = const [],
}) {
  final encoded = encodeRevLibraries(libraries);
  final source = WasmBuffer.fromBytes(encoded);
  try {
    final response =
        _revDocumentScriptOrder.callAsFunction(
              _module,
              document.address.toJS,
              source.pointer,
              encoded.length.toJS,
            )
            as js.JSObject;
    final data = (response['data'] as js.JSNumber).toDartInt;
    final size = (response['size'] as js.JSNumber).toDartInt;
    if (data == 0) {
      return const [];
    }
    try {
      // A view over the wasm heap; copy it out before freeing.
      return decodeRevScriptOrder(
        Uint8List.fromList(RiveWasm.heap(data, size)),
      );
    } finally {
      _freeRmlExport.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}

/// Links [libraries] into [document], as [revDocumentScriptOrder] does, and
/// returns what its export ships and leaves out, and why, without writing
/// the riv. Uses the document up: free it after. Null when the call fails.
RevExportLog? revDocumentExportLog(
  RevDocument document, {
  List<RevLibrarySnapshot> libraries = const [],
}) {
  final encoded = encodeRevLibraries(libraries);
  final source = WasmBuffer.fromBytes(encoded);
  try {
    final response =
        _revDocumentExportLog.callAsFunction(
              _module,
              document.address.toJS,
              source.pointer,
              encoded.length.toJS,
            )
            as js.JSObject;
    final data = (response['data'] as js.JSNumber).toDartInt;
    final size = (response['size'] as js.JSNumber).toDartInt;
    if (data == 0) {
      return null;
    }
    try {
      // A view over the wasm heap; copy it out before freeing.
      return decodeRevExportLog(Uint8List.fromList(RiveWasm.heap(data, size)));
    } finally {
      _freeRmlExport.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}

void freeRevDocument(RevDocument document) =>
    _revDocumentFree.callAsFunction(_module, document.address.toJS);

bool _withWasmBytes(Uint8List bytes, bool Function(WasmBuffer source) use) {
  final source = WasmBuffer.fromBytes(bytes);
  try {
    return use(source);
  } finally {
    source.dispose();
  }
}

/// An empty live copy, or null when [liveRevAvailable] is false.
LiveRev? createLiveRev() {
  if (!_liveRevLinked) {
    return null;
  }
  final live =
      (_liveRevCreate.callAsFunction(_module) as js.JSNumber).toDartInt;
  return live == 0 ? null : LiveRev(live);
}

void freeLiveRev(LiveRev live) =>
    _liveRevFree.callAsFunction(_module, live.address.toJS);

/// Applies one serialized change set to [live], as the editor applies coop
/// changes. False on malformed input, which changes nothing.
bool liveRevApply(LiveRev live, Uint8List changeSet) => _withWasmBytes(
  changeSet,
  (source) =>
      (_liveRevApply.callAsFunction(
                _module,
                live.address.toJS,
                source.pointer,
                changeSet.length.toJS,
              )
              as js.JSBoolean)
          .toDart,
);

/// Replaces everything [live] holds with the objects of [rev]. False when
/// [rev] does not read, which leaves the copy empty.
bool liveRevSeed(LiveRev live, Uint8List rev) => _withWasmBytes(
  rev,
  (source) =>
      (_liveRevSeed.callAsFunction(
                _module,
                live.address.toJS,
                source.pointer,
                rev.length.toJS,
              )
              as js.JSBoolean)
          .toDart,
);

/// Property keys [live] drops from what comes after, changes and seeds
/// alike, as coop never sends them.
void liveRevIgnoreKeys(LiveRev live, List<int> keys) {
  final encoded = encodeLiveRevKeys(keys);
  _withWasmBytes(encoded, (source) {
    _liveRevIgnoreKeys.callAsFunction(
      _module,
      live.address.toJS,
      source.pointer,
      encoded.length.toJS,
    );
    return true;
  });
}

void liveRevWipe(LiveRev live) =>
    _liveRevWipe.callAsFunction(_module, live.address.toJS);

/// Bumped by every apply, seed and wipe.
int liveRevRevision(LiveRev live) =>
    (_liveRevRevision.callAsFunction(_module, live.address.toJS)
            as js.JSNumber)
        .toDartInt;

int liveRevObjectCount(LiveRev live) =>
    (_liveRevObjectCount.callAsFunction(_module, live.address.toJS)
            as js.JSNumber)
        .toDartInt;

/// What [live] holds now, which later changes leave alone.
LiveRevSnapshot liveRevSnapshot(LiveRev live) => LiveRevSnapshot(
  (_liveRevSnapshot.callAsFunction(_module, live.address.toJS)
          as js.JSNumber)
      .toDartInt,
);

void freeLiveRevSnapshot(LiveRevSnapshot snapshot) =>
    _liveRevSnapshotFree.callAsFunction(_module, snapshot.address.toJS);

/// [snapshot] as a canonical rev: objects by id, properties by key.
Uint8List? liveRevSnapshotRev(LiveRevSnapshot snapshot) {
  final response =
      _liveRevSnapshotRev.callAsFunction(_module, snapshot.address.toJS)
          as js.JSObject;
  final data = (response['data'] as js.JSNumber).toDartInt;
  final size = (response['size'] as js.JSNumber).toDartInt;
  if (data == 0) {
    return null;
  }
  try {
    // A view over the wasm heap; copy it out before freeing.
    return Uint8List.fromList(RiveWasm.heap(data, size));
  } finally {
    _freeRmlExport.callAsFunction(_module, response);
  }
}

/// As [decodeRevDocument], from what a live copy held.
RevDocument? decodeRevDocumentSnapshot(
  LiveRevSnapshot snapshot, {
  String scriptLanguage = '',
  Map<String, int> externalMappedIds = const {},
  String mainArtboard = '',
  bool embedAll = false,
  String profile = '',
  bool applyDrafts = true,
}) {
  if (!_liveRevLinked) {
    return null;
  }
  final options = encodeRevDocumentOptions(
    scriptLanguage,
    externalMappedIds,
    mainArtboard: mainArtboard,
    embedAll: embedAll,
    profile: profile,
    applyDrafts: applyDrafts,
  );
  final optionSource = WasmBuffer.fromBytes(options);
  try {
    final document =
        (_revDocumentDecodeSnapshot.callAsFunction(
                  _module,
                  snapshot.address.toJS,
                  optionSource.pointer,
                  options.length.toJS,
                )
                as js.JSNumber)
            .toDartInt;
    return document == 0 ? null : RevDocument(document);
  } finally {
    optionSource.dispose();
  }
}

Uint8List? _heapCopy(js.JSObject response, String data, String size) {
  final pointer = (response[data] as js.JSNumber).toDartInt;
  final length = (response[size] as js.JSNumber).toDartInt;
  return pointer == 0 || length <= 0
      ? null
      : Uint8List.fromList(RiveWasm.heap(pointer, length));
}

/// Exports [request]'s rev with the C++ exporter, rml's revToRiv.
RevToRivResult revToRiv(RevToRivRequest request) {
  _requireLinked();
  final encoded = encodeRevToRivRequest(request);
  final source = WasmBuffer.fromBytes(encoded);
  try {
    final document = request.document;
    final response =
        (document == null
                ? _revToRiv.callAsFunction(
                    _module,
                    source.pointer,
                    encoded.length.toJS,
                  )
                : _revDocumentToRiv.callAsFunction(
                    _module,
                    document.address.toJS,
                    source.pointer,
                    encoded.length.toJS,
                  ))
            as js.JSObject;
    try {
      final report = _heapCopy(response, 'report', 'reportSize');
      return decodeRevToRivResult(
        _heapCopy(response, 'data', 'size'),
        _heapCopy(response, 'files', 'filesSize'),
        report == null ? null : utf8.decode(report),
      );
    } finally {
      _freeRmlRiv.callAsFunction(_module, response);
    }
  } finally {
    source.dispose();
  }
}
