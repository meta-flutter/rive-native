// Deferred session and consumer exports for Dart FFI. Split out of
// rive_luau_binding_gpu.cpp so the Flutter runtime, which stubs out Luau, can
// still link deferred rendering.
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
#include "rive_native/external.hpp"
#include "rive/renderer/render_context.hpp"
#include "rive/renderer/render_canvas.hpp"
#include "rive/renderer/ore/ore_context.hpp"
#include "rive/renderer/render_context_impl.hpp"
#include "rive/renderer/cmd/deferred_session.hpp"
#include "rive/renderer/cmd/deferred_replayer.hpp"
#include "rive_native/deferred_consumer.hpp"
#include "rive_native/deferred_host.hpp"
#include <unordered_map>
#include <vector>
#if defined(__EMSCRIPTEN_PTHREADS__)
#include <emscripten/emscripten.h>
#endif
#include <memory>
#include <mutex>
#include <thread>

using namespace rive;

// Platform render thread hook, see deferred_consumer.hpp. Unset runs inline.
static std::function<void(const std::function<void()>&)> g_renderThreadRunner;
void rive_native::setRenderThreadRunner(
    std::function<void(const std::function<void()>&)> runner)
{
  g_renderThreadRunner = std::move(runner);
}
void rive_native::runOnRenderThread(const std::function<void()>& task)
{
  if (g_renderThreadRunner)
  {
    g_renderThreadRunner(task);
  }
  else
  {
    task();
  }
}

static std::function<void(std::function<void()>)> g_renderThreadPoster;
void rive_native::setRenderThreadPoster(
    std::function<void(std::function<void()>)> poster)
{
  g_renderThreadPoster = std::move(poster);
}
void rive_native::postToRenderThread(std::function<void()> task)
{
  if (g_renderThreadPoster)
  {
    g_renderThreadPoster(std::move(task));
  }
  else
  {
    task();
  }
}

// Platform backpressure hook, see deferred_consumer.hpp. Unset accepts.
static std::function<bool()> g_canAcceptProbe;
void rive_native::setDeferredCanAcceptProbe(std::function<bool()> probe)
{
  g_canAcceptProbe = std::move(probe);
}
bool rive_native::deferredCanAcceptProbe()
{
  return !g_canAcceptProbe || g_canAcceptProbe();
}

EXPORT void riveDeleteDeferredSession(void* sessionPtr);

// Each window's engine has its own render context, so what a context owns is
// keyed by it and freed with it.
struct ContextDeferredState
{
  std::unique_ptr<rive::ore::Context> ore;
  rive::cmd::DeferredSession* session = nullptr;
};
// Consumers live with the session, not any texture. Resident tables must
// survive texture recreation, a fresh consumer could not re-learn resources.
// Never destroyed, like g_contextStates: freeing GPU objects at process exit
// can hang the driver.
static auto& g_sessionConsumers = *new std::unordered_map<
    void*,
    std::unique_ptr<rive_native::DeferredConsumer>>();
static std::mutex g_contextStatesMutex;
// A dead context's session, freed at the next release: a Windows engine
// destroys its plugins before its UI thread stops recording.
static rive::cmd::DeferredSession* g_retiredSession = nullptr;
static auto&
    g_contextStates = *new std::unordered_map<void*, ContextDeferredState>();

// The context's state with its ore context minted, or null when there is no
// context to mint one from. Caller holds g_contextStatesMutex.
static ContextDeferredState* contextState(void* renderContextPtr)
{
  auto* rc = static_cast<rive::gpu::RenderContext*>(renderContextPtr);
  if (rc == nullptr || rc->impl() == nullptr)
  {
    return nullptr;
  }
  auto& state = g_contextStates[renderContextPtr];
  if (!state.ore)
  {
    // makeOreContext queries GL, so it must run on the render thread when
    // the backend has one.
    rive_native::runOnRenderThread(
        [&] { state.ore = rc->impl()->makeOreContext(); });
  }
  return state.ore ? &state : nullptr;
}

EXPORT void* riveInitGPUScripting(void* renderContextPtr)
{
  std::lock_guard<std::mutex> lock(g_contextStatesMutex);
  auto* state = contextState(renderContextPtr);
  return state == nullptr ? nullptr : state->ore.get();
}

// The Dart thread that made, and records into, each session. Each window can
// run Dart on its own thread, still running at exit, so never destroyed.
static std::mutex g_sessionRecordersMutex;
static auto&
    g_sessionRecorders = *new std::unordered_map<void*, std::thread::id>();

static rive::cmd::DeferredSession* makeSession(
    const rive::ore::ReplayCaps& caps)
{
  auto* session = new rive::cmd::DeferredSession(caps);
  session->oreContext().setExposesTarget(rive_native::kDeferredTargetExposable);
  std::lock_guard<std::mutex> lock(g_sessionRecordersMutex);
  g_sessionRecorders[session] = std::this_thread::get_id();
  return session;
}

static bool recordsOnThisThread(void* sessionPtr)
{
  std::lock_guard<std::mutex> lock(g_sessionRecordersMutex);
  auto it = g_sessionRecorders.find(sessionPtr);
  return it != g_sessionRecorders.end() &&
         it->second == std::this_thread::get_id();
}

// Deferred recording session: records the file's 2D and GPU work into a
// pointer free serializable command stream. Replay runs the stream against a
// real RenderContext.

// The session is the import factory, pass it as the factory to loadRiveFile
// so the file's resources record. Free with riveDeleteDeferredSession.
EXPORT void* riveMakeDeferredSession(void* realOreContextPtr)
{
  // Null is allowed, web creates the session before the real ore context
  // exists and late binds its caps on texture attach.
  auto* realOre = static_cast<rive::ore::Context*>(realOreContextPtr);
  return makeSession(
      realOre != nullptr ? rive::ore::ReplayCaps::from(*realOre)
                         : rive::ore::ReplayCaps{});
}

// The session the render context owns. Every file imports through it and
// every artboard instances against it, so a resource recorded once resolves
// for whichever texture ends up replaying it. Never free it, the context does.
EXPORT void* riveContextDeferredSession(void* renderContextPtr)
{
  std::lock_guard<std::mutex> lock(g_contextStatesMutex);
  auto* state = contextState(renderContextPtr);
  if (state == nullptr)
  {
    return nullptr;
  }
  if (state->session == nullptr)
  {
    state->session = makeSession(rive::ore::ReplayCaps::from(*state->ore));
    // Scripts imported through the session talk GPU state to the real
    // context; only their drawing records.
    state->session->bindRenderContext(
        static_cast<rive::gpu::RenderContext*>(renderContextPtr));
  }
  return state->session;
}

void rive_native::releaseContextDeferredState(void* renderContextPtr)
{
  ContextDeferredState state;
  rive::cmd::DeferredSession* retired = nullptr;
  {
    std::lock_guard<std::mutex> lock(g_contextStatesMutex);
    auto it = g_contextStates.find(renderContextPtr);
    if (it == g_contextStates.end())
    {
      return;
    }
    state = std::move(it->second);
    g_contextStates.erase(it);
    if (state.session != nullptr)
    {
      // The context dies next, and a late frame must not reach it.
      state.session->bindRenderContext(nullptr);
      // The previous one's engine has shut down by now.
      retired = g_retiredSession;
      g_retiredSession = state.session;
    }
  }
  if (state.session != nullptr)
  {
    // Its consumer holds this context's GPU resources, so it goes now.
    std::lock_guard<std::mutex> lock(rive_native::hostMutex());
    g_sessionConsumers.erase(state.session);
  }
  if (retired != nullptr)
  {
    riveDeleteDeferredSession(retired);
  }
  // ~ContextGL issues glDelete* for its scratch objects, so it runs on the
  // render thread, same as minting.
  rive_native::runOnRenderThread([&] { state.ore.reset(); });
}

// Binds a render context to an already-created deferred session so
// session->renderContext() (and thus Artboard::factory()->renderContext())
// resolves. Sessions made via riveMakeDeferredSession — like the editor's,
// which the VM is created with — carry no context by default; native off-screen
// canvas work (e.g. cache-as-bitmap) must allocate against the same context the
// frame replays on. Idempotent; scripts that had their context set out-of-band
// still outrank this default.
EXPORT void riveDeferredSessionBindRenderContext(
    void* sessionPtr,
    void* renderContextPtr)
{
  auto* session = static_cast<rive::cmd::DeferredSession*>(sessionPtr);
  auto* rc = static_cast<rive::gpu::RenderContext*>(renderContextPtr);
  if (session == nullptr || rc == nullptr)
  {
    return;
  }
  session->bindRenderContext(rc);
}

EXPORT bool riveDeferredSessionSupportsLayerMask(void* sessionPtr)
{
  auto* session = static_cast<rive::cmd::DeferredSession*>(sessionPtr);
  return session != nullptr && session->supportsLayerMask();
}

rive_native::DeferredConsumer* rive_native::deferredConsumerFor(
    void* sessionPtr)
{
  auto& consumer = g_sessionConsumers[sessionPtr];
  if (consumer == nullptr)
  {
    consumer = std::make_unique<rive_native::DeferredConsumer>();
  }
  return consumer.get();
}

void rive_native::releaseDeferredGPUState()
{
  {
    std::lock_guard<std::mutex> lock(rive_native::hostMutex());
    g_sessionConsumers.clear();
  }
  std::vector<std::unique_ptr<rive::ore::Context>> ores;
  {
    std::lock_guard<std::mutex> lock(g_contextStatesMutex);
    for (auto& entry : g_contextStates)
    {
      ores.push_back(std::move(entry.second.ore));
    }
  }
  rive_native::runOnRenderThread([&] { ores.clear(); });
}

// Flush the destroys every live session recorded on this thread has queued.
// They otherwise wait for the session's next drawn frame, so an idle session
// holds its resources. A session another thread records into is left to it.
EXPORT void riveDeferredFlushDestroysAll()
{
#if !defined(__EMSCRIPTEN_PTHREADS__)
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
#endif
  for (auto& entry : g_sessionConsumers)
  {
    if (entry.second == nullptr || entry.first == nullptr ||
        !recordsOnThisThread(entry.first))
    {
      continue;
    }
    entry.second->flushPendingDestroys(
        *static_cast<rive::cmd::DeferredSession*>(entry.first));
  }
}

#if defined(__EMSCRIPTEN_PTHREADS__)
// riveCanvas registers the canvas and creates the renderer in the same task
// so nothing runs between them.
void rive::cmd::webReplayWorkerListen()
{
  // clang-format off
    EM_ASM({
        self.addEventListener('message', function(e) {
            var d = e.data;
            if (!d) { return; }
            if (d.riveCanvas) {
                var sp = _malloc(12);
                var heap = new Uint32Array(wasmMemory.buffer, sp, 3);
                heap[0] = d.canvas.width;
                heap[1] = d.canvas.height;
                heap[2] = d.tid;
                GL.offscreenCanvases[d.id] = {
                    offscreenCanvas: d.canvas,
                    canvasSharedPtr: sp,
                    id: d.id
                };
                var sel = "#" + d.id;
                var len = Module["lengthBytesUTF8"](sel) + 1;
                var selPtr = _malloc(len);
                Module["stringToUTF8"](sel, selPtr, len);
                Module["_riveDeferredWorkerCreateRenderer"](
                    selPtr, d.w, d.h, d.slot, d.inkbleed ? 1 : 0);
                _free(selPtr);
            }
        });
    });
  // clang-format on
}

EXPORT uint32_t riveDeferredWorkerTid()
{
  return (uint32_t)(uintptr_t)rive::cmd::WebReplayWorker::Instance().thread();
}
EXPORT int riveDeferredWorkerReady()
{
  return rive::cmd::WebReplayWorker::Instance().listening() ? 1 : 0;
}
#endif

// A web texture detaches on the replay worker, so the recording thread drops
// the frame it may have left open before the detach is posted.
EXPORT void riveDeferredSessionAbandonTargets(void* sessionPtr)
{
  static_cast<rive::cmd::DeferredSession*>(sessionPtr)
      ->abandonOpenTargetFrames();
}

EXPORT bool riveDeferredSessionNeedsFrames(void* sessionPtr)
{
  return static_cast<rive::cmd::DeferredSession*>(sessionPtr)->needsFrames();
}

// Test diagnostics: targets with a frame open in a session, and hosts holding
// a screen target in any render context's session.
EXPORT uint32_t riveDeferredSessionOpenTargets(void* sessionPtr)
{
  return (uint32_t)static_cast<rive::cmd::DeferredSession*>(sessionPtr)
      ->openTargetCount();
}

EXPORT uint32_t riveDeferredContextAttachedTargets()
{
  std::lock_guard<std::mutex> lock(g_contextStatesMutex);
  uint32_t count = 0;
  for (auto& entry : g_contextStates)
  {
    if (entry.second.session != nullptr)
    {
      count += (uint32_t)entry.second.session->attachedTargetCount();
    }
  }
  return count;
}

// Scripting GPU objects every render context's session holds in its
// replayer, read on the render thread that owns them.
EXPORT uint32_t riveDeferredContextOreObjects()
{
  std::vector<void*> sessions;
  {
    std::lock_guard<std::mutex> lock(g_contextStatesMutex);
    for (auto& entry : g_contextStates)
    {
      if (entry.second.session != nullptr)
      {
        sessions.push_back(entry.second.session);
      }
    }
  }
  uint32_t objects = 0;
  for (auto* session : sessions)
  {
    auto* consumer = rive_native::deferredConsumerFor(session);
    rive_native::runOnRenderThread([&] {
      const rive::cmd::GpuCensus census = consumer->gpuCensus();
      objects += census.oreTextures + census.oreBuffers + census.oreOther;
    });
  }
  return objects;
}

// Test diagnostic: render contexts holding deferred state.
EXPORT uint32_t riveDeferredContextCount()
{
  std::lock_guard<std::mutex> lock(g_contextStatesMutex);
  return (uint32_t)g_contextStates.size();
}

#ifdef DEBUG
// Test diagnostics: flush as another window's thread would, and the destroy
// bytes a session still has queued, taking them.
EXPORT void debugDeferredFlushDestroysAllOnOtherThread()
{
  std::thread(riveDeferredFlushDestroysAll).join();
}
EXPORT uint32_t debugDeferredTakePendingDestroyBytes(void* sessionPtr)
{
  auto pending = static_cast<rive::cmd::DeferredSession*>(sessionPtr)
                     ->takePendingDestroys();
  return (uint32_t)(pending.commands.size() + pending.oreCommands.size());
}
// Test diagnostic: the render context a session's scripts and offscreen
// canvases reach.
EXPORT void* debugDeferredSessionRenderContext(void* sessionPtr)
{
  return static_cast<rive::cmd::DeferredSession*>(sessionPtr)->renderContext();
}
#endif

EXPORT void riveDeleteDeferredSession(void* sessionPtr)
{
  auto* session = static_cast<rive::cmd::DeferredSession*>(sessionPtr);
  {
    std::lock_guard<std::mutex> lock(g_sessionRecordersMutex);
    g_sessionRecorders.erase(sessionPtr);
  }
#if defined(__EMSCRIPTEN_PTHREADS__)
  // Draining here can deadlock main against a job that proxies back to it.
  // The session leaves for the worker, so nothing on the page may keep it.
  EM_ASM({ Module["forgetDeferredWorkerSession"]($0); }, sessionPtr);
  rive_native::deferredWorkerSessionDetach(sessionPtr);
  rive_native::DeferredConsumer* consumer = nullptr;
  auto it = g_sessionConsumers.find(sessionPtr);
  if (it != g_sessionConsumers.end() && it->second != nullptr)
  {
    consumer = it->second.release();
  }
  g_sessionConsumers.erase(sessionPtr);
  // Queued behind every bind, wipe and replay of this session.
  auto& worker = rive::cmd::WebReplayWorker::Instance();
  if (consumer != nullptr || worker.listening())
  {
    worker.post([consumer, session] {
      rive_native::deferredWorkerSessionTeardown(session, consumer);
    });
    return;
  }
#else
  // The lock orders this against a platform thread freeing a host the
  // session is about to notify.
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
  auto it = g_sessionConsumers.find(sessionPtr);
  if (it != g_sessionConsumers.end())
  {
    // Queued replays name this consumer, so it is freed after them: on
    // Android behind them on the render thread, with the GL context current;
    // elsewhere inline, where its destructor drains.
    rive_native::DeferredConsumer* consumer = it->second.release();
    g_sessionConsumers.erase(it);
    rive_native::postToRenderThread([consumer] { delete consumer; });
  }
#endif
  delete session;
}

// Record and replay microseconds plus frames since the last call, and the
// largest producer stream any one of those frames recorded. A session's stream
// drains at the frame boundary, so the peak is sampled at snapshot rather than
// read live.
EXPORT void riveDeferredThreadStats(
    void* sessionPtr,
    uint64_t* outRecordUs,
    uint64_t* outReplayUs,
    uint32_t* outFrames,
    uint64_t* outStreamPeakBytes)
{
#if !defined(__EMSCRIPTEN_PTHREADS__)
  // Orders this insert against the erase at context release.
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
#endif
  rive_native::deferredConsumerFor(sessionPtr)
      ->takeStats(outRecordUs, outReplayUs, outFrames, outStreamPeakBytes);
}

// Web readout without out params, sample into statics then read back. Web
// has one engine, so statics are fine.
static uint32_t g_lastRecordUs = 0;
static uint32_t g_lastReplayUs = 0;
static uint32_t g_lastFrames = 0;
static uint32_t g_lastStreamPeakBytes = 0;
EXPORT void riveDeferredSampleStats(void* sessionPtr)
{
  uint64_t recordUs = 0, replayUs = 0, streamPeakBytes = 0;
  uint32_t frames = 0;
#if !defined(__EMSCRIPTEN_PTHREADS__)
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
#endif
  rive_native::deferredConsumerFor(sessionPtr)
      ->takeStats(&recordUs, &replayUs, &frames, &streamPeakBytes);
  g_lastRecordUs = (uint32_t)recordUs;
  g_lastReplayUs = (uint32_t)replayUs;
  g_lastFrames = frames;
  // One frame of one session, so bytes fit a u32 with room to spare.
  g_lastStreamPeakBytes = (uint32_t)streamPeakBytes;
}
EXPORT uint32_t riveDeferredLastRecordUs() { return g_lastRecordUs; }
EXPORT uint32_t riveDeferredLastReplayUs() { return g_lastReplayUs; }
EXPORT uint32_t riveDeferredLastFrames() { return g_lastFrames; }
EXPORT uint32_t riveDeferredLastStreamPeakBytes()
{
  return g_lastStreamPeakBytes;
}

#if defined(__EMSCRIPTEN__)
// The web render driver checks this before recording and skips the whole
// frame when the consumer is behind, pacing without blocking or dropping.
// Native hosts gate per texture, see riveTextureCanAcceptDeferredFrame.
EXPORT int riveDeferredCanAccept(void* sessionPtr)
{
  if (!rive_native::deferredCanAcceptProbe())
  {
    return 0;
  }
#if defined(__EMSCRIPTEN_PTHREADS__)
  auto it = g_sessionConsumers.find(sessionPtr);
  if (it != g_sessionConsumers.end() && it->second != nullptr)
  {
    return it->second->canAccept() ? 1 : 0;
  }
#endif
  return 1;
}
#endif

#endif // RIVE_CANVAS && RIVE_ORE
