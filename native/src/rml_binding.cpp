/*
 * Copyright 2025 Rive
 */

// Markup (.rml) conversion, both directions. Export: the editor already
// builds .rev bytes for backup export; revToRml converts those, in memory,
// into the markup document -- the same conversion rive_rml_generator performs
// on files. Import: rmlToRev compiles a markup document back into .rev bytes,
// which is how the editor turns a committed .rml (its bundled TextInput
// library) into the bytes the library machinery expects.

#include "rive_native/external.hpp"

#include "rive/core/binary_reader.hpp"
#include "rive/core/binary_writer.hpp"
#include "rive/core/vector_binary_writer.hpp"
#include "rive/span.hpp"
#include "rml/embedded_compile_io.hpp"
#include "rml/file_map_compile_io.hpp"
#include "rml/inspect.hpp"
#include "rml/riv_compare.hpp"
#include "rml/rml.hpp"
#include "rml/sandbox_commit.hpp"
#include "rml/schema.hpp"
#include "rml/core_to_rml_exporter.hpp"
#include "src/helper/json_string.hpp"
#include "rml/rev_to_core_loader.hpp"
#include "rive_codec/live_rev.hpp"

#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

// The converted document on its way to Dart: malloc'd utf-8 bytes the caller
// copies out and then hands to freeRmlExport.
struct RmlExportResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
#else
  uint8_t* data;
#endif
  size_t size;
};

// The compiled rev on its way to Dart, or the errors that stopped it: exactly
// one of the two pairs is set. `error` is a utf-8 JSON array of
// {"line", "message", "id"} -- the compiler's own, in the order it reported
// them, then one entry for each file= this converter could not read. Both
// buffers are malloc'd; the caller copies them out and then hands the
// response to freeRmlCompile.
struct RmlCompileResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr error;
  size_t errorSize;
#else
  uint8_t* data;
  size_t size;
  char* error;
  size_t errorSize;
#endif
};

// Copies `size` bytes into a fresh malloc'd buffer the caller frees, and
// reports it through the response's (pointer, size) pair. False leaves the
// pair as it found it: nothing to copy, or nothing to copy into.
template <typename T>
static bool copyOut(const void* source, size_t size, T* data, size_t* outSize)
{
  if (source == nullptr || size == 0)
  {
    return false;
  }
  void* buffer = malloc(size);
  if (buffer == nullptr)
  {
    return false;
  }
  memcpy(buffer, source, size);
  // T is the response's pointer field: a real pointer natively, a WasmPtr
  // under emscripten, where pointers are the 32 bits that cast holds.
  *data = (T)buffer;
  *outSize = size;
  return true;
}

// Converts rev bytes to markup, leaving every payload embedded: an export has
// nowhere to put sibling files, so external-file mode is not offered here.
static bool revToRmlInternal(
    const uint8_t* bytes,
    size_t length,
    RmlExportResponse* response)
{
  if (bytes == nullptr || length == 0 || response == nullptr)
  {
    return false;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  rive::rml::RevToCoreLoader rev;
  if (!rev.read(reader))
  {
    return false;
  }
  std::string
      rml = rive::rml::CoreToRmlExporter(rev.objects()).writeRmlDocument().rml;
  if (rml.empty())
  {
    return false;
  }
  return copyOut(rml.data(), rml.size(), &response->data, &response->size);
}

static void freeRmlExportInternal(RmlExportResponse* response)
{
  if (response == nullptr || response->data == 0)
  {
    return;
  }
  free(reinterpret_cast<void*>(response->data));
  response->data = 0;
  response->size = 0;
}

// What these compiles do about structure: report it, not refuse it. They
// check a sandbox, whose base may be a live file already carrying a problem,
// and inspect reports every one; the commit is where structure is refused,
// in diffSandbox, and only what the sandbox adds.
static rive::rml::RevOptions collectingStructure()
{
  rive::rml::RevOptions options;
  options.structure = rive::rml::StructureCheck::collect;
  return options;
}

// Compiles a markup document into rev bytes. Every payload has to be embedded
// in the document: no AssetPayloads are supplied, and a file= reference has no
// directory to resolve against, so both are reported as errors rather than
// dropped.
static void rmlToRevInternal(
    const uint8_t* bytes,
    size_t length,
    RmlCompileResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  response->error = 0;
  response->errorSize = 0;
  if (bytes == nullptr || length == 0)
  {
    return;
  }
  rive::rml::EmbeddedCompileIO io;
  auto result = rive::rml::toRev(
      std::string(reinterpret_cast<const char*>(bytes), length),
      io,
      rive::Span<const rive::rml::AssetPayload>(),
      collectingStructure());
  std::vector<rive::rml::Error> errors = io.compileErrors(result);
  if (!errors.empty())
  {
    std::string json = rive::rml::errorsJson(errors);
    copyOut(json.data(), json.size(), &response->error, &response->errorSize);
    return;
  }
  copyOut(io.bytes.data(), io.bytes.size(), &response->data, &response->size);
}

static void freeRmlCompileInternal(RmlCompileResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  if (response->data != 0)
  {
    free(reinterpret_cast<void*>(response->data));
    response->data = 0;
  }
  if (response->error != 0)
  {
    free(reinterpret_cast<void*>(response->error));
    response->error = 0;
  }
  response->size = 0;
  response->errorSize = 0;
}

// Plain text or JSON on its way to Dart: malloc'd utf-8 bytes the caller
// copies out and then hands to freeRmlSchemaText. data stays 0 for a schema
// search/list result with nothing to say (an empty document, not an error);
// rmlSchemaDescribe additionally uses it to mean "unknown type".
struct RmlSchemaTextResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
#else
  uint8_t* data;
#endif
  size_t size;
};

// Every core type's schema ships in the binary (core_registry.hpp), unlike
// revToRml/rmlToRev above, which need bytes from the caller: describe/search/
// list read nothing but that table.
static bool rmlSchemaDescribeInternal(
    const uint8_t* typeName,
    size_t typeNameLength,
    bool includeEditorOnly,
    bool animatableOnly,
    bool bindableOnly,
    bool json,
    RmlSchemaTextResponse* response)
{
  if (response == nullptr)
  {
    return false;
  }
  response->data = 0;
  response->size = 0;
  if (typeName == nullptr || typeNameLength == 0)
  {
    return false;
  }
  std::string name(reinterpret_cast<const char*>(typeName), typeNameLength);
  std::string out = json ? rive::rml::schema::describeTypeJson(
                               name,
                               includeEditorOnly,
                               animatableOnly,
                               bindableOnly)
                         : rive::rml::schema::describeTypeText(
                               name,
                               includeEditorOnly,
                               animatableOnly,
                               bindableOnly);
  return copyOut(out.data(), out.size(), &response->data, &response->size);
}

static void rmlSchemaSearchInternal(
    const uint8_t* text,
    size_t textLength,
    bool json,
    RmlSchemaTextResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  std::string needle = (text != nullptr && textLength > 0)
                           ? std::string(
                                 reinterpret_cast<const char*>(text),
                                 textLength)
                           : std::string();
  std::vector<rive::rml::schema::SchemaMatch>
      matches = rive::rml::schema::searchMatches(needle);
  std::string out = json ? rive::rml::schema::searchMatchesJson(matches)
                         : rive::rml::schema::searchMatchesText(matches);
  copyOut(out.data(), out.size(), &response->data, &response->size);
}

static void rmlSchemaTypesInternal(bool json, RmlSchemaTextResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  std::vector<std::string> names = rive::rml::schema::typeNames();
  std::string out = json ? rive::rml::schema::typeNamesJson(names)
                         : rive::rml::schema::typeNamesText(names);
  copyOut(out.data(), out.size(), &response->data, &response->size);
}

static void freeRmlSchemaTextInternal(RmlSchemaTextResponse* response)
{
  if (response == nullptr || response->data == 0)
  {
    return;
  }
  free(reinterpret_cast<void*>(response->data));
  response->data = 0;
  response->size = 0;
}

// The inspect problems JSON array on its way to Dart: malloc'd utf-8 bytes
// the caller copies out and then hands to freeRmlInspect. Always at least
// "[]", so data is never 0 for a call that reached copyOut.
struct RmlInspectResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
#else
  uint8_t* data;
#endif
  size_t size;
};

// Treats `rml` as one document -- no fragments, default InspectOptions --
// the same shape a single .rml file's contents take. Parse failures come
// back as problems (kind "syntax") rather than as a separate error path:
// rive::rml::inspect already folds them in.
static void rmlInspectInternal(
    const uint8_t* rml,
    size_t rmlLength,
    RmlInspectResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  std::string source = (rml != nullptr && rmlLength > 0)
                           ? std::string(
                                 reinterpret_cast<const char*>(rml),
                                 rmlLength)
                           : std::string();
  rive::rml::InspectResult result = rive::rml::inspect(source);
  std::string out = rive::rml::problemsJson(result.problems);
  copyOut(out.data(), out.size(), &response->data, &response->size);
}

static void freeRmlInspectInternal(RmlInspectResponse* response)
{
  if (response == nullptr || response->data == 0)
  {
    return;
  }
  free(reinterpret_cast<void*>(response->data));
  response->data = 0;
  response->size = 0;
}

// The classified commit diff on its way to Dart: the ChangeSet's wire bytes
// (set only when both documents compile) and the JSON report (always set).
// Both buffers are malloc'd; the caller copies them out and then hands the
// response to freeRmlCommitDiff.
struct RmlCommitDiffResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr report;
  size_t reportSize;
#else
  uint8_t* data;
  size_t size;
  char* report;
  size_t reportSize;
#endif
};

// Null/zero-length input becomes an empty document, mirroring
// rmlInspectInternal's guard.
static std::string toRmlString(const uint8_t* bytes, size_t length)
{
  if (bytes == nullptr || length == 0)
  {
    return std::string();
  }
  return std::string(reinterpret_cast<const char*>(bytes), length);
}

// Compiles base and sandbox and diffs them (rive::rml::diffSandbox). Both
// documents get the same treatment as rmlToRev: every payload has to be
// embedded, so a file= reference is reported rather than resolved.
static void rmlCommitDiffInternal(
    const uint8_t* base,
    size_t baseLength,
    const uint8_t* sandbox,
    size_t sandboxLength,
    uint64_t client,
    uint64_t firstObject,
    RmlCommitDiffResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  response->report = 0;
  response->reportSize = 0;
  std::string baseRml = toRmlString(base, baseLength);
  std::string sandboxRml = toRmlString(sandbox, sandboxLength);
  rive::codec::CoopId firstNewId{client, firstObject};
  rive::rml::SandboxCommit commit = rive::rml::diffSandbox(
      baseRml,
      sandboxRml,
      firstNewId);
  std::string report = rive::rml::sandboxCommitJson(commit);
  copyOut(
      report.data(),
      report.size(),
      &response->report,
      &response->reportSize);
  if (commit.errors.empty())
  {
    std::vector<uint8_t> bytes;
    commit.changes.serialize(bytes);
    copyOut(bytes.data(), bytes.size(), &response->data, &response->size);
  }
}

static void freeRmlCommitDiffInternal(RmlCommitDiffResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  if (response->data != 0)
  {
    free(reinterpret_cast<void*>(response->data));
    response->data = 0;
  }
  if (response->report != 0)
  {
    free(reinterpret_cast<void*>(response->report));
    response->report = 0;
  }
  response->size = 0;
  response->reportSize = 0;
}

// The files a project export produced, beside its markup. `data` is the
// markup, `files` the bundle of everything it names with file=. Both buffers
// are malloc'd; the caller copies them out and then hands the response to
// freeRmlExportFiles.
//
// File bundle, both directions: varuint count, then per file a string (varuint
// length + utf-8 path), varuint flags, and bytes (varuint length + bytes).
// flags bit 0 means "withheld" going in -- the file exists, its bytes are not
// supplied -- and "bytes omitted" coming out.
//
// Dart allocates this struct, so its layout is fixed for every Dart that
// looks up revToRmlFiles: fields go in RmlExportFilesResponseV2, not here.
struct RmlExportFilesResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr files;
  size_t filesSize;
#else
  uint8_t* data;
  size_t size;
  uint8_t* files;
  size_t filesSize;
#endif
};

// RmlExportFilesResponse plus `problems`, for revToRmlFilesV2. When the markup
// has no place for some of the rev's content the call returns false and sets
// only `problems`, a utf-8 JSON array of strings, one line per object left
// out; `data` and `files` stay unset. Freed by freeRmlExportFilesV2.
struct RmlExportFilesResponseV2
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr files;
  size_t filesSize;
  WasmPtr problems;
  size_t problemsSize;
#else
  uint8_t* data;
  size_t size;
  uint8_t* files;
  size_t filesSize;
  char* problems;
  size_t problemsSize;
#endif
};

// rmlToRev's response, plus `refs`: a utf-8 JSON array of {"id", "path",
// "line"}, one per file= the markup names. Set whenever the compile ran.
struct RmlProjectCompileResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr error;
  size_t errorSize;
  WasmPtr refs;
  size_t refsSize;
#else
  uint8_t* data;
  size_t size;
  char* error;
  size_t errorSize;
  char* refs;
  size_t refsSize;
#endif
};

static const uint32_t bundleWithheld = 1;

// Fills `io` from a file bundle. False when the bundle is malformed.
static bool readFileBundle(
    const uint8_t* bytes,
    size_t length,
    rive::rml::FileMapCompileIO& io)
{
  if (bytes == nullptr || length == 0)
  {
    return true;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  uint64_t count = reader.readVarUint64();
  for (uint64_t i = 0; i < count && !reader.hasError(); i++)
  {
    // readBytes bounds the length; readString allocates it first.
    rive::Span<const uint8_t> pathBytes = reader.readBytes();
    std::string path(pathBytes.begin(), pathBytes.end());
    uint64_t flags = reader.readVarUint64();
    rive::Span<const uint8_t> content = reader.readBytes();
    if (reader.hasError())
    {
      break;
    }
    if ((flags & bundleWithheld) != 0)
    {
      io.addWithheld(std::move(path));
    }
    else
    {
      io.add(
          std::move(path),
          std::vector<uint8_t>(content.begin(), content.end()));
    }
  }
  return !reader.hasError() && reader.reachedEnd();
}

static std::string malformedBundleJson()
{
  return rive::rml::errorsJson(
      {rive::rml::Error("the file bundle is malformed", 0)});
}

static void freeRmlExportFilesInternal(RmlExportFilesResponse* response);
static void freeRmlExportFilesV2Internal(RmlExportFilesResponseV2* response);
static std::string stringsJson(const std::vector<std::string>& values);

// Markup that leaves content out is not returned: the call returns false and
// sets only `problems`.
static bool revToRmlFilesInternal(
    const uint8_t* bytes,
    size_t length,
    RmlExportFilesResponseV2* response)
{
  if (response == nullptr)
  {
    return false;
  }
  response->data = 0;
  response->size = 0;
  response->files = 0;
  response->filesSize = 0;
  response->problems = 0;
  response->problemsSize = 0;
  if (bytes == nullptr || length == 0)
  {
    return false;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  rive::rml::RevToCoreLoader rev;
  if (!rev.read(reader))
  {
    return false;
  }
  rive::rml::RmlWriteOptions options;
  options.externalFiles = true;
  options.bytelessAssetFiles = true;
  // The editor's RML tools put the markup at main.rml and serve read-only
  // files under builtins/, so no exported file may land on either, nor in
  // a folder that would have to share main.rml's name.
  options.reservedPaths = {"main.rml"};
  options.reservedFolders = {"builtins", "main.rml"};
  rive::rml::RmlDocument document = rive::rml::CoreToRmlExporter(rev.objects())
                                        .writeRmlDocument(options);
  // Markup that leaves content out reads as a file without it, and writeRml
  // refuses such a document for the same reason.
  if (!document.problems.empty())
  {
    std::string json = stringsJson(document.problems);
    copyOut(
        json.data(),
        json.size(),
        &response->problems,
        &response->problemsSize);
    return false;
  }
  if (document.rml.empty())
  {
    return false;
  }
  std::vector<uint8_t> bundle;
  rive::VectorBinaryWriter writer(&bundle);
  writer.writeVarUint((uint64_t)document.files.size());
  for (const rive::rml::ExternalFile& file : document.files)
  {
    writer.write(file.relPath);
    writer.writeVarUint((uint64_t)(file.bytesOmitted ? bundleWithheld : 0));
    writer.writeVarUint((uint64_t)file.bytes.size());
    writer.write(file.bytes.data(), file.bytes.size());
  }
  if (!copyOut(
          document.rml.data(),
          document.rml.size(),
          &response->data,
          &response->size))
  {
    return false;
  }
  if (!copyOut(
          bundle.data(),
          bundle.size(),
          &response->files,
          &response->filesSize))
  {
    freeRmlExportFilesV2Internal(response);
    return false;
  }
  return true;
}

// Dart from before revToRmlFilesV2 allocates only the four-field response and
// does not look for problems, so this one writes no more than that. It refuses
// an incomplete export by returning false with none of the four set.
static bool revToRmlFilesV1Internal(
    const uint8_t* bytes,
    size_t length,
    RmlExportFilesResponse* response)
{
  if (response == nullptr)
  {
    return false;
  }
  RmlExportFilesResponseV2 full;
  bool ok = revToRmlFilesInternal(bytes, length, &full);
  if (!ok)
  {
    freeRmlExportFilesV2Internal(&full);
  }
  response->data = full.data;
  response->size = full.size;
  response->files = full.files;
  response->filesSize = full.filesSize;
  return ok;
}

static void freeRmlExportFilesInternal(RmlExportFilesResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  if (response->data != 0)
  {
    free(reinterpret_cast<void*>(response->data));
    response->data = 0;
  }
  if (response->files != 0)
  {
    free(reinterpret_cast<void*>(response->files));
    response->files = 0;
  }
  response->size = 0;
  response->filesSize = 0;
}

static void freeRmlExportFilesV2Internal(RmlExportFilesResponseV2* response)
{
  if (response == nullptr)
  {
    return;
  }
  if (response->data != 0)
  {
    free(reinterpret_cast<void*>(response->data));
    response->data = 0;
  }
  if (response->files != 0)
  {
    free(reinterpret_cast<void*>(response->files));
    response->files = 0;
  }
  if (response->problems != 0)
  {
    free(reinterpret_cast<void*>(response->problems));
    response->problems = 0;
  }
  response->size = 0;
  response->filesSize = 0;
  response->problemsSize = 0;
}

static std::string fileReferencesJson(
    const std::vector<rive::rml::FileReference>& references)
{
  std::string out = "[";
  for (size_t i = 0; i < references.size(); i++)
  {
    const rive::rml::FileReference& reference = references[i];
    out += std::string(i == 0 ? "" : ",") +
           "{\"id\":" + rive::rml::jsonString(reference.id) +
           ",\"path\":" + rive::rml::jsonString(reference.path) +
           ",\"line\":" + std::to_string(reference.line) + "}";
  }
  return out + "]";
}

// Compiles a markup document against a project's files: text files are served
// as they are, withheld ones compile without contents. A file the bundle does
// not hold is an error, as is a script reading a withheld one.
static void rmlToRevFilesInternal(
    const uint8_t* bytes,
    size_t length,
    const uint8_t* files,
    size_t filesLength,
    RmlProjectCompileResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  response->error = 0;
  response->errorSize = 0;
  response->refs = 0;
  response->refsSize = 0;
  if (bytes == nullptr || length == 0)
  {
    return;
  }
  rive::rml::FileMapCompileIO io;
  if (!readFileBundle(files, filesLength, io))
  {
    std::string json = malformedBundleJson();
    copyOut(json.data(), json.size(), &response->error, &response->errorSize);
    return;
  }
  auto result = rive::rml::toRev(
      std::string(reinterpret_cast<const char*>(bytes), length),
      io,
      rive::Span<const rive::rml::AssetPayload>(),
      collectingStructure());
  std::string refs = fileReferencesJson(result.fileReferences);
  copyOut(refs.data(), refs.size(), &response->refs, &response->refsSize);
  std::vector<rive::rml::Error> errors = io.compileErrors(result);
  if (!errors.empty())
  {
    std::string json = rive::rml::errorsJson(errors);
    copyOut(json.data(), json.size(), &response->error, &response->errorSize);
    return;
  }
  copyOut(io.bytes.data(), io.bytes.size(), &response->data, &response->size);
}

static void freeRmlProjectCompileInternal(RmlProjectCompileResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  if (response->data != 0)
  {
    free(reinterpret_cast<void*>(response->data));
    response->data = 0;
  }
  if (response->error != 0)
  {
    free(reinterpret_cast<void*>(response->error));
    response->error = 0;
  }
  if (response->refs != 0)
  {
    free(reinterpret_cast<void*>(response->refs));
    response->refs = 0;
  }
  response->size = 0;
  response->errorSize = 0;
  response->refsSize = 0;
}

// rmlCommitDiff over projects: each document compiles against its own files.
static void rmlCommitDiffFilesInternal(
    const uint8_t* base,
    size_t baseLength,
    const uint8_t* baseFiles,
    size_t baseFilesLength,
    const uint8_t* sandbox,
    size_t sandboxLength,
    const uint8_t* sandboxFiles,
    size_t sandboxFilesLength,
    uint64_t client,
    uint64_t firstObject,
    RmlCommitDiffResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  response->data = 0;
  response->size = 0;
  response->report = 0;
  response->reportSize = 0;
  rive::rml::FileMapCompileIO baseIO;
  rive::rml::FileMapCompileIO sandboxIO;
  rive::rml::SandboxCommit commit;
  bool baseOk = readFileBundle(baseFiles, baseFilesLength, baseIO);
  bool sandboxOk = readFileBundle(sandboxFiles, sandboxFilesLength, sandboxIO);
  if (!baseOk || !sandboxOk)
  {
    commit.baseFailed = !baseOk;
    if (!baseOk)
    {
      commit.errors.push_back(
          rive::rml::Error("the base file bundle is malformed", 0));
    }
    if (!sandboxOk)
    {
      commit.errors.push_back(
          rive::rml::Error("the sandbox file bundle is malformed", 0));
    }
  }
  else
  {
    commit = rive::rml::diffSandbox(
        toRmlString(base, baseLength),
        baseIO,
        toRmlString(sandbox, sandboxLength),
        sandboxIO,
        rive::codec::CoopId{client, firstObject});
  }
  std::string report = rive::rml::sandboxCommitJson(commit);
  copyOut(
      report.data(),
      report.size(),
      &response->report,
      &response->reportSize);
  if (commit.errors.empty())
  {
    std::vector<uint8_t> bytes;
    commit.changes.serialize(bytes);
    copyOut(bytes.data(), bytes.size(), &response->data, &response->size);
  }
}

// The editor's ship export: the plan says what to compile and fetch, and the
// request brings it back. Both are framed as rev_to_riv.dart codes them.
static const uint32_t requestOriginal = 1;
static const uint32_t requestLayerImage = 2;
static const uint32_t requestLibrary = 4;
static const uint32_t logEntryShips = 1;
static const uint32_t logEntryUsed = 2;

static bool writePlan(
    const rive::rml::RevPayloadSources& sources,
    RmlExportResponse* response)
{
  if (!sources.decoded)
  {
    return false;
  }
  std::vector<uint8_t> plan;
  rive::VectorBinaryWriter writer(&plan);
  writer.writeVarUint((uint64_t)sources.scripts.size());
  for (const auto& script : sources.scripts)
  {
    writer.write(script.name);
    writer.write(script.folderPath);
    writer.write(script.source);
    writer.write(script.extension);
  }
  writer.writeVarUint((uint64_t)sources.assets.size());
  for (const rive::rml::RevAssetRequest& request : sources.assets)
  {
    writer.writeVarUint((uint64_t)request.assetId);
    writer.write(request.conversionType);
    writer.write(request.parameters);
    writer.writeVarUint(
        (uint64_t)((request.original ? requestOriginal : 0) |
                   (request.layerImage ? requestLayerImage : 0) |
                   (request.library ? requestLibrary : 0)));
    writer.writeVarUint(request.libraryId);
    writer.writeVarUint(request.libraryVersionId);
    writer.writeVarUint((uint64_t)request.keys.size());
    for (const std::string& key : request.keys)
    {
      writer.write(key);
    }
  }
  return copyOut(plan.data(), plan.size(), &response->data, &response->size);
}

static bool revPayloadSourcesInternal(
    const uint8_t* bytes,
    size_t length,
    const uint8_t* scope,
    size_t scopeLength,
    RmlExportResponse* response)
{
  if (bytes == nullptr || length == 0 || response == nullptr)
  {
    return false;
  }
  return writePlan(
      rive::rml::revPayloadSources(
          rive::Span<const uint8_t>(bytes, length),
          scope == nullptr
              ? std::string()
              : std::string(reinterpret_cast<const char*>(scope), scopeLength)),
      response);
}

static bool revDocumentPayloadSourcesInternal(
    rive::rml::RevDocument* document,
    RmlExportResponse* response)
{
  if (document == nullptr || response == nullptr)
  {
    return false;
  }
  return writePlan(rive::rml::revPayloadSources(*document), response);
}

// The riv, its referenced assets as a file bundle, and a JSON report, all
// malloc'd for the caller to copy out and hand to freeRmlRiv.
struct RmlRivResponse
{
#ifdef __EMSCRIPTEN__
  WasmPtr data;
  size_t size;
  WasmPtr files;
  size_t filesSize;
  WasmPtr report;
  size_t reportSize;
#else
  uint8_t* data;
  size_t size;
  uint8_t* files;
  size_t filesSize;
  char* report;
  size_t reportSize;
#endif
};

static const uint32_t rivEmbedAll = 1;
static const uint32_t rivConditionallyExportRuntime = 2;
// Exports what draft spaces hold too, for previews and renders.
static const uint32_t rivSkipDrafts = 4;
static const uint32_t payloadIsModule = 1;
static const uint32_t payloadIsAnimaScript = 2;
static const uint32_t payloadLayerImage = 4;

static std::vector<uint8_t> readVector(rive::BinaryReader& reader)
{
  rive::Span<const uint8_t> bytes = reader.readBytes();
  return std::vector<uint8_t>(bytes.begin(), bytes.end());
}

static void readExternalIds(
    rive::BinaryReader& reader,
    std::unordered_map<std::string, uint32_t>& ids)
{
  uint64_t count = reader.readVarUint64();
  for (uint64_t i = 0; i < count && !reader.hasError(); i++)
  {
    std::string id = reader.readString();
    ids[id] = (uint32_t)reader.readVarUint64();
  }
}

static void readLibraries(
    rive::BinaryReader& reader,
    std::vector<rive::rml::RevLibrary>& libraries)
{
  uint64_t count = reader.readVarUint64();
  for (uint64_t i = 0; i < count && !reader.hasError(); i++)
  {
    rive::rml::RevLibrary library;
    library.key = reader.readString();
    library.rev = readVector(reader);
    libraries.push_back(std::move(library));
  }
}

static const uint64_t packedHasDefault = 1;
static const uint64_t packedEditTime = 2;

static void readPackedFields(
    rive::BinaryReader& reader,
    std::vector<rive::rml::PackedField>& fields)
{
  uint64_t count = reader.readVarUint64();
  for (uint64_t i = 0; i < count && !reader.hasError(); i++)
  {
    rive::rml::PackedField field;
    field.name = reader.readString();
    field.code = (uint8_t)reader.readVarUint64();
    field.className = reader.readString();
    field.layout = reader.readUint32();
    field.slot = (uint32_t)reader.readVarUint64();
    uint64_t flags = reader.readVarUint64();
    field.hasDefault = (flags & packedHasDefault) != 0;
    field.editTime = (flags & packedEditTime) != 0;
    field.numberDefault = reader.readFloat64();
    field.stringDefault = reader.readString();
    for (double& component : field.vectorDefault)
    {
      component = reader.readFloat64();
    }
    uint64_t wasCount = reader.readVarUint64();
    for (uint64_t w = 0; w < wasCount && !reader.hasError(); w++)
    {
      field.was.push_back(reader.readString());
    }
    fields.push_back(std::move(field));
  }
}

// A script's records' packing (rev_to_riv.dart's RevPackedRecords).
static void readPackedRecords(
    rive::BinaryReader& reader,
    rive::rml::PackedRecords& packed)
{
  readPackedFields(reader, packed.inputs);
  uint64_t classCount = reader.readVarUint64();
  for (uint64_t i = 0; i < classCount && !reader.hasError(); i++)
  {
    rive::rml::PackedClass packedClass;
    packedClass.name = reader.readString();
    readPackedFields(reader, packedClass.fields);
    packed.classes.push_back(std::move(packedClass));
  }
  uint64_t editTimeCount = reader.readVarUint64();
  for (uint64_t i = 0; i < editTimeCount && !reader.hasError(); i++)
  {
    packed.editTimeInputs.push_back(reader.readString());
  }
  readPackedFields(reader, packed.declared);
}

// [compareWith] is the riv another exporter made of the same file, empty for
// none.
static bool readRivRequest(
    rive::BinaryReader& reader,
    rive::Span<const uint8_t>& rev,
    rive::rml::RivOptions& options,
    std::vector<rive::rml::AssetPayload>& payloads,
    std::vector<rive::rml::RevLibrary>& libraries,
    rive::Span<const uint8_t>& compareWith)
{
  rev = reader.readBytes();
  options.fileId = (uint32_t)reader.readVarUint64();
  options.watermark.revBytes = reader.readBytes();
  options.mainArtboard = reader.readString();
  options.mainAnimation = reader.readString();
  options.profile = reader.readString();
  uint64_t exportType = reader.readVarUint64();
  if (exportType != 0)
  {
    options.exportTypeOverride = (uint32_t)(exportType - 1);
  }
  uint64_t flags = reader.readVarUint64();
  options.embedAll = (flags & rivEmbedAll) != 0;
  options.conditionallyExportRuntime = (flags &
                                        rivConditionallyExportRuntime) != 0;
  // Only the editor's own runtime file asks for that, and it keeps layer
  // names too.
  options.exportLayerNames = options.conditionallyExportRuntime;
  options.applyDrafts = (flags & rivSkipDrafts) == 0;
  options.scriptLanguage = reader.readString();
  readExternalIds(reader, options.externalMappedIds);
  options.wasmModuleAs = readVector(reader);
  uint64_t payloadCount = reader.readVarUint64();
  for (uint64_t i = 0; i < payloadCount && !reader.hasError(); i++)
  {
    rive::rml::AssetPayload payload;
    payload.name = reader.readString();
    payload.contents = readVector(reader);
    payload.signature = readVector(reader);
    uint64_t payloadFlags = reader.readVarUint64();
    payload.isModule = (payloadFlags & payloadIsModule) != 0;
    payload.isAnimaScript = (payloadFlags & payloadIsAnimaScript) != 0;
    payload.layerImage = (payloadFlags & payloadLayerImage) != 0;
    payload.implementedMethods = (uint32_t)reader.readVarUint64();
    payload.scriptProtocol = (uint32_t)reader.readVarUint64();
    payload.cdnUuid = readVector(reader);
    readPackedRecords(reader, payload.packedRecords);
    payload.generatorFunctionRef = (uint32_t)reader.readVarUint64();
    payloads.push_back(std::move(payload));
  }
  readLibraries(reader, libraries);
  compareWith = reader.readBytes();
  return !reader.hasError() && reader.reachedEnd();
}

static std::string stringsJson(const std::vector<std::string>& values)
{
  std::string out = "[";
  for (size_t i = 0; i < values.size(); i++)
  {
    out += (i == 0 ? "" : ",") + rive::rml::jsonString(values[i]);
  }
  return out + "]";
}

// [difference] is how the riv differs from the one it was compared with,
// null when it was compared with none.
static std::string rivReportJson(
    const std::vector<rive::rml::Error>& errors,
    const rive::rml::CompileResult& result,
    const std::string* difference = nullptr)
{
  std::string missing = "[";
  for (size_t i = 0; i < result.missingLibraries.size(); i++)
  {
    const auto& library = result.missingLibraries[i];
    missing += std::string(i == 0 ? "" : ",") +
               "{\"name\":" + rive::rml::jsonString(library.name) +
               ",\"assetId\":" + rive::rml::jsonString(library.assetId) +
               ",\"libraryId\":" + std::to_string(library.libraryId) + "}";
  }
  return "{\"errors\":" + rive::rml::errorsJson(errors) +
         ",\"omissions\":" + stringsJson(result.omissions) +
         ",\"inBandPayloadKeys\":" + stringsJson(result.inBandPayloadKeys) +
         (difference == nullptr
              ? ""
              : ",\"difference\":" + rive::rml::jsonString(*difference)) +
         ",\"missingLibraries\":" + missing + "]}";
}

// With a [document], the request's rev is unused.
static void revToRivInternal(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    size_t length,
    RmlRivResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  *response = RmlRivResponse{0, 0, 0, 0, 0, 0};
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  rive::Span<const uint8_t> rev;
  rive::rml::RivOptions options;
  std::vector<rive::rml::AssetPayload> payloads;
  std::vector<rive::rml::RevLibrary> libraries;
  rive::Span<const uint8_t> compareWith;
  rive::rml::EmbeddedCompileIO io;
  if (bytes == nullptr || length == 0 ||
      !readRivRequest(reader, rev, options, payloads, libraries, compareWith))
  {
    rive::rml::CompileResult malformed(
        {rive::rml::Error("the export request is malformed", 0)});
    std::string json = rivReportJson(io.compileErrors(malformed), malformed);
    copyOut(json.data(), json.size(), &response->report, &response->reportSize);
    return;
  }
  rive::Span<const rive::rml::AssetPayload> payloadSpan(
      payloads.data(),
      payloads.size());
  rive::Span<const rive::rml::RevLibrary> librarySpan(
      libraries.data(),
      libraries.size());
  if (document != nullptr)
  {
    document->link(librarySpan);
  }
  rive::rml::CompileResult result = document != nullptr ? rive::rml::revToRiv(
                                                              *document,
                                                              io,
                                                              payloadSpan,
                                                              options)
                                                        : rive::rml::revToRiv(
                                                              rev,
                                                              io,
                                                              payloadSpan,
                                                              options,
                                                              librarySpan);
  std::vector<rive::rml::Error> errors = io.compileErrors(result);
  bool compares = errors.empty() && compareWith.size() != 0;
  std::string difference = compares ? rive::rml::describeRivDifference(
                                          compareWith,
                                          rive::Span<const uint8_t>(
                                              io.bytes.data(),
                                              io.bytes.size()),
                                          "the other export",
                                          "ours")
                                    : "";
  std::string json = rivReportJson(
      errors,
      result,
      compares ? &difference : nullptr);
  copyOut(json.data(), json.size(), &response->report, &response->reportSize);
  if (!errors.empty())
  {
    return;
  }
  std::vector<uint8_t> bundle;
  rive::VectorBinaryWriter writer(&bundle);
  writer.writeVarUint((uint64_t)result.referencedAssets.size());
  for (const rive::rml::ReferencedAsset& asset : result.referencedAssets)
  {
    writer.write(asset.filename);
    writer.writeVarUint((uint64_t)0);
    writer.writeVarUint((uint64_t)asset.bytes.size());
    writer.write(asset.bytes.data(), asset.bytes.size());
  }
  if (!copyOut(
          io.bytes.data(),
          io.bytes.size(),
          &response->data,
          &response->size) ||
      !copyOut(
          bundle.data(),
          bundle.size(),
          &response->files,
          &response->filesSize))
  {
    // The report stays, so the caller still learns what happened.
    free(reinterpret_cast<void*>(response->data));
    free(reinterpret_cast<void*>(response->files));
    response->data = 0;
    response->size = 0;
    response->files = 0;
    response->filesSize = 0;
  }
}

static void freeRmlRivInternal(RmlRivResponse* response)
{
  if (response == nullptr)
  {
    return;
  }
  free(reinterpret_cast<void*>(response->data));
  free(reinterpret_cast<void*>(response->files));
  free(reinterpret_cast<void*>(response->report));
  *response = RmlRivResponse{0, 0, 0, 0, 0, 0};
}

// A rev decoded once for the editor's export, which plans it, exports it and
// then frees it. [options] are the script language, external ids, main
// artboard, flags (embedAll, skip drafts) and export profile its request will
// name, framed as the request frames them.
static rive::rml::RevDocument* revDocumentDecodeInternal(
    const uint8_t* bytes,
    size_t length,
    const uint8_t* options,
    size_t optionsLength)
{
  if (bytes == nullptr || length == 0 || options == nullptr)
  {
    return nullptr;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(options, optionsLength));
  std::string scriptLanguage = reader.readString();
  std::unordered_map<std::string, uint32_t> ids;
  readExternalIds(reader, ids);
  std::string mainArtboard = reader.readString();
  uint64_t flags = reader.readVarUint64();
  std::string profile = reader.readString();
  if (reader.hasError())
  {
    return nullptr;
  }
  return rive::rml::RevDocument::decode(
             rive::Span<const uint8_t>(bytes, length),
             ids,
             scriptLanguage,
             mainArtboard,
             (flags & rivEmbedAll) != 0,
             profile,
             (flags & rivSkipDrafts) == 0)
      .release();
}

// Links the framed [bytes] of library snapshots into [document] and answers
// with the payload key of every script and shader its export writes, in
// written order.
static bool revDocumentScriptOrderInternal(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    size_t length,
    RmlExportResponse* response)
{
  if (document == nullptr || bytes == nullptr || response == nullptr)
  {
    return false;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  std::vector<rive::rml::RevLibrary> libraries;
  readLibraries(reader, libraries);
  if (reader.hasError())
  {
    return false;
  }
  document->link(rive::Span<const rive::rml::RevLibrary>(
      libraries.data(),
      libraries.size()));
  std::vector<uint8_t> order;
  rive::VectorBinaryWriter writer(&order);
  std::vector<std::string> keys = rive::rml::revScriptOrder(*document);
  writer.writeVarUint((uint64_t)keys.size());
  for (const std::string& key : keys)
  {
    writer.write(key);
  }
  return copyOut(order.data(), order.size(), &response->data, &response->size);
}

// The editor's live copy of its open file (rive_codec's LiveRev), kept
// current from the change sets it applies, and the snapshots its exports
// read. A snapshot is held through a heap-allocated shared_ptr: only an
// address, so it crosses into an isolate, and it can be freed on any thread.
using LiveRevSnapshotHandle = std::shared_ptr<
    const rive::codec::LiveRevSnapshot>;

static bool liveRevSeedInternal(
    rive::codec::LiveRev* live,
    const uint8_t* bytes,
    size_t length)
{
  std::string error;
  return live != nullptr && bytes != nullptr &&
         live->seed(bytes, length, error);
}

// [bytes] are varuints: a count, then that many property keys.
static void liveRevIgnoreKeysInternal(
    rive::codec::LiveRev* live,
    const uint8_t* bytes,
    size_t length)
{
  if (live == nullptr || bytes == nullptr)
  {
    return;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  std::vector<uint64_t> keys;
  for (uint64_t count = reader.readVarUint64(); count > 0 && !reader.hasError();
       count--)
  {
    keys.push_back(reader.readVarUint64());
  }
  if (!reader.hasError())
  {
    live->ignoreKeys(keys);
  }
}

static LiveRevSnapshotHandle* liveRevSnapshotInternal(
    rive::codec::LiveRev* live)
{
  return live == nullptr ? nullptr
                         : new LiveRevSnapshotHandle(live->snapshot());
}

static bool liveRevSnapshotRevInternal(
    LiveRevSnapshotHandle* snapshot,
    RmlExportResponse* response)
{
  if (snapshot == nullptr || response == nullptr)
  {
    return false;
  }
  std::vector<uint8_t> rev;
  (*snapshot)->write(rev);
  return copyOut(rev.data(), rev.size(), &response->data, &response->size);
}

// As revDocumentDecodeInternal, from what a live copy held.
static rive::rml::RevDocument* revDocumentDecodeSnapshotInternal(
    LiveRevSnapshotHandle* snapshot,
    const uint8_t* options,
    size_t optionsLength)
{
  if (snapshot == nullptr)
  {
    return nullptr;
  }
  std::vector<uint8_t> rev;
  (*snapshot)->write(rev);
  return revDocumentDecodeInternal(
      rev.data(),
      rev.size(),
      options,
      optionsLength);
}

static void writeLogEntries(
    rive::VectorBinaryWriter& writer,
    const std::vector<rive::rml::ExportLogEntry>& entries)
{
  writer.writeVarUint((uint64_t)entries.size());
  for (const rive::rml::ExportLogEntry& entry : entries)
  {
    writer.write(entry.id);
    writer.write(entry.library);
    writer.write(entry.name);
    writer.write(entry.type);
    writer.writeVarUint((uint64_t)((entry.ships ? logEntryShips : 0) |
                                   (entry.used ? logEntryUsed : 0)));
    writer.writeVarUint((uint64_t)entry.reason);
    writer.write(entry.from);
    writer.write(entry.fromLibrary);
  }
}

// Links the framed [bytes] of library snapshots into [document], as
// revDocumentScriptOrder does, and answers with what its export ships and
// leaves out, framed as rev_to_riv.dart decodes it. Uses the document up.
static bool revDocumentExportLogInternal(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    size_t length,
    RmlExportResponse* response)
{
  if (document == nullptr || bytes == nullptr || response == nullptr)
  {
    return false;
  }
  rive::BinaryReader reader(rive::Span<const uint8_t>(bytes, length));
  std::vector<rive::rml::RevLibrary> libraries;
  readLibraries(reader, libraries);
  if (reader.hasError())
  {
    return false;
  }
  document->link(rive::Span<const rive::rml::RevLibrary>(
      libraries.data(),
      libraries.size()));
  rive::rml::ExportLog log = rive::rml::revExportLog(*document);
  std::vector<uint8_t> framed;
  rive::VectorBinaryWriter writer(&framed);
  writer.write(log.error);
  writer.writeVarUint((uint64_t)(log.blocked ? 1 : 0));
  writer.write(log.defaultArtboard);
  writeLogEntries(writer, log.artboards);
  writeLogEntries(writer, log.assets);
  return copyOut(
      framed.data(),
      framed.size(),
      &response->data,
      &response->size);
}

#ifndef __EMSCRIPTEN__
EXPORT bool revToRml(
    const uint8_t* bytes,
    SizeType length,
    RmlExportResponse* response)
{
  return revToRmlInternal(bytes, (size_t)length, response);
}

EXPORT void freeRmlExport(RmlExportResponse* response)
{
  freeRmlExportInternal(response);
}

EXPORT void rmlToRev(
    const uint8_t* bytes,
    SizeType length,
    RmlCompileResponse* response)
{
  rmlToRevInternal(bytes, (size_t)length, response);
}

EXPORT void freeRmlCompile(RmlCompileResponse* response)
{
  freeRmlCompileInternal(response);
}

EXPORT bool rmlSchemaDescribe(
    const uint8_t* typeName,
    SizeType typeNameLength,
    bool includeEditorOnly,
    bool animatableOnly,
    bool bindableOnly,
    bool json,
    RmlSchemaTextResponse* response)
{
  return rmlSchemaDescribeInternal(
      typeName,
      (size_t)typeNameLength,
      includeEditorOnly,
      animatableOnly,
      bindableOnly,
      json,
      response);
}

EXPORT void rmlSchemaSearch(
    const uint8_t* text,
    SizeType textLength,
    bool json,
    RmlSchemaTextResponse* response)
{
  rmlSchemaSearchInternal(text, (size_t)textLength, json, response);
}

EXPORT void rmlSchemaTypes(bool json, RmlSchemaTextResponse* response)
{
  rmlSchemaTypesInternal(json, response);
}

EXPORT void freeRmlSchemaText(RmlSchemaTextResponse* response)
{
  freeRmlSchemaTextInternal(response);
}

EXPORT void rmlInspect(
    const uint8_t* rml,
    SizeType rmlLength,
    RmlInspectResponse* response)
{
  rmlInspectInternal(rml, (size_t)rmlLength, response);
}

EXPORT void freeRmlInspect(RmlInspectResponse* response)
{
  freeRmlInspectInternal(response);
}

EXPORT void rmlCommitDiff(
    const uint8_t* base,
    SizeType baseLength,
    const uint8_t* sandbox,
    SizeType sandboxLength,
    uint64_t client,
    uint64_t firstObject,
    RmlCommitDiffResponse* response)
{
  rmlCommitDiffInternal(
      base,
      (size_t)baseLength,
      sandbox,
      (size_t)sandboxLength,
      client,
      firstObject,
      response);
}

EXPORT void freeRmlCommitDiff(RmlCommitDiffResponse* response)
{
  freeRmlCommitDiffInternal(response);
}

EXPORT bool revToRmlFiles(
    const uint8_t* bytes,
    SizeType length,
    RmlExportFilesResponse* response)
{
  return revToRmlFilesV1Internal(bytes, (size_t)length, response);
}

EXPORT void freeRmlExportFiles(RmlExportFilesResponse* response)
{
  freeRmlExportFilesInternal(response);
}

EXPORT bool revToRmlFilesV2(
    const uint8_t* bytes,
    SizeType length,
    RmlExportFilesResponseV2* response)
{
  return revToRmlFilesInternal(bytes, (size_t)length, response);
}

EXPORT void freeRmlExportFilesV2(RmlExportFilesResponseV2* response)
{
  freeRmlExportFilesV2Internal(response);
}

EXPORT void rmlToRevFiles(
    const uint8_t* bytes,
    SizeType length,
    const uint8_t* files,
    SizeType filesLength,
    RmlProjectCompileResponse* response)
{
  rmlToRevFilesInternal(
      bytes,
      (size_t)length,
      files,
      (size_t)filesLength,
      response);
}

EXPORT void freeRmlProjectCompile(RmlProjectCompileResponse* response)
{
  freeRmlProjectCompileInternal(response);
}

EXPORT bool revPayloadSources(
    const uint8_t* bytes,
    SizeType length,
    const uint8_t* scope,
    SizeType scopeLength,
    RmlExportResponse* response)
{
  return revPayloadSourcesInternal(
      bytes,
      (size_t)length,
      scope,
      (size_t)scopeLength,
      response);
}

EXPORT void revToRiv(
    const uint8_t* bytes,
    SizeType length,
    RmlRivResponse* response)
{
  revToRivInternal(nullptr, bytes, (size_t)length, response);
}

EXPORT rive::rml::RevDocument* revDocumentDecode(
    const uint8_t* bytes,
    SizeType length,
    const uint8_t* options,
    SizeType optionsLength)
{
  return revDocumentDecodeInternal(
      bytes,
      (size_t)length,
      options,
      (size_t)optionsLength);
}

EXPORT bool revDocumentPayloadSources(
    rive::rml::RevDocument* document,
    RmlExportResponse* response)
{
  return revDocumentPayloadSourcesInternal(document, response);
}

EXPORT bool revDocumentScriptOrder(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    SizeType length,
    RmlExportResponse* response)
{
  return revDocumentScriptOrderInternal(
      document,
      bytes,
      (size_t)length,
      response);
}

EXPORT bool revDocumentExportLog(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    SizeType length,
    RmlExportResponse* response)
{
  return revDocumentExportLogInternal(
      document,
      bytes,
      (size_t)length,
      response);
}

EXPORT void revDocumentToRiv(
    rive::rml::RevDocument* document,
    const uint8_t* bytes,
    SizeType length,
    RmlRivResponse* response)
{
  revToRivInternal(document, bytes, (size_t)length, response);
}

EXPORT void revDocumentFree(rive::rml::RevDocument* document)
{
  delete document;
}

EXPORT rive::codec::LiveRev* liveRevCreate()
{
  return new rive::codec::LiveRev();
}

EXPORT void liveRevFree(rive::codec::LiveRev* live) { delete live; }

EXPORT bool liveRevApply(
    rive::codec::LiveRev* live,
    const uint8_t* bytes,
    SizeType length)
{
  return live != nullptr && bytes != nullptr &&
         live->apply(bytes, (size_t)length);
}

EXPORT bool liveRevSeed(
    rive::codec::LiveRev* live,
    const uint8_t* bytes,
    SizeType length)
{
  return liveRevSeedInternal(live, bytes, (size_t)length);
}

EXPORT void liveRevIgnoreKeys(
    rive::codec::LiveRev* live,
    const uint8_t* bytes,
    SizeType length)
{
  liveRevIgnoreKeysInternal(live, bytes, (size_t)length);
}

EXPORT void liveRevWipe(rive::codec::LiveRev* live)
{
  if (live != nullptr)
  {
    live->wipe();
  }
}

EXPORT uint64_t liveRevRevision(rive::codec::LiveRev* live)
{
  return live == nullptr ? 0 : live->revision();
}

EXPORT uint64_t liveRevObjectCount(rive::codec::LiveRev* live)
{
  return live == nullptr ? 0 : (uint64_t)live->objectCount();
}

EXPORT LiveRevSnapshotHandle* liveRevSnapshot(rive::codec::LiveRev* live)
{
  return liveRevSnapshotInternal(live);
}

EXPORT void liveRevSnapshotFree(LiveRevSnapshotHandle* snapshot)
{
  delete snapshot;
}

EXPORT bool liveRevSnapshotRev(
    LiveRevSnapshotHandle* snapshot,
    RmlExportResponse* response)
{
  return liveRevSnapshotRevInternal(snapshot, response);
}

EXPORT rive::rml::RevDocument* revDocumentDecodeSnapshot(
    LiveRevSnapshotHandle* snapshot,
    const uint8_t* options,
    SizeType optionsLength)
{
  return revDocumentDecodeSnapshotInternal(
      snapshot,
      options,
      (size_t)optionsLength);
}

EXPORT void freeRmlRiv(RmlRivResponse* response)
{
  freeRmlRivInternal(response);
}

EXPORT void rmlCommitDiffFiles(
    const uint8_t* base,
    SizeType baseLength,
    const uint8_t* baseFiles,
    SizeType baseFilesLength,
    const uint8_t* sandbox,
    SizeType sandboxLength,
    const uint8_t* sandboxFiles,
    SizeType sandboxFilesLength,
    uint64_t client,
    uint64_t firstObject,
    RmlCommitDiffResponse* response)
{
  rmlCommitDiffFilesInternal(
      base,
      (size_t)baseLength,
      baseFiles,
      (size_t)baseFilesLength,
      sandbox,
      (size_t)sandboxLength,
      sandboxFiles,
      (size_t)sandboxFilesLength,
      client,
      firstObject,
      response);
}
#endif

#ifdef __EMSCRIPTEN__
#include <emscripten/bind.h>

static RmlExportResponse revToRmlWasm(WasmPtr bufferPtr, WasmPtr length)
{
  RmlExportResponse response = {0, 0};
  revToRmlInternal((const uint8_t*)bufferPtr, (size_t)length, &response);
  return response;
}

static void freeRmlExportWasm(RmlExportResponse response)
{
  freeRmlExportInternal(&response);
}

static RmlCompileResponse rmlToRevWasm(WasmPtr bufferPtr, WasmPtr length)
{
  RmlCompileResponse response = {0, 0, 0, 0};
  rmlToRevInternal((const uint8_t*)bufferPtr, (size_t)length, &response);
  return response;
}

static void freeRmlCompileWasm(RmlCompileResponse response)
{
  freeRmlCompileInternal(&response);
}

static RmlSchemaTextResponse rmlSchemaDescribeWasm(
    WasmPtr typeNamePtr,
    WasmPtr typeNameLength,
    bool includeEditorOnly,
    bool animatableOnly,
    bool bindableOnly,
    bool json)
{
  RmlSchemaTextResponse response = {0, 0};
  rmlSchemaDescribeInternal(
      (const uint8_t*)typeNamePtr,
      (size_t)typeNameLength,
      includeEditorOnly,
      animatableOnly,
      bindableOnly,
      json,
      &response);
  return response;
}

static RmlSchemaTextResponse rmlSchemaSearchWasm(
    WasmPtr textPtr,
    WasmPtr textLength,
    bool json)
{
  RmlSchemaTextResponse response = {0, 0};
  rmlSchemaSearchInternal(
      (const uint8_t*)textPtr,
      (size_t)textLength,
      json,
      &response);
  return response;
}

static RmlSchemaTextResponse rmlSchemaTypesWasm(bool json)
{
  RmlSchemaTextResponse response = {0, 0};
  rmlSchemaTypesInternal(json, &response);
  return response;
}

static void freeRmlSchemaTextWasm(RmlSchemaTextResponse response)
{
  freeRmlSchemaTextInternal(&response);
}

static RmlInspectResponse rmlInspectWasm(WasmPtr rmlPtr, WasmPtr rmlLength)
{
  RmlInspectResponse response = {0, 0};
  rmlInspectInternal((const uint8_t*)rmlPtr, (size_t)rmlLength, &response);
  return response;
}

static void freeRmlInspectWasm(RmlInspectResponse response)
{
  freeRmlInspectInternal(&response);
}

// double, not WasmPtr: ids need to stay exact up to 2^53 without BigInt.
static RmlCommitDiffResponse rmlCommitDiffWasm(
    WasmPtr basePtr,
    WasmPtr baseLength,
    WasmPtr sandboxPtr,
    WasmPtr sandboxLength,
    double client,
    double firstObject)
{
  RmlCommitDiffResponse response = {0, 0, 0, 0};
  rmlCommitDiffInternal(
      (const uint8_t*)basePtr,
      (size_t)baseLength,
      (const uint8_t*)sandboxPtr,
      (size_t)sandboxLength,
      (uint64_t)client,
      (uint64_t)firstObject,
      &response);
  return response;
}

static void freeRmlCommitDiffWasm(RmlCommitDiffResponse response)
{
  freeRmlCommitDiffInternal(&response);
}

static RmlExportFilesResponse revToRmlFilesWasm(
    WasmPtr bufferPtr,
    WasmPtr length)
{
  RmlExportFilesResponse response = {0, 0, 0, 0};
  revToRmlFilesV1Internal((const uint8_t*)bufferPtr, (size_t)length, &response);
  return response;
}

static void freeRmlExportFilesWasm(RmlExportFilesResponse response)
{
  freeRmlExportFilesInternal(&response);
}

static RmlExportFilesResponseV2 revToRmlFilesV2Wasm(
    WasmPtr bufferPtr,
    WasmPtr length)
{
  RmlExportFilesResponseV2 response = {0, 0, 0, 0, 0, 0};
  revToRmlFilesInternal((const uint8_t*)bufferPtr, (size_t)length, &response);
  return response;
}

static void freeRmlExportFilesV2Wasm(RmlExportFilesResponseV2 response)
{
  freeRmlExportFilesV2Internal(&response);
}

static RmlProjectCompileResponse rmlToRevFilesWasm(
    WasmPtr bufferPtr,
    WasmPtr length,
    WasmPtr filesPtr,
    WasmPtr filesLength)
{
  RmlProjectCompileResponse response = {0, 0, 0, 0, 0, 0};
  rmlToRevFilesInternal(
      (const uint8_t*)bufferPtr,
      (size_t)length,
      (const uint8_t*)filesPtr,
      (size_t)filesLength,
      &response);
  return response;
}

static void freeRmlProjectCompileWasm(RmlProjectCompileResponse response)
{
  freeRmlProjectCompileInternal(&response);
}

// double, not WasmPtr, for the ids, as rmlCommitDiffWasm.
static RmlCommitDiffResponse rmlCommitDiffFilesWasm(
    WasmPtr basePtr,
    WasmPtr baseLength,
    WasmPtr baseFilesPtr,
    WasmPtr baseFilesLength,
    WasmPtr sandboxPtr,
    WasmPtr sandboxLength,
    WasmPtr sandboxFilesPtr,
    WasmPtr sandboxFilesLength,
    double client,
    double firstObject)
{
  RmlCommitDiffResponse response = {0, 0, 0, 0};
  rmlCommitDiffFilesInternal(
      (const uint8_t*)basePtr,
      (size_t)baseLength,
      (const uint8_t*)baseFilesPtr,
      (size_t)baseFilesLength,
      (const uint8_t*)sandboxPtr,
      (size_t)sandboxLength,
      (const uint8_t*)sandboxFilesPtr,
      (size_t)sandboxFilesLength,
      (uint64_t)client,
      (uint64_t)firstObject,
      &response);
  return response;
}

static RmlExportResponse revPayloadSourcesWasm(
    WasmPtr bufferPtr,
    WasmPtr length,
    WasmPtr scopePtr,
    WasmPtr scopeLength)
{
  RmlExportResponse response = {0, 0};
  revPayloadSourcesInternal(
      (const uint8_t*)bufferPtr,
      (size_t)length,
      (const uint8_t*)scopePtr,
      (size_t)scopeLength,
      &response);
  return response;
}

static RmlRivResponse revToRivWasm(WasmPtr bufferPtr, WasmPtr length)
{
  RmlRivResponse response = {0, 0, 0, 0, 0, 0};
  revToRivInternal(
      nullptr,
      (const uint8_t*)bufferPtr,
      (size_t)length,
      &response);
  return response;
}

static WasmPtr revDocumentDecodeWasm(
    WasmPtr bufferPtr,
    WasmPtr length,
    WasmPtr idsPtr,
    WasmPtr idsLength)
{
  return (WasmPtr)revDocumentDecodeInternal(
      (const uint8_t*)bufferPtr,
      (size_t)length,
      (const uint8_t*)idsPtr,
      (size_t)idsLength);
}

static RmlExportResponse revDocumentPayloadSourcesWasm(WasmPtr document)
{
  RmlExportResponse response = {0, 0};
  revDocumentPayloadSourcesInternal(
      (rive::rml::RevDocument*)document,
      &response);
  return response;
}

static RmlExportResponse revDocumentScriptOrderWasm(
    WasmPtr document,
    WasmPtr bufferPtr,
    WasmPtr length)
{
  RmlExportResponse response = {0, 0};
  revDocumentScriptOrderInternal(
      (rive::rml::RevDocument*)document,
      (const uint8_t*)bufferPtr,
      (size_t)length,
      &response);
  return response;
}

static RmlExportResponse revDocumentExportLogWasm(
    WasmPtr document,
    WasmPtr bufferPtr,
    WasmPtr length)
{
  RmlExportResponse response = {0, 0};
  revDocumentExportLogInternal(
      (rive::rml::RevDocument*)document,
      (const uint8_t*)bufferPtr,
      (size_t)length,
      &response);
  return response;
}

static RmlRivResponse revDocumentToRivWasm(
    WasmPtr document,
    WasmPtr bufferPtr,
    WasmPtr length)
{
  RmlRivResponse response = {0, 0, 0, 0, 0, 0};
  revToRivInternal(
      (rive::rml::RevDocument*)document,
      (const uint8_t*)bufferPtr,
      (size_t)length,
      &response);
  return response;
}

static void revDocumentFreeWasm(WasmPtr document)
{
  delete (rive::rml::RevDocument*)document;
}

static WasmPtr liveRevCreateWasm()
{
  return (WasmPtr) new rive::codec::LiveRev();
}

static void liveRevFreeWasm(WasmPtr live)
{
  delete (rive::codec::LiveRev*)live;
}

static bool liveRevApplyWasm(WasmPtr live, WasmPtr bufferPtr, WasmPtr length)
{
  return live != 0 && bufferPtr != 0 &&
         ((rive::codec::LiveRev*)live)
             ->apply((const uint8_t*)bufferPtr, (size_t)length);
}

static bool liveRevSeedWasm(WasmPtr live, WasmPtr bufferPtr, WasmPtr length)
{
  return liveRevSeedInternal(
      (rive::codec::LiveRev*)live,
      (const uint8_t*)bufferPtr,
      (size_t)length);
}

static void liveRevIgnoreKeysWasm(
    WasmPtr live,
    WasmPtr bufferPtr,
    WasmPtr length)
{
  liveRevIgnoreKeysInternal(
      (rive::codec::LiveRev*)live,
      (const uint8_t*)bufferPtr,
      (size_t)length);
}

static void liveRevWipeWasm(WasmPtr live)
{
  if (live != 0)
  {
    ((rive::codec::LiveRev*)live)->wipe();
  }
}

// Doubles, which hold these exactly, rather than 64-bit integers, which
// would reach JavaScript as BigInts.
static double liveRevRevisionWasm(WasmPtr live)
{
  return live == 0 ? 0 : (double)((rive::codec::LiveRev*)live)->revision();
}

static double liveRevObjectCountWasm(WasmPtr live)
{
  return live == 0 ? 0 : (double)((rive::codec::LiveRev*)live)->objectCount();
}

static WasmPtr liveRevSnapshotWasm(WasmPtr live)
{
  return (WasmPtr)liveRevSnapshotInternal((rive::codec::LiveRev*)live);
}

static void liveRevSnapshotFreeWasm(WasmPtr snapshot)
{
  delete (LiveRevSnapshotHandle*)snapshot;
}

static RmlExportResponse liveRevSnapshotRevWasm(WasmPtr snapshot)
{
  RmlExportResponse response = {0, 0};
  liveRevSnapshotRevInternal((LiveRevSnapshotHandle*)snapshot, &response);
  return response;
}

static WasmPtr revDocumentDecodeSnapshotWasm(
    WasmPtr snapshot,
    WasmPtr optionsPtr,
    WasmPtr optionsLength)
{
  return (WasmPtr)revDocumentDecodeSnapshotInternal(
      (LiveRevSnapshotHandle*)snapshot,
      (const uint8_t*)optionsPtr,
      (size_t)optionsLength);
}

static void freeRmlRivWasm(RmlRivResponse response)
{
  freeRmlRivInternal(&response);
}

EMSCRIPTEN_BINDINGS(RiveRml)
{
  emscripten::value_object<RmlExportResponse>("RmlExportResponse")
      .field("data", &RmlExportResponse::data)
      .field("size", &RmlExportResponse::size);
  emscripten::function("revToRmlWasm", &revToRmlWasm);
  emscripten::function("freeRmlExportWasm", &freeRmlExportWasm);

  emscripten::value_object<RmlCompileResponse>("RmlCompileResponse")
      .field("data", &RmlCompileResponse::data)
      .field("size", &RmlCompileResponse::size)
      .field("error", &RmlCompileResponse::error)
      .field("errorSize", &RmlCompileResponse::errorSize);
  emscripten::function("rmlToRevWasm", &rmlToRevWasm);
  emscripten::function("freeRmlCompileWasm", &freeRmlCompileWasm);

  emscripten::value_object<RmlSchemaTextResponse>("RmlSchemaTextResponse")
      .field("data", &RmlSchemaTextResponse::data)
      .field("size", &RmlSchemaTextResponse::size);
  emscripten::function("rmlSchemaDescribeWasm", &rmlSchemaDescribeWasm);
  emscripten::function("rmlSchemaSearchWasm", &rmlSchemaSearchWasm);
  emscripten::function("rmlSchemaTypesWasm", &rmlSchemaTypesWasm);
  emscripten::function("freeRmlSchemaTextWasm", &freeRmlSchemaTextWasm);

  emscripten::value_object<RmlInspectResponse>("RmlInspectResponse")
      .field("data", &RmlInspectResponse::data)
      .field("size", &RmlInspectResponse::size);
  emscripten::function("rmlInspectWasm", &rmlInspectWasm);
  emscripten::function("freeRmlInspectWasm", &freeRmlInspectWasm);

  emscripten::value_object<RmlCommitDiffResponse>("RmlCommitDiffResponse")
      .field("data", &RmlCommitDiffResponse::data)
      .field("size", &RmlCommitDiffResponse::size)
      .field("report", &RmlCommitDiffResponse::report)
      .field("reportSize", &RmlCommitDiffResponse::reportSize);
  emscripten::function("rmlCommitDiffWasm", &rmlCommitDiffWasm);
  emscripten::function("freeRmlCommitDiffWasm", &freeRmlCommitDiffWasm);

  emscripten::value_object<RmlExportFilesResponse>("RmlExportFilesResponse")
      .field("data", &RmlExportFilesResponse::data)
      .field("size", &RmlExportFilesResponse::size)
      .field("files", &RmlExportFilesResponse::files)
      .field("filesSize", &RmlExportFilesResponse::filesSize);
  emscripten::function("revToRmlFilesWasm", &revToRmlFilesWasm);
  emscripten::function("freeRmlExportFilesWasm", &freeRmlExportFilesWasm);

  emscripten::value_object<RmlExportFilesResponseV2>("RmlExportFilesResponseV2")
      .field("data", &RmlExportFilesResponseV2::data)
      .field("size", &RmlExportFilesResponseV2::size)
      .field("files", &RmlExportFilesResponseV2::files)
      .field("filesSize", &RmlExportFilesResponseV2::filesSize)
      .field("problems", &RmlExportFilesResponseV2::problems)
      .field("problemsSize", &RmlExportFilesResponseV2::problemsSize);
  emscripten::function("revToRmlFilesV2Wasm", &revToRmlFilesV2Wasm);
  emscripten::function("freeRmlExportFilesV2Wasm", &freeRmlExportFilesV2Wasm);

  emscripten::value_object<RmlProjectCompileResponse>(
      "RmlProjectCompileResponse")
      .field("data", &RmlProjectCompileResponse::data)
      .field("size", &RmlProjectCompileResponse::size)
      .field("error", &RmlProjectCompileResponse::error)
      .field("errorSize", &RmlProjectCompileResponse::errorSize)
      .field("refs", &RmlProjectCompileResponse::refs)
      .field("refsSize", &RmlProjectCompileResponse::refsSize);
  emscripten::function("rmlToRevFilesWasm", &rmlToRevFilesWasm);
  emscripten::function("freeRmlProjectCompileWasm", &freeRmlProjectCompileWasm);

  emscripten::function("rmlCommitDiffFilesWasm", &rmlCommitDiffFilesWasm);

  emscripten::function("revPayloadSourcesWasm", &revPayloadSourcesWasm);
  emscripten::value_object<RmlRivResponse>("RmlRivResponse")
      .field("data", &RmlRivResponse::data)
      .field("size", &RmlRivResponse::size)
      .field("files", &RmlRivResponse::files)
      .field("filesSize", &RmlRivResponse::filesSize)
      .field("report", &RmlRivResponse::report)
      .field("reportSize", &RmlRivResponse::reportSize);
  emscripten::function("revToRivWasm", &revToRivWasm);
  emscripten::function("freeRmlRivWasm", &freeRmlRivWasm);
  emscripten::function("revDocumentDecodeWasm", &revDocumentDecodeWasm);
  emscripten::function(
      "revDocumentPayloadSourcesWasm",
      &revDocumentPayloadSourcesWasm);
  emscripten::function(
      "revDocumentScriptOrderWasm",
      &revDocumentScriptOrderWasm);
  emscripten::function("revDocumentExportLogWasm", &revDocumentExportLogWasm);
  emscripten::function("revDocumentToRivWasm", &revDocumentToRivWasm);
  emscripten::function("revDocumentFreeWasm", &revDocumentFreeWasm);
  emscripten::function("liveRevCreateWasm", &liveRevCreateWasm);
  emscripten::function("liveRevFreeWasm", &liveRevFreeWasm);
  emscripten::function("liveRevApplyWasm", &liveRevApplyWasm);
  emscripten::function("liveRevSeedWasm", &liveRevSeedWasm);
  emscripten::function("liveRevIgnoreKeysWasm", &liveRevIgnoreKeysWasm);
  emscripten::function("liveRevWipeWasm", &liveRevWipeWasm);
  emscripten::function("liveRevRevisionWasm", &liveRevRevisionWasm);
  emscripten::function("liveRevObjectCountWasm", &liveRevObjectCountWasm);
  emscripten::function("liveRevSnapshotWasm", &liveRevSnapshotWasm);
  emscripten::function("liveRevSnapshotFreeWasm", &liveRevSnapshotFreeWasm);
  emscripten::function("liveRevSnapshotRevWasm", &liveRevSnapshotRevWasm);
  emscripten::function(
      "revDocumentDecodeSnapshotWasm",
      &revDocumentDecodeSnapshotWasm);
}
#endif
