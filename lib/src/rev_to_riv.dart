import 'dart:convert';
import 'dart:typed_data';

import 'package:rive_native/src/rml_files.dart';
import 'package:rive_native/src/utilities/binary_buffer/binary_reader.dart';
import 'package:rive_native/src/utilities/binary_buffer/binary_writer.dart';

/// A script or shader a rev's riv needs compiled, under the key [revScriptKey]
/// gives its [modulePath], which [RevAssetPayload.name] has to carry.
class RevScriptSource {
  final String name;
  final String folderPath;
  final String source;

  /// `luau`, `as` or `wgsl`.
  final String extension;

  const RevScriptSource({
    required this.name,
    required this.folderPath,
    required this.source,
    required this.extension,
  });

  String get modulePath => folderPath.isEmpty ? name : '$folderPath/$name';
}

/// One fetch an asset of a rev needs. Its bytes become a payload under each of
/// [keys], or, for a [library], the snapshot under its one key.
class RevAssetRequest {
  final int assetId;
  final String conversionType;
  final String parameters;
  final bool original;
  final bool layerImage;
  final bool library;
  final int libraryId;
  final int libraryVersionId;
  final List<String> keys;

  const RevAssetRequest({
    required this.assetId,
    required this.conversionType,
    required this.parameters,
    required this.original,
    required this.layerImage,
    required this.library,
    required this.libraryId,
    required this.libraryVersionId,
    required this.keys,
  });
}

/// What [revToRiv] needs its caller to make for a rev, [scripts] in the order
/// an aggregate signature covers them.
class RevPayloadPlan {
  final List<RevScriptSource> scripts;
  final List<RevAssetRequest> assets;

  const RevPayloadPlan({required this.scripts, required this.assets});
}

/// How a record or list input of a script, or a field of one of its @data
/// classes, packs, as rml's PackedField: what the compiler reports for it.
class RevPackedField {
  final String name;

  /// rasc's PackedCode.
  final int code;

  /// A record, nullable record or list: the @data class it holds.
  final String className;

  /// A record or list input: the layout hash its bytes start with.
  final int layout;

  /// Its slot among the script's inputs, or its class's fields.
  final int slot;
  final bool hasDefault;
  final double numberDefault;
  final String stringDefault;

  /// A Vector's declared x, y and z.
  final (double, double, double) vectorDefault;
  final bool editTime;

  /// The names it went by before (`@was`).
  final List<String> was;

  const RevPackedField({
    required this.name,
    this.code = 0,
    this.className = '',
    this.layout = 0,
    this.slot = 0,
    this.hasDefault = false,
    this.numberDefault = 0,
    this.stringDefault = '',
    this.vectorDefault = (0, 0, 0),
    this.editTime = false,
    this.was = const [],
  });
}

/// How a script's records pack into the riv, as rml's PackedRecords: its
/// record and list [inputs], the @data [classes] they are made of, its
/// `@editTime` inputs and every input it [declared]. Empty [inputs] ship its
/// records as objects.
class RevPackedRecords {
  final List<RevPackedField> inputs;
  final Map<String, List<RevPackedField>> classes;
  final List<String> editTimeInputs;
  final List<RevPackedField> declared;

  const RevPackedRecords({
    this.inputs = const [],
    this.classes = const {},
    this.editTimeInputs = const [],
    this.declared = const [],
  });
}

/// A compiled script or a fetched asset, under the name [RevPayloadPlan]
/// gave it.
class RevAssetPayload {
  final String name;
  final Uint8List? contents;

  /// The aggregate signature, on any one script.
  final Uint8List? signature;
  final bool isModule;
  final bool isAnimaScript;
  final bool layerImage;
  final int implementedMethods;
  final int scriptProtocol;

  /// A hosted asset's 16 byte CDN id.
  final Uint8List? cdnUuid;

  /// A script's: how its records pack.
  final RevPackedRecords packedRecords;
  /// The key the editor's script VM registered the script's generator
  /// under this session, which only the editor's own runtime file carries.
  /// 0 leaves it unset.
  final int generatorFunctionRef;

  const RevAssetPayload({
    required this.name,
    this.contents,
    this.signature,
    this.isModule = false,
    this.isAnimaScript = false,
    this.layerImage = false,
    this.implementedMethods = allImplementedMethods,
    this.scriptProtocol = 0,
    this.cdnUuid,
    this.packedRecords = const RevPackedRecords(),
    this.generatorFunctionRef = 0,
  });

  /// ScriptAsset.serializedImplementedMethods' default.
  static const int allImplementedMethods = 2097151;
}

/// The name the export looks a script or shader's payload up by, as rml's
/// revScriptKey builds it: its module path, behind `#` and its snapshot's key
/// for a library's. A host path that starts with `#` doubles it, so no host
/// script can take a library's payload. A [shader]'s path ends in `.wgsl`, so
/// a script and a shader at one module path each take their own payload. A
/// script's path that ends in `.wgsl` or `!` takes a `!`, so no script's key
/// ends as a shader's does.
String revScriptKey(String modulePath,
    {String library = '', bool shader = false}) {
  final path = shader
      ? '$modulePath.wgsl'
      : modulePath.endsWith('.wgsl') || modulePath.endsWith('!')
          ? '$modulePath!'
          : modulePath;
  if (library.isNotEmpty) {
    return '#$library/$path';
  }
  return path.startsWith('#') ? '#$path' : path;
}

/// A library snapshot a rev imports, under the key its request named.
class RevLibrarySnapshot {
  final String key;
  final Uint8List rev;

  const RevLibrarySnapshot({required this.key, required this.rev});
}

/// The export type every binary asset takes, as RuntimeExporter's
/// exportTypeOverride.
enum RevExportType { embedded, referenced, hosted }

/// A rev our C++ exporter decoded once, planned by revDocumentPayloadSources
/// and then exported through [RevToRivRequest], once each, and freed with
/// freeRevDocument. Only an address, so it crosses into an isolate.
class RevDocument {
  final int address;

  const RevDocument(this.address);
}

/// The C++ copy of an open file, kept current from the change sets the
/// editor applies (rive_codec's LiveRev). Made by createLiveRev, freed with
/// freeLiveRev, and used only on the isolate that made it.
class LiveRev {
  final int address;

  const LiveRev(this.address);
}

/// What a [LiveRev] held when liveRevSnapshot took it. It never changes, so
/// decodeRevDocumentSnapshot can read it on another isolate while the copy
/// goes on taking changes. Only an address; free it with
/// freeLiveRevSnapshot, on any isolate.
class LiveRevSnapshot {
  final int address;

  const LiveRevSnapshot(this.address);
}

/// [keys] framed for liveRevIgnoreKeys: a count, then each key.
Uint8List encodeLiveRevKeys(List<int> keys) {
  final writer = BinaryWriter();
  writer.writeVarUint(keys.length);
  keys.forEach(writer.writeVarUint);
  return writer.uint8Buffer;
}

/// A rev's ship export, as the editor hands RuntimeExporter.export its
/// options. Ids are `client:object`.
class RevToRivRequest {
  /// Null when [document] holds the rev.
  final Uint8List? rev;
  final RevDocument? document;
  final int fileId;
  final Uint8List? watermarkRev;
  final String mainArtboard;
  final String mainAnimation;
  final RevExportType? exportTypeOverride;
  final bool embedAll;
  final bool conditionallyExportRuntime;

  /// The export profile's id, empty for the whole file.
  final String profile;

  /// False to export what draft spaces hold too, as previews and renders do.
  final bool applyDrafts;

  /// The language a ported file's scripts ship in, `luau` or `as`.
  final String scriptLanguage;
  final Map<String, int> externalMappedIds;
  final Uint8List? animaScriptModule;
  final List<RevAssetPayload> payloads;
  final List<RevLibrarySnapshot> libraries;

  /// The riv another exporter made of the same file, for the result to say
  /// how ours differs from it.
  final Uint8List? compareWith;

  const RevToRivRequest({
    this.rev,
    this.document,
    this.fileId = 0,
    this.watermarkRev,
    this.mainArtboard = '',
    this.mainAnimation = '',
    this.exportTypeOverride,
    this.embedAll = false,
    this.conditionallyExportRuntime = false,
    this.profile = '',
    this.applyDrafts = true,
    this.scriptLanguage = '',
    this.externalMappedIds = const {},
    this.animaScriptModule,
    this.payloads = const [],
    this.libraries = const [],
    this.compareWith,
  }) : assert((rev == null) != (document == null));
}

/// A missing library: what the host calls it and the snapshot it names.
class RevMissingLibrary {
  final String name;
  final String assetId;
  final int libraryId;

  const RevMissingLibrary({
    required this.name,
    required this.assetId,
    required this.libraryId,
  });
}

/// The riv, or the errors that stopped it, with what the export left out and
/// the referenced assets to ship beside it.
class RevToRivResult {
  final Uint8List? riv;
  final List<RmlExportedFile> referencedAssets;
  final List<RmlCompileError> errors;
  final List<String> omissions;
  final List<RevMissingLibrary> missingLibraries;

  /// The payload each script and shader wrote in band, in the order the riv
  /// holds them, which a signature over them has to follow. Empty for one
  /// whose bytes came from the rev itself.
  final List<String> inBandPayloadKeys;

  /// How the riv differs, object by object, from the request's compareWith:
  /// empty when it does not, null when the request named none or the export
  /// failed.
  final String? difference;

  const RevToRivResult({
    this.riv,
    this.referencedAssets = const [],
    this.errors = const [],
    this.omissions = const [],
    this.missingLibraries = const [],
    this.inBandPayloadKeys = const [],
    this.difference,
  });

  bool get isSuccess => riv != null && errors.isEmpty;
}

const int _requestOriginal = 1;
const int _requestLayerImage = 2;
const int _requestLibrary = 4;
const int _rivEmbedAll = 1;
const int _rivConditionallyExportRuntime = 2;
const int _rivSkipDrafts = 4;
const int _payloadIsModule = 1;
const int _payloadIsAnimaScript = 2;
const int _payloadLayerImage = 4;

/// Decodes the plan native sends back, in rml_binding.cpp's framing.
RevPayloadPlan decodeRevPayloadPlan(Uint8List bytes) {
  final reader = BinaryReader.fromList(bytes);
  final scripts = [
    for (var i = reader.readVarUint(); i > 0; i--)
      RevScriptSource(
        name: reader.readString(),
        folderPath: reader.readString(),
        source: reader.readString(),
        extension: reader.readString(),
      ),
  ];
  final assets = <RevAssetRequest>[];
  for (var i = reader.readVarUint(); i > 0; i--) {
    final assetId = reader.readVarUint();
    final conversionType = reader.readString();
    final parameters = reader.readString();
    final flags = reader.readVarUint();
    final libraryId = reader.readVarUint();
    final libraryVersionId = reader.readVarUint();
    assets.add(
      RevAssetRequest(
        assetId: assetId,
        conversionType: conversionType,
        parameters: parameters,
        original: flags & _requestOriginal != 0,
        layerImage: flags & _requestLayerImage != 0,
        library: flags & _requestLibrary != 0,
        libraryId: libraryId,
        libraryVersionId: libraryVersionId,
        keys: [
          for (var k = reader.readVarUint(); k > 0; k--) reader.readString(),
        ],
      ),
    );
  }
  return RevPayloadPlan(scripts: scripts, assets: assets);
}

void _writeBytes(BinaryWriter writer, Uint8List? bytes) {
  writer.writeVarUint(bytes?.length ?? 0);
  if (bytes != null) {
    writer.write(bytes);
  }
}

void _writeExternalIds(BinaryWriter writer, Map<String, int> ids) {
  writer.writeVarUint(ids.length);
  ids.forEach((id, index) {
    writer.writeString(id);
    writer.writeVarUint(index);
  });
}

/// Encodes what a document's request will name, as [encodeRevToRivRequest]
/// frames them.
Uint8List encodeRevDocumentOptions(
  String scriptLanguage,
  Map<String, int> externalMappedIds, {
  String mainArtboard = '',
  bool embedAll = false,
  String profile = '',
  bool applyDrafts = true,
}) {
  final writer = BinaryWriter(alignment: 256);
  writer.writeString(scriptLanguage);
  _writeExternalIds(writer, externalMappedIds);
  writer.writeString(mainArtboard);
  writer.writeVarUint(
      (embedAll ? _rivEmbedAll : 0) | (applyDrafts ? 0 : _rivSkipDrafts));
  writer.writeString(profile);
  return writer.uint8Buffer;
}

/// Encodes [request] in rml_binding.cpp's framing.
Uint8List encodeRevToRivRequest(RevToRivRequest request) {
  final writer = BinaryWriter(alignment: 1 << 16);
  _writeBytes(writer, request.rev);
  writer.writeVarUint(request.fileId);
  _writeBytes(writer, request.watermarkRev);
  writer.writeString(request.mainArtboard);
  writer.writeString(request.mainAnimation);
  writer.writeString(request.profile);
  final exportType = request.exportTypeOverride;
  writer.writeVarUint(exportType == null ? 0 : exportType.index + 1);
  writer.writeVarUint(
    (request.embedAll ? _rivEmbedAll : 0) |
        (request.conditionallyExportRuntime
            ? _rivConditionallyExportRuntime
            : 0) |
        (request.applyDrafts ? 0 : _rivSkipDrafts),
  );
  writer.writeString(request.scriptLanguage);
  _writeExternalIds(writer, request.externalMappedIds);
  _writeBytes(writer, request.animaScriptModule);
  writer.writeVarUint(request.payloads.length);
  for (final payload in request.payloads) {
    writer.writeString(payload.name);
    _writeBytes(writer, payload.contents);
    _writeBytes(writer, payload.signature);
    writer.writeVarUint(
      (payload.isModule ? _payloadIsModule : 0) |
          (payload.isAnimaScript ? _payloadIsAnimaScript : 0) |
          (payload.layerImage ? _payloadLayerImage : 0),
    );
    writer.writeVarUint(payload.implementedMethods);
    writer.writeVarUint(payload.scriptProtocol);
    _writeBytes(writer, payload.cdnUuid);
    _writePackedRecords(writer, payload.packedRecords);
    writer.writeVarUint(payload.generatorFunctionRef);
  }
  _writeLibraries(writer, request.libraries);
  _writeBytes(writer, request.compareWith);
  return writer.uint8Buffer;
}

const int _packedHasDefault = 1;
const int _packedEditTime = 2;

void _writePackedField(BinaryWriter writer, RevPackedField field) {
  writer.writeString(field.name);
  writer.writeVarUint(field.code);
  writer.writeString(field.className);
  writer.writeUint32(field.layout);
  writer.writeVarUint(field.slot);
  writer.writeVarUint(
    (field.hasDefault ? _packedHasDefault : 0) |
        (field.editTime ? _packedEditTime : 0),
  );
  writer.writeFloat64(field.numberDefault);
  writer.writeString(field.stringDefault);
  final (x, y, z) = field.vectorDefault;
  writer
    ..writeFloat64(x)
    ..writeFloat64(y)
    ..writeFloat64(z);
  writer.writeVarUint(field.was.length);
  field.was.forEach(writer.writeString);
}

void _writePackedFields(BinaryWriter writer, List<RevPackedField> fields) {
  writer.writeVarUint(fields.length);
  for (final field in fields) {
    _writePackedField(writer, field);
  }
}

void _writePackedRecords(BinaryWriter writer, RevPackedRecords packed) {
  _writePackedFields(writer, packed.inputs);
  writer.writeVarUint(packed.classes.length);
  packed.classes.forEach((name, fields) {
    writer.writeString(name);
    _writePackedFields(writer, fields);
  });
  writer.writeVarUint(packed.editTimeInputs.length);
  packed.editTimeInputs.forEach(writer.writeString);
  _writePackedFields(writer, packed.declared);
}

void _writeLibraries(BinaryWriter writer, List<RevLibrarySnapshot> libraries) {
  writer.writeVarUint(libraries.length);
  for (final library in libraries) {
    writer.writeString(library.key);
    _writeBytes(writer, library.rev);
  }
}

/// Encodes the snapshots a document links, as [encodeRevToRivRequest] frames
/// them.
Uint8List encodeRevLibraries(List<RevLibrarySnapshot> libraries) {
  final writer = BinaryWriter(alignment: 1 << 16);
  _writeLibraries(writer, libraries);
  return writer.uint8Buffer;
}

/// Decodes the script order rml_binding.cpp frames.
List<String> decodeRevScriptOrder(Uint8List bytes) {
  final reader = BinaryReader.fromList(bytes);
  return [for (var k = reader.readVarUint(); k > 0; k--) reader.readString()];
}

/// Why an export ships, or leaves out, one artboard or asset. In the order
/// of rml.hpp's ExportLogReason, which the log frames by index.
enum RevExportReason {
  /// Artboards that ship, as the editor's ExportInclusion names them.
  defaultArtboard,
  picked,
  pickedSpace,
  component,
  forced,
  requested,
  viewModelValue,
  dependency,

  /// embedAll ships everything.
  everything,

  /// An asset something that ships uses.
  used,

  /// A shader, which ships unless prevented.
  always,

  /// A script of a file whose requires no compile has verified yet: every
  /// script ships.
  unverified,

  /// Left out.
  draft,
  prevented,
  unused,

  /// A script only the editor runs (tests, file formats).
  editorOnly,

  /// A script in the language the file no longer runs on.
  otherLanguage,
}

/// One artboard or asset in a [RevExportLog].
class RevExportLogEntry {
  /// Its id in its own file (`client:object`), and the key of the library
  /// snapshot that file is, empty for the host.
  final String id;
  final String library;
  final String name;

  /// Its core type, as `ArtboardBase` or `ImageAsset`.
  final String type;
  final bool ships;
  final RevExportReason reason;

  /// An asset something that ships uses, whatever it is set to: prevented,
  /// it is missing at runtime.
  final bool used;

  /// For a dependency, what first reached it (an artboard, or the script
  /// that requires a script), in its own file; empty otherwise.
  final String from;
  final String fromLibrary;

  const RevExportLogEntry({
    required this.id,
    this.library = '',
    required this.name,
    required this.type,
    required this.ships,
    required this.reason,
    this.used = false,
    this.from = '',
    this.fromLibrary = '',
  });

  @override
  String toString() => '$name ($type ${library.isEmpty ? '' : '$library/'}'
      '$id): ${ships ? 'ships' : 'left out'}, ${reason.name}'
      '${from.isEmpty ? '' : ' from ${fromLibrary.isEmpty ? '' : '$fromLibrary/'}$from'}'
      '${used ? ', used' : ''}';
}

/// What our C++ exporter ships and leaves out of a file, and why, decided
/// as its export decides it.
class RevExportLog {
  /// Why the export cannot start (an unknown profile); the rest is empty
  /// then.
  final String error;

  /// Nothing to export: drafts took every artboard, or the profile picks
  /// none that can ship.
  final bool blocked;

  /// The artboard written first, empty when [blocked] or the file has none.
  final String defaultArtboard;

  /// The host's artboards, then the libraries' that ship or that something
  /// imports.
  final List<RevExportLogEntry> artboards;

  /// The host's own images, fonts, audio, blobs, scripts and shaders. Empty
  /// when [blocked].
  final List<RevExportLogEntry> assets;

  const RevExportLog({
    this.error = '',
    this.blocked = false,
    this.defaultArtboard = '',
    this.artboards = const [],
    this.assets = const [],
  });
}

const int _logEntryShips = 1;
const int _logEntryUsed = 2;

List<RevExportLogEntry> _readLogEntries(BinaryReader reader) => [
      for (var k = reader.readVarUint(); k > 0; k--)
        () {
          final id = reader.readString();
          final library = reader.readString();
          final name = reader.readString();
          final type = reader.readString();
          final flags = reader.readVarUint();
          final reason = reader.readVarUint();
          return RevExportLogEntry(
            id: id,
            library: library,
            name: name,
            type: type,
            ships: flags & _logEntryShips != 0,
            used: flags & _logEntryUsed != 0,
            reason: reason < RevExportReason.values.length
                ? RevExportReason.values[reason]
                : RevExportReason.unused,
            from: reader.readString(),
            fromLibrary: reader.readString(),
          );
        }(),
    ];

/// The log rml_binding.cpp frames.
RevExportLog decodeRevExportLog(Uint8List bytes) {
  final reader = BinaryReader.fromList(bytes);
  final error = reader.readString();
  final blocked = reader.readVarUint() != 0;
  final defaultArtboard = reader.readString();
  final artboards = _readLogEntries(reader);
  return RevExportLog(
    error: error,
    blocked: blocked,
    defaultArtboard: defaultArtboard,
    artboards: artboards,
    assets: _readLogEntries(reader),
  );
}

/// Builds the result from what native sent back: [report] is its JSON, and
/// [riv] and [files] are null when the export failed.
RevToRivResult decodeRevToRivResult(
  Uint8List? riv,
  Uint8List? files,
  String? report,
) {
  if (report == null) {
    return const RevToRivResult(
      errors: [
        RmlCompileError(line: 0, message: 'the export sent back no report'),
      ],
    );
  }
  final json = jsonDecode(report) as Map<String, dynamic>;
  final errors = RmlCompileError.listFromJson(jsonEncode(json['errors']));
  return RevToRivResult(
    riv: errors.isEmpty ? riv : null,
    referencedAssets: files == null ? const [] : decodeRmlExportedFiles(files),
    errors: errors,
    omissions: (json['omissions'] as List).cast<String>(),
    inBandPayloadKeys: (json['inBandPayloadKeys'] as List).cast<String>(),
    difference: json['difference'] as String?,
    missingLibraries: [
      for (final entry
          in (json['missingLibraries'] as List).cast<Map<String, dynamic>>())
        RevMissingLibrary(
          name: entry['name'] as String,
          assetId: entry['assetId'] as String,
          libraryId: entry['libraryId'] as int,
        ),
    ],
  );
}
