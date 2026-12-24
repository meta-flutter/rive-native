// Editor bindings for the wasm scripting backend: the flavor twin of
// rive_luau_binding.cpp. Dart drives stage scripted objects through a native
// host that speaks the runtime's ScriptBackend seam, so the editor stage and
// the runtime file run the same module the same way.
#ifdef WITH_RIVE_SCRIPTING_WASM
#include "rive_native/external.hpp"
#include "rive_native/rive_binding.hpp"
#include "gamepad_invocation.hpp"
#include "scripted_path_queries.hpp"
#include "rive/animation/listener_invocation.hpp"
#include "rive/assets/script_asset.hpp"
#include "rive/async/work_pool.hpp"
#include "rive/core/binary_writer.hpp"
#include "rive/core/vector_binary_stream.hpp"
#include "rive/data_bind/data_context.hpp"
#include "rive/data_bind/data_values/data_value_boolean.hpp"
#include "rive/data_bind/data_values/data_value_color.hpp"
#include "rive/data_bind/data_values/data_value_number.hpp"
#include "rive/data_bind/data_values/data_value_string.hpp"
#include "rive/factory.hpp"
#include "rive/file.hpp"
#include "rive/math/raw_path.hpp"
#include "rive/renderer.hpp"
#include "rive/scripted/scripted_object.hpp"
#include "rive/wasm/module_tier_ladder.hpp"
#include "rive/wasm/path_effect_wire.hpp"
#include "rive/wasm/format_view_host.hpp"
#include "rive/wasm/editor_api_version.hpp"
#include "rive/wasm/object_view_host.hpp"
#include "rive/wasm/popout_view_host.hpp"
#include "rive/wasm/stage_view_host.hpp"
#include "rive/wasm/wasm_scripting_vm.hpp"
#ifdef WITH_RIVE_TOOLS
#include "tools/as_sources.hpp"
#endif
#ifdef __EMSCRIPTEN__
#include "rive/wasm/browser_scripting_vm.hpp"
#endif

#include <algorithm>
#include <memory>
#include <string>
#include <thread>
#include <unordered_map>

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#include <emscripten/bind.h>
#include <emscripten/val.h>
using WasmConsoleCallback = emscripten::val;
using emscripten::val;
#else
typedef void (*WasmConsoleCallback)();
#endif

using namespace rive;

const rive::RawPath& renderPathToRawPath(
    rive::Factory* factory,
    rive::RenderPath* renderPath);
const rive::FillRule renderPathFillRule(
    rive::Factory* factory,
    rive::RenderPath* renderPath);

namespace
{
// Module prints and host call failures, in the console wire the Luau lane
// writes so the editor reads both through one decoder.
struct WasmConsole
{
  VectorBinaryStream buffer;
  std::string pending;
  std::string reportedTrap;
  WasmConsoleCallback hasData;
  bool notified = false;
  bool detached = false;

  void writeEntry(
      uint8_t type,
      const std::string& text,
      const std::string& script = std::string(),
      uint32_t line = 0)
  {
    if (detached)
    {
      return;
    }
    BinaryWriter writer(&buffer);
    writer.write(type);
    writer.write(script);
    writer.writeVarUint(line);
    writer.writeVarUint((uint64_t)text.size());
    writer.write((const uint8_t*)text.data(), text.size());
    writer.writeVarUint((uint32_t)0);
    if (!notified && CALLBACK_VALID(hasData))
    {
      notified = true;
      hasData();
    }
  }

  void print(const char* text, size_t length)
  {
    pending.append(text, length);
    size_t newline;
    while ((newline = pending.find('\n')) != std::string::npos)
    {
      writeEntry(0, pending.substr(0, newline));
      pending.erase(0, newline + 1);
    }
  }

  void error(
      const std::string& message,
      const std::string& script = std::string(),
      uint32_t line = 0)
  {
    writeEntry(1, message, script, line);
  }

  void clear()
  {
    buffer.clear();
    notified = false;
  }

  // Dart closes its callback when it lets go, but an adopted VM can still
  // print until its file dies.
  void detach()
  {
    detached = true;
    RESET_CALLBACK(hasData);
    clear();
  }
};

// The VM's print sink shares ownership, so the console outlives the entry.
std::unordered_map<WasmScriptingVM*, std::shared_ptr<WasmConsole>> s_consoles;
std::string s_bootError;

WasmConsole* consoleFor(WasmScriptingVM* vm)
{
  auto itr = s_consoles.find(vm);
  return itr == s_consoles.end() ? nullptr : itr->second.get();
}

// A stage scripted object: the editor's Dart core object owns it and
// forwards every protocol call here, where the runtime's ScriptedObject
// machinery runs it on the file's wasm VM.
class EditorScriptedHost : public ScriptedObject
{
public:
  EditorScriptedHost(File* file, ScriptProtocol protocol)
      : m_file(file)
      , m_protocol(protocol)
  {}

  bool addScriptedDirt(ComponentDirt, bool) override
  {
    m_needsUpdate = true;
    return true;
  }
  // A script's context.markNeedsUpdate(), which the base ignores; the
  // runtime's path effects and drawables raise dirt for it the same way.
  void markNeedsUpdate() override
  {
    if (!inUpdatePhase())
    {
      addScriptedDirt(ComponentDirt::ScriptUpdate, false);
    }
  }
  uint32_t assetId() override { return 0; }
  ScriptProtocol scriptProtocol() override { return m_protocol; }
  Component* component() override { return nullptr; }
  void displayScaleChanged() override { m_displayScaleChanged = true; }

#ifdef WITH_RIVE_TOOLS
  // The script goes first, so the nodes it holds go stale before the source
  // they read through does.
  ~EditorScriptedHost() override { scriptDispose(); }

  StageNodes stageNodes() override
  {
    if (m_stageNodes == nullptr)
    {
      return {};
    }
    return {m_stageNodes.get(), m_stageArtboard, m_stageSelf};
  }

  /// Dart's ids for the artboard the object lives in and for the object.
  void setStageNodes(Factory* factory, uint32_t artboard, uint32_t self);
#endif

  bool instantiate(const std::string& moduleName)
  {
    scriptDispose();
    auto asset = m_file->scriptAsset(moduleName);
    if (asset == nullptr)
    {
      return false;
    }
    setAsset(ref_rcp(asset));
    // The editor's detection is fresher than the bits the asset serialized.
    int methods = implementedMethods();
    bool ok = asset->initScriptedObject(this);
    implementedMethods(methods);
    return ok;
  }

  bool userInit()
  {
    if (backend() == nullptr || self() == 0)
    {
      return false;
    }
    return hydrateScriptInputs();
  }

  bool active() const
  {
    return m_vm != nullptr && m_vm->valid() && m_self != 0;
  }

  void runUpdate()
  {
    setInUpdatePhase(true);
    scriptUpdate();
    setInUpdatePhase(false);
  }

  // A path effect's update is an update phase too, as the runtime's
  // ScriptedPathEffect runs it, so a markNeedsUpdate() from it is ignored.
  // Returns the phase to restore.
  bool enterUpdatePhase()
  {
    bool previous = inUpdatePhase();
    setInUpdatePhase(true);
    return previous;
  }
  void restoreUpdatePhase(bool previous) { setInUpdatePhase(previous); }

  WasmScriptingVM* vm() const { return static_cast<WasmScriptingVM*>(m_vm); }

  bool takeNeedsUpdate()
  {
    bool value = m_needsUpdate;
    m_needsUpdate = false;
    return value;
  }
  bool takeDisplayScaleChanged()
  {
    bool value = m_displayScaleChanged;
    m_displayScaleChanged = false;
    return value;
  }

  // A trap stays in the VM after its call, so each message is sent once.
  void reportTrap()
  {
    auto fileVM = m_file->wasmScriptingVM();
    auto console = consoleFor(fileVM);
    if (console == nullptr)
    {
      return;
    }
    std::string message = fileVM->lastTrap().message;
    std::string script;
    uint32_t line = 0;
#ifdef WITH_RIVE_TOOLS
    if (!message.empty())
    {
      message += fileVM->trapFrames();
    }
    // The console opens the script at the line the trap names.
    if (const WasmScriptingVM::Trap::Frame* site = fileVM->trapSite())
    {
      script = AsSources::nameFor(site->file);
      line = site->line;
    }
#endif
    if (message.empty() || message == console->reportedTrap)
    {
      return;
    }
    console->reportedTrap = message;
    console->error(message, script, line);
  }

  ScriptBackend::ScriptDataResult convertResult;

private:
  File* m_file;
  ScriptProtocol m_protocol;
  bool m_needsUpdate = false;
  bool m_displayScaleChanged = false;
#ifdef WITH_RIVE_TOOLS
  std::unique_ptr<WasmNodeSource> m_stageNodes;
  uint32_t m_stageArtboard = 0;
  uint32_t m_stageSelf = 0;
#endif
};

// Reports a trap the export it is declared in leaves behind.
struct TrapReport
{
  EditorScriptedHost* host;
  ~TrapReport() { host->reportTrap(); }
};

// The stage's shapes are Dart objects, so the nodes a path effect reads call
// back into Dart, which keys them by ids it hands out for each update.
#if defined(__EMSCRIPTEN__)
using NodeReadCallback = emscripten::val;
using NodeSetCallback = emscripten::val;
using NodeWriteCallback = emscripten::val;
using NodePathCallback = emscripten::val;
using NodeParentCallback = emscripten::val;
using NodeChildrenCallback = emscripten::val;
#else
typedef void (*NodeReadCallback)(uint32_t node, float* out);
typedef void (
    *NodeSetCallback)(uint32_t node, uint32_t field, float v0, float v1);
typedef void (*NodeWriteCallback)(uint32_t node, const float* values);
typedef RenderPath* (*NodePathCallback)(uint32_t node);
typedef uint32_t (*NodeParentCallback)(uint32_t node);
typedef uint32_t (
    *NodeChildrenCallback)(uint32_t node, uint32_t* out, uint32_t outCount);
#endif

struct NodeCallbacks
{
  NodeReadCallback transform;
  NodeReadCallback worldTransform;
  NodeSetCallback set;
  NodeWriteCallback setWorldTransform;
  NodeWriteCallback decompose;
  NodePathCallback path;
  NodeParentCallback parent;
  NodeChildrenCallback children;
};

std::unique_ptr<NodeCallbacks> s_nodeCallbacks;
// The node a NodeRef id names now, 0 for none. Installed apart from the
// rest, so a Dart side built before it still links.
std::unique_ptr<NodeParentCallback> s_nodeResolveRef;

// What a script asks of the artboard it lives in on top of the path effect's
// node: names, lookups by name and the artboard's size.
#if defined(__EMSCRIPTEN__)
using NodeNameCallback = emscripten::val;
using NodeFindCallback = emscripten::val;
#else
typedef uint32_t (
    *NodeNameCallback)(uint32_t node, char* out, uint32_t outCount);
typedef uint32_t (
    *NodeFindCallback)(uint32_t node, const char* name, uint32_t length);
#endif

struct NodeQueryCallbacks
{
  NodeNameCallback name;
  NodeFindCallback find;
  NodeReadCallback artboardMetrics;
};

std::unique_ptr<NodeQueryCallbacks> s_nodeQueryCallbacks;

// A node's own box: minX, minY, maxX, maxY in its local space. Installed
// apart from the rest, so a Dart side built before it still links.
std::unique_ptr<NodeReadCallback> s_nodeBounds;

#ifdef WITH_RIVE_TOOLS
// Reads the installed callbacks on each call: a NodeRef source, or a host's
// own, outlives them being installed, and reads nothing until they are.
class EditorNodeSource : public WasmNodeSource
{
public:
  EditorNodeSource(
      const std::unique_ptr<NodeCallbacks>& callbacks,
      Factory* factory)
      : m_callbacksRef(callbacks)
      , m_factory(factory)
  {}

  void transform(uint32_t node, float out[5]) override
  {
    if (!installed())
    {
      out[0] = out[1] = out[2] = 0.0f;
      out[3] = out[4] = 1.0f;
      return;
    }
    m_callbacks().transform(node, CAST_POINTER out);
  }

  void set(uint32_t node, uint32_t field, float v0, float v1) override
  {
    if (installed())
    {
      m_callbacks().set(node, field, v0, v1);
    }
  }

  void worldTransform(uint32_t node, float out[6]) override
  {
    if (!installed())
    {
      Mat2D identity;
      for (int i = 0; i < 6; i++)
      {
        out[i] = identity[i];
      }
      return;
    }
    m_callbacks().worldTransform(node, CAST_POINTER out);
  }

  void setWorldTransform(uint32_t node, const float values[6]) override
  {
    if (installed())
    {
      m_callbacks().setWorldTransform(node, CAST_POINTER values);
    }
  }

  void decompose(uint32_t node, const float world[6]) override
  {
    if (installed())
    {
      m_callbacks().decompose(node, CAST_POINTER world);
    }
  }

  bool path(uint32_t node, RawPath& out) override
  {
    if (!installed())
    {
      return false;
    }
#if defined(__EMSCRIPTEN__)
    auto renderPath = (RenderPath*)m_callbacks().path(node).as<WasmPtr>();
#else
    RenderPath* renderPath = m_callbacks().path(node);
#endif
    if (renderPath == nullptr)
    {
      return false;
    }
    out = renderPathToRawPath(m_factory, renderPath);
    return true;
  }

  uint32_t parent(uint32_t node) override
  {
    if (!installed())
    {
      return 0;
    }
#if defined(__EMSCRIPTEN__)
    return m_callbacks().parent(node).as<uint32_t>();
#else
    return m_callbacks().parent(node);
#endif
  }

  uint32_t resolveRef(uint32_t ref) override
  {
    if (s_nodeResolveRef == nullptr)
    {
      return 0;
    }
#if defined(__EMSCRIPTEN__)
    return (*s_nodeResolveRef)(ref).as<uint32_t>();
#else
    return (*s_nodeResolveRef)(ref);
#endif
  }

  // A shape has a handful of children; a bigger family is asked twice.
  void children(uint32_t node, std::vector<uint32_t>& out) override
  {
    if (!installed())
    {
      out.clear();
      return;
    }
    out.resize(16);
    uint32_t count = childIds(node, out.data(), (uint32_t)out.size());
    if (count > out.size())
    {
      out.resize(count);
      count = childIds(node, out.data(), count);
    }
    out.resize(std::min<size_t>(count, out.size()));
  }

  // Most names are short; a longer one is asked twice.
  void name(uint32_t node, std::string& out) override
  {
    out.clear();
    if (s_nodeQueryCallbacks == nullptr)
    {
      return;
    }
    out.resize(32);
    uint32_t length = nameBytes(node, out.data(), (uint32_t)out.size());
    if (length > out.size())
    {
      out.resize(length);
      length = nameBytes(node, out.data(), length);
    }
    out.resize(std::min<size_t>(length, out.size()));
  }

  uint32_t find(uint32_t node, const std::string& name) override
  {
    if (s_nodeQueryCallbacks == nullptr)
    {
      return 0;
    }
#if defined(__EMSCRIPTEN__)
    return s_nodeQueryCallbacks
        ->find(node, CAST_POINTER name.data(), (uint32_t)name.size())
        .as<uint32_t>();
#else
    return s_nodeQueryCallbacks->find(node, name.data(), (uint32_t)name.size());
#endif
  }

  void artboardMetrics(uint32_t node, float out[6]) override
  {
    if (s_nodeQueryCallbacks == nullptr)
    {
      std::fill(out, out + 6, 0.0f);
      return;
    }
    s_nodeQueryCallbacks->artboardMetrics(node, CAST_POINTER out);
  }

  void bounds(uint32_t node, float out[4]) override
  {
    if (s_nodeBounds == nullptr)
    {
      std::fill(out, out + 4, 0.0f);
      return;
    }
    (*s_nodeBounds)(node, CAST_POINTER out);
  }

private:
  uint32_t childIds(uint32_t node, uint32_t* out, uint32_t outCount)
  {
#if defined(__EMSCRIPTEN__)
    return m_callbacks()
        .children(node, CAST_POINTER out, outCount)
        .as<uint32_t>();
#else
    return m_callbacks().children(node, out, outCount);
#endif
  }

  uint32_t nameBytes(uint32_t node, char* out, uint32_t outCount)
  {
#if defined(__EMSCRIPTEN__)
    return s_nodeQueryCallbacks->name(node, CAST_POINTER out, outCount)
        .as<uint32_t>();
#else
    return s_nodeQueryCallbacks->name(node, out, outCount);
#endif
  }

  bool installed() const { return m_callbacksRef != nullptr; }
  const NodeCallbacks& m_callbacks() const { return *m_callbacksRef; }

  const std::unique_ptr<NodeCallbacks>& m_callbacksRef;
  Factory* m_factory;
};

// Each VM's NodeRef source: the ids its stage's NodeRef inputs push name
// Dart components through the node callbacks.
std::unordered_map<WasmScriptingVM*, std::unique_ptr<EditorNodeSource>>
    s_nodeRefSources;

// A plugin reads a scripted object's buffer inputs from Dart, which keys
// them by the editor's object id and the input's path, as it asks
// (EditorContext.read). One callback for every VM; Dart finds the VM's
// provider by its pointer.
#if defined(__EMSCRIPTEN__)
using InputBytesCallback = emscripten::val;
#else
typedef uint32_t (*InputBytesCallback)(
    WasmScriptingVM* vm,
    const char* objectId,
    uint32_t objectIdLength,
    const char* path,
    uint32_t pathLength,
    uint32_t offset,
    uint8_t* out,
    uint32_t outCount);
#endif
std::unique_ptr<InputBytesCallback> s_inputBytesCallback;

// Answers only on the thread that served it: a Dart callback can't run on
// another, so a lane or worker reading a buffer gets none.
class EditorInputBytesSource : public WasmInputBytesSource
{
public:
  explicit EditorInputBytesSource(WasmScriptingVM* vm)
      : m_vm(vm)
#if !defined(__EMSCRIPTEN__)
      , m_thread(std::this_thread::get_id())
#endif
  {}

  uint32_t inputBytes(
      const std::string& objectId,
      const std::string& path,
      uint32_t offset,
      uint8_t* out,
      uint32_t outCount) override
  {
    if (s_inputBytesCallback == nullptr)
    {
      return 0;
    }
#if defined(__EMSCRIPTEN__)
    return (*s_inputBytesCallback)(
               (WasmPtr)m_vm,
               (WasmPtr)objectId.data(),
               (uint32_t)objectId.size(),
               (WasmPtr)path.data(),
               (uint32_t)path.size(),
               offset,
               (WasmPtr)out,
               outCount)
        .as<uint32_t>();
#else
    if (std::this_thread::get_id() != m_thread)
    {
      return 0;
    }
    return (*s_inputBytesCallback)(
        m_vm,
        objectId.data(),
        (uint32_t)objectId.size(),
        path.data(),
        (uint32_t)path.size(),
        offset,
        out,
        outCount);
#endif
  }

private:
  WasmScriptingVM* m_vm;
#if !defined(__EMSCRIPTEN__)
  std::thread::id m_thread;
#endif
};

std::unordered_map<WasmScriptingVM*, std::unique_ptr<EditorInputBytesSource>>
    s_inputBytesSources;

// The source is made once and kept: it holds nothing of Dart's, and the
// nodes minted under an earlier lending still read through it.
void EditorScriptedHost::setStageNodes(
    Factory* factory,
    uint32_t artboard,
    uint32_t self)
{
  if (m_stageNodes == nullptr && (artboard != 0 || self != 0) &&
      s_nodeCallbacks != nullptr && factory != nullptr)
  {
    m_stageNodes = std::make_unique<EditorNodeSource>(s_nodeCallbacks, factory);
  }
  m_stageArtboard = artboard;
  m_stageSelf = self;
}
#endif

WasmScriptingVM* bootVM(
    const uint8_t* bytes,
    size_t length,
    Factory* factory,
    WasmConsoleCallback hasData)
{
  auto console = std::make_shared<WasmConsole>();
  console->hasData = hasData;
  s_bootError.clear();
  auto print = [console](const char* text, size_t size) {
    console->print(text, size);
  };
#ifdef __EMSCRIPTEN__
  // The module runs on the browser's wasm engine. This boot is
  // synchronous, so it instantiates inline rather than through the page's
  // asynchronous prepare step.
  auto vm = BrowserScriptingVM::make(
      Span<const uint8_t>(bytes, length),
      factory);
  if (vm == nullptr)
  {
    s_bootError = "the page has not installed the rive script runner";
    return nullptr;
  }
  vm->onPrint(print);
  if (vm->start() != BrowserScriptingVM::Start::started)
  {
    s_bootError = vm->lastError();
    return nullptr;
  }
#else
  auto vm = WasmScriptingVM::make(
      Span<const uint8_t>(bytes, length),
      factory,
      s_bootError,
      print);
  if (vm == nullptr)
  {
    return nullptr;
  }
#endif
  s_consoles[vm.get()] = std::move(console);
#ifdef WITH_RIVE_TOOLS
  WasmScriptingVM::setSourceName(&AsSources::nameFor);
  auto nodeRefs = std::make_unique<EditorNodeSource>(s_nodeCallbacks, factory);
  vm->nodeRefSource(nodeRefs.get());
  s_nodeRefSources[vm.get()] = std::move(nodeRefs);
#endif
  return vm.release();
}
} // namespace

#ifndef __EMSCRIPTEN__
EXPORT WasmScriptingVM* riveWasmVMBoot(
    const uint8_t* bytes,
    SizeType length,
    Factory* factory,
    WasmConsoleCallback hasData)
{
  return bootVM(bytes, (size_t)length, factory, hasData);
}
#endif

EXPORT const char* riveWasmVMBootError() { return s_bootError.c_str(); }

#ifndef __EMSCRIPTEN__
// An empty wamrc path falls back to RIVE_WAMRC.
EXPORT void riveWasmConfigureAot(const char* wamrcPath, const char* cacheDir)
{
  ModuleTierLadder::instance().configure(
      wamrcPath == nullptr ? "" : wamrcPath,
      cacheDir == nullptr ? "" : cacheDir);
}
#endif

EXPORT uint8_t riveWasmVMExecutionTier(WasmScriptingVM* vm)
{
  return vm == nullptr ? 0 : (uint8_t)vm->executionTier();
}

// The file destroys an adopted VM with itself; Dart drops the console
// then, before the pointer goes stale.
EXPORT void riveWasmVMReleaseConsole(WasmScriptingVM* vm)
{
#ifdef WITH_RIVE_TOOLS
  auto nodeRefs = s_nodeRefSources.find(vm);
  if (nodeRefs != s_nodeRefSources.end())
  {
    vm->nodeRefSource(nullptr);
    s_nodeRefSources.erase(nodeRefs);
  }
  auto inputBytes = s_inputBytesSources.find(vm);
  if (inputBytes != s_inputBytesSources.end())
  {
    vm->inputBytesSource(nullptr);
    s_inputBytesSources.erase(inputBytes);
  }
#endif
  auto itr = s_consoles.find(vm);
  if (itr != s_consoles.end())
  {
    itr->second->detach();
    s_consoles.erase(itr);
  }
}

// For VMs that never get adopted by a file; adopted ones die with the file.
EXPORT void riveWasmVMDelete(WasmScriptingVM* vm)
{
  riveWasmVMReleaseConsole(vm);
  delete vm;
}

EXPORT const uint8_t* riveWasmVMConsoleData(WasmScriptingVM* vm)
{
  auto console = consoleFor(vm);
  return console == nullptr ? nullptr : console->buffer.memory().data();
}

EXPORT SizeType riveWasmVMConsoleSize(WasmScriptingVM* vm)
{
  auto console = consoleFor(vm);
  return console == nullptr ? 0 : CAST_SIZE console->buffer.memory().size();
}

EXPORT void riveWasmVMConsoleClear(WasmScriptingVM* vm)
{
  auto console = consoleFor(vm);
  if (console != nullptr)
  {
    console->clear();
  }
}

EXPORT const char* riveWasmVMLastError(WasmScriptingVM* vm)
{
  return vm == nullptr ? "" : vm->lastError().c_str();
}

EXPORT void riveWasmVMDisplayScale(WasmScriptingVM* vm, float scale)
{
  if (vm != nullptr)
  {
    vm->displayScale(scale);
  }
}

#ifdef WITH_RIVE_TOOLS
// A shader the workspace compiled for this bake; the booted file carries
// none of its own.
EXPORT void riveWasmVMRegisterShaderRstb(
    WasmScriptingVM* vm,
    const char* name,
    const uint8_t* bytes,
    SizeType length)
{
  if (vm != nullptr)
  {
    vm->registerShaderRstb(name, std::vector<uint8_t>(bytes, bytes + length));
  }
}

EXPORT bool riveWasmVMHasShaderRstb(WasmScriptingVM* vm, const char* name)
{
  return vm != nullptr && vm->findShaderRstb(name) != nullptr;
}

// What the last riveWasmVMRunHook wrote, until the next one.
static std::vector<uint8_t> s_exported;

// Runs an edit time hook of a script in an edit time module: 0 export(),
// 1 problems(), 2 pick(), 3 gizmo(). Answers as WasmScriptingVM::runScriptHook
// does, with the byte count riveWasmVMExported points at when not negative.
EXPORT int32_t riveWasmVMRunHook(
    WasmScriptingVM* vm,
    int32_t hook,
    const uint8_t* request,
    SizeType length)
{
  static const char* const hooks[4] = {
      "host_script_export",
      "host_script_problems",
      "host_script_pick",
      "host_script_gizmo",
  };
  if (vm == nullptr || request == nullptr || hook < 0 || hook > 3)
  {
    return -1;
  }
  return vm->runScriptHook(
      hooks[hook],
      Span<const uint8_t>(request, (size_t)length),
      s_exported);
}

EXPORT const uint8_t* riveWasmVMExported() { return s_exported.data(); }
#endif

EXPORT void riveWasmVMSetExecutionTimeout(WasmScriptingVM* vm, int timeoutMs)
{
  if (vm != nullptr)
  {
    vm->setTimeoutMs(timeoutMs);
  }
}

EXPORT void riveWasmVMAllowFetch(WasmScriptingVM* vm, uint8_t allowed)
{
  if (vm != nullptr)
  {
    vm->allowFetch(allowed != 0);
  }
}

// A module's top level runs as it boots, before a host can set its VM's own.
EXPORT void riveWasmSetDefaultExecutionTimeout(int timeoutMs)
{
  ScriptingLimits limits = ScriptingLimits::get();
  limits.mainCallBudgetMs = (uint32_t)std::max(timeoutMs, 0);
  ScriptingLimits::set(limits);
}

EXPORT void riveWasmRequireBounds(uint8_t on)
{
  WasmScriptingVM::requireBounds(on != 0);
}

EXPORT void riveWasmVMSetPlaying(WasmScriptingVM* vm, uint8_t playing)
{
#ifdef WITH_RIVE_TOOLS
  if (vm != nullptr)
  {
    vm->isPlaying(playing != 0);
  }
#endif
}

// Delivers async work for every VM on this thread. The editor polls with this
// only where Luau is not linked.
EXPORT void riveWasmPollAsyncWork() { rive_pollAsyncWork(); }

// Whether riveWasmPollAsyncWork still has work to deliver on this thread:
// fetches and decodes, and the wasm VMs' held outcomes, lanes, main waits and
// streams. Keeps the editor's frame loop going until they land.
EXPORT bool riveWasmHasPendingAsyncWork()
{
  return rive_hasPendingAsyncWork() ||
         WasmScriptingVM::hasPendingAsyncWorkOnThread();
}

EXPORT void riveFileAdoptWasmScriptingVM(File* file, WasmScriptingVM* vm)
{
  if (file == nullptr || vm == nullptr)
  {
    return;
  }
  file->adoptWasmScriptingVM(std::unique_ptr<WasmScriptingVM>(vm));
}

EXPORT WasmScriptingVM* riveFileWasmScriptingVM(File* file)
{
  return file == nullptr ? nullptr : file->wasmScriptingVM();
}

EXPORT bool riveFileRegisterWasmScript(
    File* file,
    const char* moduleName,
    const char* registryName)
{
  if (file == nullptr || moduleName == nullptr || registryName == nullptr)
  {
    return false;
  }
  return file->registerWasmScript(moduleName, registryName);
}

EXPORT EditorScriptedHost* riveScriptedHostCreate(File* file, uint8_t protocol)
{
  if (file == nullptr)
  {
    return nullptr;
  }
  return new EditorScriptedHost(file, (ScriptProtocol)protocol);
}

EXPORT void riveScriptedHostDelete(EditorScriptedHost* host) { delete host; }

EXPORT void riveScriptedHostSetDataContext(
    EditorScriptedHost* host,
    DataContext* dataContext)
{
  if (host != nullptr)
  {
    host->dataContext(ref_rcp(dataContext));
  }
}

EXPORT void riveScriptedHostSetImplementedMethods(
    EditorScriptedHost* host,
    int bits)
{
  if (host != nullptr)
  {
    host->implementedMethods(bits);
  }
}

EXPORT bool riveScriptedHostInstantiate(
    EditorScriptedHost* host,
    const char* moduleName)
{
  if (host == nullptr || moduleName == nullptr)
  {
    return false;
  }
  TrapReport report{host};
  return host->instantiate(moduleName);
}

EXPORT bool riveScriptedHostUserInit(EditorScriptedHost* host)
{
  if (host == nullptr)
  {
    return false;
  }
  TrapReport report{host};
  return host->userInit();
}

EXPORT bool riveScriptedHostActive(EditorScriptedHost* host)
{
  return host != nullptr && host->active();
}

EXPORT bool riveScriptedHostTakeNeedsUpdate(EditorScriptedHost* host)
{
  return host != nullptr && host->takeNeedsUpdate();
}

EXPORT bool riveScriptedHostTakeDisplayScaleChanged(EditorScriptedHost* host)
{
  return host != nullptr && host->takeDisplayScaleChanged();
}

EXPORT bool riveScriptedHostAdvance(
    EditorScriptedHost* host,
    float elapsedSeconds)
{
  if (host == nullptr || !host->active())
  {
    return false;
  }
  TrapReport report{host};
  return host->scriptAdvance(elapsedSeconds);
}

EXPORT void riveScriptedHostUpdate(EditorScriptedHost* host)
{
  if (host != nullptr && host->active())
  {
    TrapReport report{host};
    host->runUpdate();
  }
}

EXPORT void riveScriptedHostTrigger(EditorScriptedHost* host, const char* name)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->trigger(name);
  }
}

EXPORT void riveScriptedHostSetNumberInput(
    EditorScriptedHost* host,
    const char* name,
    float value)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setNumberInput(name, value);
  }
}

EXPORT void riveScriptedHostSetIntegerInput(
    EditorScriptedHost* host,
    const char* name,
    int value)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setIntegerInput(name, value);
  }
}

EXPORT void riveScriptedHostSetBooleanInput(
    EditorScriptedHost* host,
    const char* name,
    uint8_t value)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setBooleanInput(name, value != 0);
  }
}

EXPORT void riveScriptedHostSetStringInput(
    EditorScriptedHost* host,
    const char* name,
    const char* value)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setStringInput(name, value == nullptr ? "" : value);
  }
}

EXPORT void riveScriptedHostSetBytesInput(
    EditorScriptedHost* host,
    const char* name,
    const uint8_t* bytes,
    uint32_t length)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setBytesInput(
        name,
        bytes == nullptr ? Span<const uint8_t>()
                         : Span<const uint8_t>(bytes, length));
  }
}

EXPORT void riveScriptedHostSetVectorInput(
    EditorScriptedHost* host,
    const char* name,
    float x,
    float y,
    float z)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setVectorInput(name, x, y, z);
  }
}

EXPORT void riveScriptedHostSetViewModelInput(
    EditorScriptedHost* host,
    const char* name,
    ViewModelInstanceValue* value)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setViewModelInput(name, value);
  }
}

// id is a NodeRef id of the VM's NodeRef source, 0 for none.
EXPORT void riveScriptedHostSetNodeRefInput(
    EditorScriptedHost* host,
    const char* name,
    uint32_t id)
{
  if (host != nullptr && host->active() && name != nullptr)
  {
    TrapReport report{host};
    host->setNodeRefInput(name, id);
  }
}

EXPORT void riveScriptedHostSetArtboardInput(
    EditorScriptedHost* host,
    const char* name,
    WrappedArtboard* artboard)
{
  if (host != nullptr && host->active() && name != nullptr &&
      artboard != nullptr)
  {
    TrapReport report{host};
    host->setArtboardInput(name, artboard->artboard());
  }
}

EXPORT void riveScriptedHostDraw(EditorScriptedHost* host, Renderer* renderer)
{
  if (host == nullptr || !host->active() || renderer == nullptr)
  {
    return;
  }
  TrapReport report{host};
  host->backend()->callDraw(host, host->self(), renderer);
}

// 0 when the method is not implemented, else the hit result plus one.
EXPORT uint8_t riveScriptedHostPointerEvent(
    EditorScriptedHost* host,
    const char* method,
    int pointerId,
    float x,
    float y,
    int hitType,
    float timeStamp)
{
  if (host == nullptr || !host->active() || method == nullptr)
  {
    return 0;
  }
  TrapReport report{host};
  HitResult result = HitResult::none;
  if (!host->backend()->callPointerEvent(
          host,
          host->self(),
          method,
          pointerId,
          Vec2D(x, y),
          (ListenerType)hitType,
          timeStamp,
          &result))
  {
    return 0;
  }
  return (uint8_t)result + 1;
}

EXPORT bool riveScriptedHostKeyboardEvent(
    EditorScriptedHost* host,
    uint32_t key,
    uint8_t modifiers,
    uint8_t isPressed,
    uint8_t isRepeat)
{
  if (host == nullptr || !host->active())
  {
    return false;
  }
  TrapReport report{host};
  return host->backend()->callKeyboardEvent(
      host,
      host->self(),
      static_cast<Key>(key),
      static_cast<KeyModifiers>(modifiers),
      isPressed != 0,
      isRepeat != 0);
}

EXPORT bool riveScriptedHostTextEvent(
    EditorScriptedHost* host,
    const char* text)
{
  if (host == nullptr || !host->active())
  {
    return false;
  }
  TrapReport report{host};
  return host->backend()->callTextEvent(
      host,
      host->self(),
      text == nullptr ? "" : text);
}

// The button mask crosses as two words so the web export takes plain numbers.
EXPORT bool riveScriptedHostGamepadEvent(
    EditorScriptedHost* host,
    const char* method,
    uint8_t kind,
    int32_t deviceId,
    uint32_t buttonMaskLo,
    uint32_t buttonMaskHi,
    const float* buttonValues,
    uint32_t buttonCount,
    const float* axes,
    uint32_t axisCount,
    uint8_t mapping,
    uint8_t changeKind,
    uint8_t changeIndex,
    float changeValue)
{
  if (host == nullptr || !host->active() || method == nullptr)
  {
    return false;
  }
  uint64_t buttonMask = ((uint64_t)buttonMaskHi << 32) | buttonMaskLo;
  auto invocation = gamepadListenerInvocation(
      kind,
      deviceId,
      buttonMask,
      buttonValues,
      buttonCount,
      axes,
      axisCount,
      mapping,
      changeKind,
      changeIndex,
      changeValue);
  TrapReport report{host};
  return host->backend()
      ->callGamepadEvent(host, host->self(), method, invocation);
}

static HitResult listenerPerform(
    EditorScriptedHost* host,
    const ListenerInvocation& invocation)
{
  if (host == nullptr || !host->active())
  {
    return HitResult::none;
  }
  TrapReport report{host};
  return host->backend()->callListenerPerform(host, host->self(), invocation);
}

/// Returns the HitResult the script gave the pointer event it received.
EXPORT uint8_t riveScriptedHostListenerPointer(
    EditorScriptedHost* host,
    uint8_t pointerId,
    float x,
    float y,
    float prevX,
    float prevY,
    int hitType,
    float timeStamp)
{
  return (uint8_t)listenerPerform(
      host,
      ListenerInvocation::pointer(
          Vec2D(x, y),
          Vec2D(prevX, prevY),
          pointerId,
          (ListenerType)hitType,
          timeStamp));
}

// Returns the HitResult the script gave its keyboard event.
EXPORT uint8_t riveScriptedHostListenerKeyboard(
    EditorScriptedHost* host,
    uint32_t key,
    uint8_t modifiers,
    uint8_t isPressed,
    uint8_t isRepeat)
{
  return (uint8_t)listenerPerform(
      host,
      ListenerInvocation::keyboard(
          static_cast<Key>(key),
          static_cast<KeyModifiers>(modifiers),
          isPressed != 0,
          isRepeat != 0));
}

// Returns the HitResult the script gave its text event.
EXPORT uint8_t
riveScriptedHostListenerTextInput(EditorScriptedHost* host, const char* text)
{
  return (uint8_t)listenerPerform(
      host,
      ListenerInvocation::textInput(text == nullptr ? "" : text));
}

EXPORT void riveScriptedHostListenerFocus(
    EditorScriptedHost* host,
    uint8_t isFocus)
{
  listenerPerform(host, ListenerInvocation::focus(nullptr, isFocus != 0));
}

EXPORT void riveScriptedHostListenerReportedEvent(
    EditorScriptedHost* host,
    float delaySeconds)
{
  listenerPerform(
      host,
      ListenerInvocation::reportedEvent(nullptr, delaySeconds));
}

EXPORT void riveScriptedHostListenerViewModelChange(EditorScriptedHost* host)
{
  listenerPerform(host, ListenerInvocation::viewModelChange(nullptr));
}

EXPORT void riveScriptedHostListenerNone(EditorScriptedHost* host)
{
  listenerPerform(host, ListenerInvocation::none());
}

EXPORT void riveScriptedHostListenerGamepad(
    EditorScriptedHost* host,
    uint8_t kind,
    int32_t deviceId,
    uint32_t buttonMaskLo,
    uint32_t buttonMaskHi,
    const float* buttonValues,
    uint32_t buttonCount,
    const float* axes,
    uint32_t axisCount,
    uint8_t mapping,
    uint8_t changeKind,
    uint8_t changeIndex,
    float changeValue)
{
  uint64_t buttonMask = ((uint64_t)buttonMaskHi << 32) | buttonMaskLo;
  listenerPerform(
      host,
      gamepadListenerInvocation(
          kind,
          deviceId,
          buttonMask,
          buttonValues,
          buttonCount,
          axes,
          axisCount,
          mapping,
          changeKind,
          changeIndex,
          changeValue));
}

// kind: 1 number, 2 string, 3 boolean, 4 color. Returns the result kind (0
// none) and parks the value for the getters below.
EXPORT uint8_t riveScriptedHostDataConvert(
    EditorScriptedHost* host,
    const char* method,
    uint8_t kind,
    float number,
    const char* text,
    uint8_t boolean,
    int color)
{
  if (host == nullptr || !host->active() || method == nullptr)
  {
    return 0;
  }
  auto convert = [&](DataValue&& input) {
    TrapReport report{host};
    host->convertResult = ScriptBackend::ScriptDataResult();
    host->backend()->callDataConvert(
        host,
        host->self(),
        method,
        &input,
        &host->convertResult);
    return (uint8_t)host->convertResult.kind;
  };
  switch (kind)
  {
    case 1:
      return convert(DataValueNumber(number));
    case 2:
      return convert(DataValueString(text == nullptr ? "" : text));
    case 3:
      return convert(DataValueBoolean(boolean != 0));
    case 4:
      return convert(DataValueColor(color));
    default:
      return 0;
  }
}

EXPORT float riveScriptedHostConvertNumber(EditorScriptedHost* host)
{
  return host == nullptr ? 0 : host->convertResult.number;
}

EXPORT const char* riveScriptedHostConvertString(EditorScriptedHost* host)
{
  return host == nullptr ? "" : host->convertResult.string.c_str();
}

EXPORT bool riveScriptedHostConvertBoolean(EditorScriptedHost* host)
{
  return host != nullptr && host->convertResult.boolean;
}

EXPORT int riveScriptedHostConvertColor(EditorScriptedHost* host)
{
  return host == nullptr ? 0 : host->convertResult.color;
}

/// Installs the Dart functions the nodes of a path effect update read and
/// write through, by the ids Dart handed out for that update.
EXPORT void riveWasmInitNodeCallbacks(
    NodeReadCallback transform,
    NodeReadCallback worldTransform,
    NodeSetCallback set,
    NodeWriteCallback setWorldTransform,
    NodeWriteCallback decompose,
    NodePathCallback path,
    NodeParentCallback parent,
    NodeChildrenCallback children)
{
  s_nodeCallbacks.reset(new NodeCallbacks{
      transform,
      worldTransform,
      set,
      setWorldTransform,
      decompose,
      path,
      parent,
      children,
  });
}

EXPORT void riveWasmInitNodeResolveRefCallback(NodeParentCallback resolve)
{
  s_nodeResolveRef.reset(new NodeParentCallback(resolve));
}

#ifdef WITH_RIVE_TOOLS
/// Installs the Dart function that answers a plugin's reads of a scripted
/// object's buffer inputs, for every VM that serves them.
EXPORT void riveWasmInitInputBytesCallback(InputBytesCallback callback)
{
  s_inputBytesCallback.reset(new InputBytesCallback(callback));
}

/// Whether vm's input_bytes reads through the Dart callback, on the thread
/// this is called on; a VM that doesn't answers none.
EXPORT void riveWasmVMServeInputBytes(WasmScriptingVM* vm, uint8_t serve)
{
  if (vm == nullptr)
  {
    return;
  }
  if (serve == 0)
  {
    vm->inputBytesSource(nullptr);
    s_inputBytesSources.erase(vm);
    return;
  }
  auto source = std::make_unique<EditorInputBytesSource>(vm);
  vm->inputBytesSource(source.get());
  s_inputBytesSources[vm] = std::move(source);
}
#endif

/// Installs the Dart functions that answer names, lookups by name and an
/// artboard's size for the nodes the node callbacks read.
EXPORT void riveWasmInitNodeQueryCallbacks(
    NodeNameCallback name,
    NodeFindCallback find,
    NodeReadCallback artboardMetrics)
{
  s_nodeQueryCallbacks.reset(new NodeQueryCallbacks{
      name,
      find,
      artboardMetrics,
  });
}

/// Installs the Dart function that answers a node's own box, minX, minY,
/// maxX, maxY in its local space, for the nodes the node callbacks read.
EXPORT void riveWasmInitNodeBoundsCallback(NodeReadCallback bounds)
{
  s_nodeBounds.reset(new NodeReadCallback(bounds));
}

/// Lends the host's script the artboard its object lives in: Dart's node
/// ids for that artboard and for the object, 0 for none.
EXPORT void riveScriptedHostSetStageNodes(
    EditorScriptedHost* host,
    Factory* factory,
    uint32_t artboard,
    uint32_t self)
{
#ifdef WITH_RIVE_TOOLS
  if (host != nullptr)
  {
    host->setStageNodes(factory, artboard, self);
  }
#endif
}

// The paint snapshot is what the Luau lane's DartPaint table exposes; the
// returned path is ref'd for Dart, null when the script did not run. shape
// is Dart's id for the node, 0 for none.
EXPORT RenderPath* riveScriptedHostPathEffect(
    EditorScriptedHost* host,
    Factory* factory,
    RenderPath* source,
    uint32_t isStroke,
    uint32_t cap,
    uint32_t join,
    uint32_t blendMode,
    uint32_t color,
    float thickness,
    float feather,
    uint32_t shape)
{
  if (host == nullptr || !host->active() || factory == nullptr ||
      source == nullptr)
  {
    return nullptr;
  }
  PathEffectPaintWire paint;
  paint.style = (uint32_t)(isStroke != 0 ? RenderPaintStyle::stroke
                                         : RenderPaintStyle::fill);
  paint.cap = cap;
  paint.join = join;
  paint.blendMode = blendMode;
  paint.color = color;
  paint.thickness = thickness;
  paint.feather = feather;
  const RawPath& sourcePath = renderPathToRawPath(factory, source);
  RawPath outPath;
  TrapReport report{host};
  bool ran;
  bool previousPhase = host->enterUpdatePhase();
#ifdef WITH_RIVE_TOOLS
  if (shape != 0 && s_nodeCallbacks != nullptr)
  {
    EditorNodeSource nodes(s_nodeCallbacks, factory);
    ran = host->vm()->callPathEffectUpdate(
        host,
        host->self(),
        sourcePath,
        paint,
        &nodes,
        shape,
        &outPath);
  }
  else
#endif
  {
    ran = host->vm()->callPathEffectUpdate(
        host,
        host->self(),
        sourcePath,
        paint,
        nullptr,
        &outPath);
  }
  host->restoreUpdatePhase(previousPhase);
  if (!ran)
  {
    return nullptr;
  }
  auto renderPath = factory->makeRenderPath(
      outPath,
      renderPathFillRule(factory, source));
  retainScriptedPathQueries(renderPath.get(), outPath);
  return renderPath.release();
}

EXPORT bool riveScriptedHostNumberMethod(
    EditorScriptedHost* host,
    const char* name,
    const float* args,
    uint32_t argCount,
    float* outResult)
{
  if (host == nullptr || !host->active() || name == nullptr ||
      outResult == nullptr)
  {
    return false;
  }
  TrapReport report{host};
  return host->backend()
      ->callNumberMethod(host, host->self(), name, args, argCount, outResult);
}

EXPORT bool riveScriptedHostBooleanMethod(
    EditorScriptedHost* host,
    const char* name)
{
  if (host == nullptr || !host->active() || name == nullptr)
  {
    return false;
  }
  TrapReport report{host};
  return host->backend()->callBooleanMethod(host, host->self(), name);
}

EXPORT void riveScriptedHostLayoutResize(
    EditorScriptedHost* host,
    float width,
    float height)
{
  if (host == nullptr || !host->active())
  {
    return;
  }
  TrapReport report{host};
  host->backend()->callLayoutResize(host, host->self(), Vec2D(width, height));
}

EXPORT bool riveScriptedHostLayoutMeasure(
    EditorScriptedHost* host,
    float* outSize)
{
  if (host == nullptr || !host->active() || outSize == nullptr)
  {
    return false;
  }
  Vec2D size;
  TrapReport report{host};
  if (!host->backend()->callLayoutMeasure(host, host->self(), &size))
  {
    return false;
  }
  outSize[0] = size.x;
  outSize[1] = size.y;
  return true;
}

// ---- editor views -----------------------------------------------------------
// The views an edit-time module (rive/editor) makes for the editor's surfaces:
// a rive::EditorViewHost drives each, the same driver the CLI editor uses. A
// module (rive::EditorModule) adopts a VM booted with riveWasmVMBoot (Dart
// keeps only its console) and its views share it, so the editor boots a plugin
// once however many views it shows. Dart holds one reference to the module and
// each view another; the VM goes with the last of them. A view keeps what Dart
// reads back (the status, a url) alive between calls. The host's own lines land
// in the VM's console beside the module's prints.
//
// What a view is about is its subject: a subject's own exports make the view
// and speak for it (riveFormatView*, below), and riveEditorView* drives it
// whichever subject made it.
namespace
{
struct EditorViewHandle
{
  virtual ~EditorViewHandle() = default;
  virtual EditorViewHost& host() = 0;

  std::string url;
  // The height riveEditorViewMeasure found, read back by
  // riveEditorViewMeasuredHeight.
  float measuredHeight = 0.0f;
  // A section's fields as riveEditorViewFields last listed them, and the
  // text value riveEditorViewFieldString last read.
  std::vector<EditorViewHost::Field> fields;
  std::string fieldString;
  // What riveEditorViewTakeCopy and riveEditorViewTakeCursor last read.
  std::string copied;
  std::string selected;
  std::string cursor;

  const EditorViewHost::Field* field(int index) const
  {
    return index >= 0 && index < (int)fields.size() ? &fields[index] : nullptr;
  }
};

// A view of one document of a FileFormat. Single inheritance, so Dart's one
// pointer reads as this and as its handle.
struct EditorFormatView final : EditorViewHandle
{
  explicit EditorFormatView(rcp<EditorModule> module)
      : format(std::move(module))
  {}
  EditorViewHost& host() override { return format; }

  FormatViewHost format;
  // The edit riveFormatViewTakeEdit took, read back until the next take.
  FormatViewHost::Edit edit;
  std::vector<FormatViewHost::Problem> problems;
};

// A section of an ObjectInspector. Single inheritance, as a format view.
struct EditorObjectView final : EditorViewHandle
{
  explicit EditorObjectView(rcp<EditorModule> module)
      : inspector(std::move(module))
  {}
  EditorViewHost& host() override { return inspector; }

  ObjectViewHost inspector;
  // The objects being handed over, between begin and open or send.
  std::vector<ObjectViewHost::Object> objects;
  // What the next command or section reads of the file, when it reads it.
  std::vector<ObjectViewHost::Object> file;
  bool hasFile = false;
  // The open timeline for the next command, and whether one is.
  ObjectViewHost::Timeline timeline;
  bool hasTimeline = false;
  // The artboard being edited for the next command, and whether one is.
  ObjectViewHost::ActiveArtboard artboard;
  bool hasArtboard = false;
  // The edit riveObjectViewTakeEdit took, read back until the next take.
  ObjectViewHost::Edit edit;
  // Where the stage is, for the next tool that opens or hears it moved.
  StageViewHost::State stage;
  // What riveObjectViewTakeWindow last read.
  std::string windowRequest;
};

// A view of a StageOverlay. Single inheritance, as a format view.
struct EditorStageView final : EditorViewHandle
{
  explicit EditorStageView(rcp<EditorModule> module)
      : overlay(std::move(module))
  {}
  EditorViewHost& host() override { return overlay; }

  StageViewHost overlay;
  // The stage being handed over, for the next open or send.
  StageViewHost::State state;
};

// A popout another view opened. Single inheritance, as a format view.
struct EditorPopoutView final : EditorViewHandle
{
  explicit EditorPopoutView(rcp<EditorModule> module)
      : popout(std::move(module))
  {}
  EditorViewHost& host() override { return popout; }

  PopoutViewHost popout;
  // The height riveEditorPopoutCanvas found, read back by
  // riveEditorPopoutCanvasHeight.
  float canvasHeight = 0.0f;
};

// `lines` split on newlines, without empty lines.
std::vector<std::string> splitLines(const char* lines)
{
  std::vector<std::string> list;
  std::string all = lines == nullptr ? "" : lines;
  size_t at = 0;
  while (at < all.size())
  {
    size_t end = all.find('\n', at);
    if (end == std::string::npos)
    {
      end = all.size();
    }
    if (end > at)
    {
      list.push_back(all.substr(at, end - at));
    }
    at = end + 1;
  }
  return list;
}
} // namespace

EXPORT EditorModule* riveEditorModuleCreate(WasmScriptingVM* vm)
{
  if (vm == nullptr)
  {
    return nullptr;
  }
  return make_rcp<EditorModule>(
             std::unique_ptr<WasmScriptingVM>(vm),
             [vm](const std::string& line) {
               if (auto* console = consoleFor(vm))
               {
                 console->print(line.data(), line.size());
                 console->print("\n", 1);
               }
             })
      .release();
}

// Drops Dart's reference; the module lives on while a view is open on it.
EXPORT void riveEditorModuleDelete(EditorModule* module)
{
  if (module != nullptr)
  {
    module->unref();
  }
}

EXPORT void riveEditorModuleSetFile(EditorModule* module, File* file)
{
  if (module != nullptr)
  {
    module->file(ref_rcp(file));
  }
}

EXPORT void riveEditorModuleSetHostFile(EditorModule* module, File* file)
{
  if (module != nullptr)
  {
    module->hostFile(ref_rcp(file));
  }
}

EXPORT void riveEditorViewDelete(EditorViewHandle* view) { delete view; }

// The surfaces this editor offers views on, newline separated, for the
// views opened from here on.
EXPORT void riveEditorViewSetSurfaces(EditorViewHandle* view, const char* names)
{
  if (view == nullptr)
  {
    return;
  }
  view->host().surfaces(splitLines(names));
}

EXPORT bool riveEditorViewHasView(EditorViewHandle* view)
{
  return view != nullptr && view->host().hasView();
}

EXPORT const char* riveEditorViewStatus(EditorViewHandle* view)
{
  return view == nullptr ? "" : view->host().status().c_str();
}

EXPORT void riveEditorViewResize(EditorViewHandle* view, float w, float h)
{
  if (view != nullptr)
  {
    view->host().resize(w, h);
  }
}

// The view's content width for a viewport; the height reads back through
// riveEditorViewMeasuredHeight.
EXPORT float riveEditorViewMeasure(EditorViewHandle* view, float w, float h)
{
  if (view == nullptr)
  {
    return 0.0f;
  }
  Vec2D size = view->host().measure(w, h);
  view->measuredHeight = size.y;
  return size.x;
}

EXPORT float riveEditorViewMeasuredHeight(EditorViewHandle* view)
{
  return view == nullptr ? 0.0f : view->measuredHeight;
}

EXPORT bool riveEditorViewAdvance(EditorViewHandle* view, float seconds)
{
  return view != nullptr && view->host().advance(seconds);
}

EXPORT void riveEditorViewDraw(EditorViewHandle* view, Renderer* renderer)
{
  if (view != nullptr)
  {
    view->host().draw(renderer);
  }
}

EXPORT bool riveEditorViewPointer(
    EditorViewHandle* view,
    uint8_t kind,
    int32_t pointerId,
    float x,
    float y,
    int32_t button,
    uint32_t modifiers)
{
  return view != nullptr && view->host().pointer(
                                (int)kind,
                                (int)pointerId,
                                Vec2D(x, y),
                                (int)button,
                                modifiers);
}

EXPORT void riveEditorViewScroll(
    EditorViewHandle* view,
    int32_t pointerId,
    float x,
    float y,
    float dx,
    float dy)
{
  if (view != nullptr)
  {
    view->host().scroll((int)pointerId, Vec2D(x, y), Vec2D(dx, dy));
  }
}

EXPORT bool riveEditorViewKey(
    EditorViewHandle* view,
    int32_t key,
    int32_t modifiers,
    bool isPressed,
    bool isRepeat)
{
  return view != nullptr &&
         view->host().key((int)key, (int)modifiers, isPressed, isRepeat);
}

EXPORT void riveEditorViewText(EditorViewHandle* view, const char* utf8)
{
  if (view != nullptr && utf8 != nullptr)
  {
    view->host().text(utf8);
  }
}

EXPORT void riveEditorViewEditDone(EditorViewHandle* view, bool applied)
{
  if (view != nullptr)
  {
    view->host().editDone(applied);
  }
}

EXPORT void riveEditorViewEditCreated(
    EditorViewHandle* view,
    const char* editId,
    const char* id)
{
  if (view != nullptr && editId != nullptr && id != nullptr)
  {
    view->host().editCreated(editId, id);
  }
}

EXPORT void riveEditorViewTick(EditorViewHandle* view)
{
  if (view != nullptr)
  {
    view->host().tick();
  }
}

EXPORT bool riveEditorViewTakeRedraw(EditorViewHandle* view)
{
  return view != nullptr && view->host().takeRedraw();
}

EXPORT const char* riveEditorViewTakeUrl(EditorViewHandle* view)
{
  if (view == nullptr)
  {
    return "";
  }
  view->url = view->host().takeUrl();
  return view->url.c_str();
}

// The ids the view asked to select, one per line, or null when it asked
// for none.
EXPORT const char* riveEditorViewTakeSelect(EditorViewHandle* view)
{
  if (view == nullptr || !view->host().takeSelect(view->selected))
  {
    return nullptr;
  }
  return view->selected.c_str();
}

// Text the view asked to copy, or null when it asked for none.
EXPORT const char* riveEditorViewTakeCopy(EditorViewHandle* view)
{
  if (view == nullptr || !view->host().takeCopy(view->copied))
  {
    return nullptr;
  }
  return view->copied.c_str();
}

EXPORT bool riveEditorViewTakePaste(EditorViewHandle* view)
{
  return view != nullptr && view->host().takePasteRequest();
}

// The cursor the view asked for, or null when it asked for none.
EXPORT const char* riveEditorViewTakeCursor(EditorViewHandle* view)
{
  if (view == nullptr || !view->host().takeCursor(view->cursor))
  {
    return nullptr;
  }
  return view->cursor.c_str();
}

EXPORT void riveEditorViewPasted(EditorViewHandle* view, const char* text)
{
  if (view != nullptr)
  {
    view->host().pasted(text == nullptr ? "" : text);
  }
}

// ---- inspector sections -------------------------------------------------
// A view opened on the "fields" surface is the format's inspector section:
// Dart lists its fields once per fields version and reads each field's name,
// type, label and hints back by index into that list.

EXPORT int riveEditorViewFields(EditorViewHandle* view)
{
  if (view == nullptr)
  {
    return 0;
  }
  view->fields = view->host().fields();
  return (int)view->fields.size();
}

EXPORT int riveEditorViewFieldsVersion(EditorViewHandle* view)
{
  return view == nullptr ? 0 : view->host().fieldsVersion();
}

// `which`: 0 the name, 1 the type, 2 the label.
EXPORT const char* riveEditorViewFieldInfo(
    EditorViewHandle* view,
    int index,
    int which)
{
  const auto* field = view == nullptr ? nullptr : view->field(index);
  if (field == nullptr)
  {
    return "";
  }
  return which == 0   ? field->name.c_str()
         : which == 1 ? field->type.c_str()
                      : field->label.c_str();
}

EXPORT int riveEditorViewFieldHintCount(EditorViewHandle* view, int index)
{
  const auto* field = view == nullptr ? nullptr : view->field(index);
  return field == nullptr ? 0 : (int)field->hints.size();
}

// The key (`value` false) or value of hint `hint`.
EXPORT const char* riveEditorViewFieldHint(
    EditorViewHandle* view,
    int index,
    int hint,
    bool value)
{
  const auto* field = view == nullptr ? nullptr : view->field(index);
  if (field == nullptr || hint < 0 || hint >= (int)field->hints.size())
  {
    return "";
  }
  return value ? field->hints[hint].second.c_str()
               : field->hints[hint].first.c_str();
}

// 0 no binding, 1 read only, 2 writable.
EXPORT int riveEditorViewFieldBinding(EditorViewHandle* view, int index)
{
  const auto* field = view == nullptr ? nullptr : view->field(index);
  if (field == nullptr || !field->bound)
  {
    return 0;
  }
  return field->writable ? 2 : 1;
}

EXPORT double riveEditorViewFieldValue(EditorViewHandle* view, int index)
{
  return view == nullptr ? 0.0 : view->host().fieldValue(index);
}

EXPORT const char* riveEditorViewFieldString(EditorViewHandle* view, int index)
{
  if (view == nullptr)
  {
    return "";
  }
  view->fieldString = view->host().fieldText(index);
  return view->fieldString.c_str();
}

EXPORT void riveEditorViewSetField(
    EditorViewHandle* view,
    int index,
    double value)
{
  if (view != nullptr)
  {
    view->host().setField(index, value);
  }
}

EXPORT void riveEditorViewSetFieldString(
    EditorViewHandle* view,
    int index,
    const char* text)
{
  if (view != nullptr)
  {
    view->host().setFieldText(index, text == nullptr ? "" : text);
  }
}

// `phase`: 0 begin, 1 commit, 2 cancel.
EXPORT void riveEditorViewFieldGesture(
    EditorViewHandle* view,
    int index,
    int phase)
{
  if (view != nullptr)
  {
    view->host().fieldGesture(
        index,
        static_cast<EditorViewHost::Gesture>(phase));
  }
}

// ---- format views -----------------------------------------------------------
// The document subject: the view of one document of a FileFormat, driven by
// rive::FormatViewHost.

EXPORT EditorFormatView* riveFormatViewCreate(EditorModule* module)
{
  return module == nullptr ? nullptr : new EditorFormatView(ref_rcp(module));
}

// `artboards` is the format's declared names, newline separated.
EXPORT bool riveFormatViewOpen(
    EditorFormatView* view,
    const char* formatScriptId,
    const char* relPath,
    bool isText,
    const uint8_t* bytes,
    SizeType length,
    const char* artboards,
    const char* surface)
{
  if (view == nullptr)
  {
    return false;
  }
  return view->format.open(
      formatScriptId == nullptr ? "" : formatScriptId,
      relPath == nullptr ? "" : relPath,
      isText,
      Span<const uint8_t>(bytes, (size_t)length),
      splitLines(artboards),
      surface == nullptr || *surface == '\0' ? "pane" : surface);
}

EXPORT void riveFormatViewSetDocument(
    EditorFormatView* view,
    const uint8_t* bytes,
    SizeType length)
{
  if (view != nullptr)
  {
    view->format.setDocument(Span<const uint8_t>(bytes, (size_t)length));
  }
}

// The document's problems as one set: begin, one add per problem, end.
EXPORT void riveFormatViewProblemsBegin(EditorFormatView* view)
{
  if (view != nullptr)
  {
    view->problems.clear();
  }
}

EXPORT void riveFormatViewProblemsAdd(
    EditorFormatView* view,
    uint32_t beginLine,
    uint32_t beginColumn,
    uint32_t endLine,
    uint32_t endColumn,
    bool warning,
    const char* message)
{
  if (view != nullptr)
  {
    view->problems.push_back(
        {beginLine,
         beginColumn,
         endLine,
         endColumn,
         warning,
         message == nullptr ? "" : message});
  }
}

EXPORT void riveFormatViewProblemsEnd(EditorFormatView* view)
{
  if (view != nullptr)
  {
    view->format.setProblems(std::move(view->problems));
    view->problems.clear();
  }
}

// The first edit the view committed: true when one waits, after which the
// label, the document's whole new text and its validity read back until
// the next take.
EXPORT bool riveFormatViewTakeEdit(EditorFormatView* view)
{
  if (view == nullptr)
  {
    return false;
  }
  view->edit = {};
  return view->format.takeEdit(view->edit);
}

EXPORT const char* riveFormatViewEditLabel(EditorFormatView* view)
{
  return view == nullptr ? "" : view->edit.label.c_str();
}

EXPORT const uint8_t* riveFormatViewEditText(EditorFormatView* view)
{
  return view == nullptr ? nullptr : (const uint8_t*)view->edit.after.data();
}

EXPORT SizeType riveFormatViewEditTextLength(EditorFormatView* view)
{
  return view == nullptr ? 0 : (SizeType)view->edit.after.size();
}

EXPORT bool riveFormatViewEditValid(EditorFormatView* view)
{
  return view != nullptr && view->edit.valid;
}

// ---- object views -----------------------------------------------------------
// The selection subject: a section of an ObjectInspector, driven by
// rive::ObjectViewHost.

EXPORT EditorObjectView* riveObjectViewCreate(EditorModule* module)
{
  return module == nullptr ? nullptr : new EditorObjectView(ref_rcp(module));
}

// The objects as one set: begin, then for each object an add followed by its
// properties, then open or send.
EXPORT void riveObjectViewObjectsBegin(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->objects.clear();
  }
}

EXPORT void riveObjectViewObjectsAdd(
    EditorObjectView* view,
    const char* id,
    const char* type)
{
  if (view != nullptr)
  {
    view->objects.push_back(
        {id == nullptr ? "" : id, type == nullptr ? "" : type, {}});
  }
}

EXPORT void riveObjectViewObjectsNumber(
    EditorObjectView* view,
    const char* name,
    double value)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().properties.push_back(
        {name == nullptr ? "" : name, value, "", false});
  }
}

EXPORT void riveObjectViewObjectsText(
    EditorObjectView* view,
    const char* name,
    const char* value)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().properties.push_back(
        {name == nullptr ? "" : name, 0, value == nullptr ? "" : value, true});
  }
}

EXPORT void riveObjectViewObjectsKey(
    EditorObjectView* view,
    const char* property,
    int frame,
    double value,
    const char* interpolation)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().keys.push_back(
        {property == nullptr ? "" : property,
         frame,
         value,
         interpolation == nullptr ? "" : interpolation});
  }
}

// A key of a field of the last object's script, by the field's path.
EXPORT void riveObjectViewObjectsInputKey(
    EditorObjectView* view,
    const char* path,
    int frame,
    double value,
    const char* interpolation)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().inputKeys.push_back(
        {path == nullptr ? "" : path,
         frame,
         value,
         interpolation == nullptr ? "" : interpolation});
  }
}

// A bound field of the last object's script, by its path, and the view
// model path it reads.
EXPORT void riveObjectViewObjectsInputBind(
    EditorObjectView* view,
    const char* name,
    const char* path)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().inputBinds.push_back(
        {name == nullptr ? "" : name, 0, path == nullptr ? "" : path, true});
  }
}

EXPORT void riveObjectViewTimeline(
    EditorObjectView* view,
    const char* name,
    double fps,
    int duration,
    double frame)
{
  if (view != nullptr)
  {
    view->timeline = {name == nullptr ? "" : name, fps, duration, frame};
    view->hasTimeline = true;
  }
}

EXPORT void riveObjectViewArtboard(
    EditorObjectView* view,
    const char* id,
    const char* name,
    double left,
    double top,
    double right,
    double bottom)
{
  if (view != nullptr)
  {
    view->artboard.id = id == nullptr ? "" : id;
    view->artboard.name = name == nullptr ? "" : name;
    view->artboard.bounds[0] = left;
    view->artboard.bounds[1] = top;
    view->artboard.bounds[2] = right;
    view->artboard.bounds[3] = bottom;
    view->hasArtboard = true;
  }
}

EXPORT void riveObjectViewObjectsParent(
    EditorObjectView* view,
    const char* parent)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().parent = parent == nullptr ? "" : parent;
  }
}

EXPORT void riveObjectViewObjectsScript(
    EditorObjectView* view,
    const char* script)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().script = script == nullptr ? "" : script;
  }
}

// An input of the last object's script: a string when `text` is not null.
EXPORT void riveObjectViewObjectsInput(
    EditorObjectView* view,
    const char* name,
    double value,
    const char* text)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().inputs.push_back(
        {name == nullptr ? "" : name,
         value,
         text == nullptr ? "" : text,
         text != nullptr});
  }
}

// A bound property of the last object and the view model path it reads.
EXPORT void riveObjectViewObjectsBind(
    EditorObjectView* view,
    const char* name,
    const char* path)
{
  if (view != nullptr && !view->objects.empty())
  {
    view->objects.back().binds.push_back(
        {name == nullptr ? "" : name, 0, path == nullptr ? "" : path, true});
  }
}

EXPORT void riveObjectViewObjectsBounds(
    EditorObjectView* view,
    double left,
    double top,
    double right,
    double bottom)
{
  if (view != nullptr && !view->objects.empty())
  {
    auto& object = view->objects.back();
    object.hasBounds = true;
    object.bounds[0] = left;
    object.bounds[1] = top;
    object.bounds[2] = right;
    object.bounds[3] = bottom;
  }
}

// `artboards` is the inspector's declared names, newline separated.
EXPORT bool riveObjectViewOpen(
    EditorObjectView* view,
    const char* inspectorScriptId,
    const char* artboards)
{
  if (view == nullptr)
  {
    return false;
  }
  const bool opened = view->inspector.open(
      inspectorScriptId == nullptr ? "" : inspectorScriptId,
      std::move(view->objects),
      splitLines(artboards),
      view->hasFile ? &view->file : nullptr);
  view->file.clear();
  view->hasFile = false;
  view->objects.clear();
  return opened;
}

EXPORT int riveEditorApiVersion() { return kEditorApiVersion; }

EXPORT int riveEditorApiMinimum() { return kEditorApiMinimum; }

// The objects handed over so far are the whole file, for the next command.
// The ids selected in the editor, one per line, for the view the next open
// or send reaches (Selection.selected).
EXPORT void riveObjectViewSelected(EditorObjectView* view, const char* ids)
{
  if (view != nullptr)
  {
    view->inspector.setSelected(splitLines(ids));
  }
}

EXPORT void riveObjectViewObjectsAreFile(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->file = std::move(view->objects);
    view->objects.clear();
    view->hasFile = true;
  }
}

// `artboards` is the command's declared names, newline separated.
EXPORT bool riveObjectViewOpenCommand(
    EditorObjectView* view,
    const char* commandScriptId,
    const char* artboards)
{
  if (view == nullptr)
  {
    return false;
  }
  const bool opened = view->inspector.openCommand(
      commandScriptId == nullptr ? "" : commandScriptId,
      std::move(view->objects),
      splitLines(artboards),
      view->hasTimeline ? &view->timeline : nullptr,
      view->hasArtboard ? &view->artboard : nullptr,
      view->file);
  view->objects.clear();
  view->file.clear();
  view->hasFile = false;
  view->hasTimeline = false;
  view->hasArtboard = false;
  return opened;
}

// Where the stage is, for the next tool that opens or hears it moved.
EXPORT void riveObjectViewStage(
    EditorObjectView* view,
    const char* artboard,
    const char* animation,
    double time,
    double fps,
    double x,
    double y,
    double zoom,
    bool playing)
{
  if (view != nullptr)
  {
    view->stage = {
        artboard == nullptr ? "" : artboard,
        animation == nullptr ? "" : animation,
        time,
        fps,
        x,
        y,
        zoom,
        playing,
    };
  }
}

// `artboards` is the tool's declared names, newline separated.
EXPORT bool riveObjectViewOpenTool(
    EditorObjectView* view,
    const char* toolScriptId,
    const char* artboards)
{
  if (view == nullptr)
  {
    return false;
  }
  const bool opened = view->inspector.openTool(
      toolScriptId == nullptr ? "" : toolScriptId,
      std::move(view->objects),
      splitLines(artboards),
      view->hasArtboard ? &view->artboard : nullptr,
      view->stage);
  view->objects.clear();
  view->hasArtboard = false;
  return opened;
}

EXPORT void riveObjectViewSendStage(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->inspector.setStage(view->stage);
  }
}

EXPORT bool riveObjectViewTakeToolEnd(EditorObjectView* view)
{
  return view != nullptr && view->inspector.takeToolEnd();
}

EXPORT void riveObjectViewToolDeactivated(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->inspector.toolDeactivated();
  }
}

EXPORT double riveObjectViewToolPickRadius(EditorObjectView* view)
{
  return view == nullptr ? 0 : view->inspector.toolPickRadius();
}

EXPORT void riveObjectViewToolHitsBegin(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->inspector.toolHitsBegin();
  }
}

EXPORT void riveObjectViewToolHit(
    EditorObjectView* view,
    const char* id,
    int32_t kind,
    int32_t part,
    double distance)
{
  if (view != nullptr && id != nullptr)
  {
    view->inspector.toolHit(id, kind, part, distance);
  }
}

EXPORT uint32_t riveObjectViewToolInput(EditorObjectView* view)
{
  return view != nullptr ? view->inspector.toolInput() : 0;
}

EXPORT bool riveObjectViewToolSnaps(EditorObjectView* view)
{
  return view != nullptr && view->inspector.toolSnaps();
}

EXPORT void riveObjectViewToolSnap(EditorObjectView* view, double x, double y)
{
  if (view != nullptr)
  {
    view->inspector.toolSnap(x, y);
  }
}

// The point a press asked to drag, as x then y at `out`; false for none.
EXPORT bool riveObjectViewTakeToolSnapFrom(EditorObjectView* view, double* out)
{
  return view != nullptr && out != nullptr &&
         view->inspector.takeToolSnapFrom(out[0], out[1]);
}

EXPORT void riveObjectViewRunCommand(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->inspector.runCommand();
  }
}

// The popout the command's run asked for (EditorContext.openWindow), as
// ObjectViewHost::takeWindowRequest reads it, or null when it asked for none.
EXPORT const char* riveObjectViewTakeWindow(EditorObjectView* view)
{
  if (view == nullptr ||
      !view->inspector.takeWindowRequest(view->windowRequest))
  {
    return nullptr;
  }
  return view->windowRequest.c_str();
}

EXPORT void riveObjectViewObjectsSend(EditorObjectView* view)
{
  if (view != nullptr)
  {
    view->inspector.setObjects(
        std::move(view->objects),
        view->hasFile ? &view->file : nullptr);
    view->objects.clear();
    view->file.clear();
    view->hasFile = false;
  }
}

// The first edit the section committed: true when one waits, after which
// its label, changes and validity read back until the next take.
EXPORT bool riveObjectViewTakeEdit(EditorObjectView* view)
{
  if (view == nullptr)
  {
    return false;
  }
  view->edit = {};
  return view->inspector.takeEdit(view->edit);
}

EXPORT const char* riveObjectViewEditLabel(EditorObjectView* view)
{
  return view == nullptr ? "" : view->edit.label.c_str();
}

EXPORT bool riveObjectViewEditValid(EditorObjectView* view)
{
  return view != nullptr && view->edit.valid;
}

EXPORT int riveObjectViewEditChanges(EditorObjectView* view)
{
  return view == nullptr ? 0 : (int)view->edit.changes.size();
}

EXPORT const char* riveObjectViewEditObject(EditorObjectView* view, int index)
{
  return view->edit.changes[index].objectId.c_str();
}

EXPORT const char* riveObjectViewEditProperty(EditorObjectView* view, int index)
{
  return view->edit.changes[index].property.name.c_str();
}

EXPORT int riveObjectViewEditKind(EditorObjectView* view, int index)
{
  return (int)view->edit.changes[index].kind;
}

EXPORT double riveObjectViewEditX(EditorObjectView* view, int index)
{
  return view->edit.changes[index].x;
}

EXPORT double riveObjectViewEditY(EditorObjectView* view, int index)
{
  return view->edit.changes[index].y;
}

EXPORT bool riveObjectViewEditIsText(EditorObjectView* view, int index)
{
  return view->edit.changes[index].property.isText;
}

EXPORT double riveObjectViewEditNumber(EditorObjectView* view, int index)
{
  return view->edit.changes[index].property.number;
}

EXPORT const char* riveObjectViewEditText(EditorObjectView* view, int index)
{
  return view->edit.changes[index].property.text.c_str();
}

// ---- stage views ------------------------------------------------------------
// The stage subject: a view of a StageOverlay, driven by rive::StageViewHost.

EXPORT EditorStageView* riveStageViewCreate(EditorModule* module)
{
  return module == nullptr ? nullptr : new EditorStageView(ref_rcp(module));
}

// The stage, for the next open or send.
EXPORT void riveStageViewState(
    EditorStageView* view,
    const char* artboard,
    const char* animation,
    double time,
    double fps,
    double x,
    double y,
    double zoom,
    bool playing)
{
  if (view != nullptr)
  {
    view->state = {
        artboard == nullptr ? "" : artboard,
        animation == nullptr ? "" : animation,
        time,
        fps,
        x,
        y,
        zoom,
        playing,
    };
  }
}

// `artboards` is the overlay's declared names, newline separated.
EXPORT bool riveStageViewOpen(
    EditorStageView* view,
    const char* overlayScriptId,
    const char* artboards)
{
  return view != nullptr &&
         view->overlay.open(
             overlayScriptId == nullptr ? "" : overlayScriptId,
             view->state,
             splitLines(artboards));
}

EXPORT void riveStageViewSend(EditorStageView* view)
{
  if (view != nullptr)
  {
    view->overlay.state(view->state);
  }
}

// Whether a press at x, y is the view's.
EXPORT bool riveEditorViewHitTest(EditorViewHandle* view, float x, float y)
{
  return view != nullptr && view->host().hitTest(Vec2D(x, y));
}

// ---- popouts ----------------------------------------------------------------
// The popout subject: a view another view made, driven by
// rive::PopoutViewHost.

EXPORT EditorPopoutView* riveEditorPopoutCreate(EditorModule* module)
{
  return module == nullptr ? nullptr : new EditorPopoutView(ref_rcp(module));
}

// The popout `name` of the view `owner` drives, on the same module.
EXPORT bool riveEditorPopoutOpen(
    EditorPopoutView* view,
    EditorViewHandle* owner,
    const char* name)
{
  return view != nullptr && owner != nullptr &&
         view->popout.open(owner->host(), name == nullptr ? "" : name);
}

// The canvas width; the height is read back by riveEditorPopoutCanvasHeight.
EXPORT float riveEditorPopoutCanvas(EditorPopoutView* view)
{
  if (view == nullptr)
  {
    return 0.0f;
  }
  Vec2D size = view->popout.canvasSize();
  view->canvasHeight = size.y;
  return size.x;
}

EXPORT float riveEditorPopoutCanvasHeight(EditorPopoutView* view)
{
  return view == nullptr ? 0.0f : view->canvasHeight;
}

EXPORT bool riveEditorPopoutTakeClose(EditorPopoutView* view)
{
  return view != nullptr && view->popout.takeCloseRequest();
}

EXPORT void riveEditorPopoutCloseFor(EditorPopoutView* view, const char* reason)
{
  if (view != nullptr)
  {
    view->popout.closeFor(reason == nullptr ? "" : reason);
  }
}

#ifdef __EMSCRIPTEN__
EMSCRIPTEN_BINDINGS(RiveWasmBinding)
{
  // Takes a JS callback, so it lives here rather than as a raw export.
  emscripten::function(
      "riveWasmVMBoot",
      emscripten::optional_override(
          [](WasmPtr bytes,
             SizeType length,
             WasmPtr factory,
             emscripten::val hasData) -> WasmPtr {
            return (WasmPtr)bootVM(
                (const uint8_t*)bytes,
                (size_t)length,
                (Factory*)factory,
                hasData);
          }));
  emscripten::function("riveWasmInitNodeCallbacks", &riveWasmInitNodeCallbacks);
  emscripten::function(
      "riveWasmInitNodeResolveRefCallback",
      &riveWasmInitNodeResolveRefCallback);
  emscripten::function(
      "riveWasmInitNodeQueryCallbacks",
      &riveWasmInitNodeQueryCallbacks);
  emscripten::function(
      "riveWasmInitNodeBoundsCallback",
      &riveWasmInitNodeBoundsCallback);
#ifdef WITH_RIVE_TOOLS
  emscripten::function(
      "riveWasmInitInputBytesCallback",
      &riveWasmInitInputBytesCallback);
#endif
}
#endif

#endif // WITH_RIVE_SCRIPTING_WASM
