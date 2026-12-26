// Rive's GPU renderer for ivi-homescreen, in place of rive_native_linux.cpp
// and the GTK plugin.  Built with --with_ihs.
//
// This file is the part that has to be C++: Rive's replay classes.  The GL
// context, the buffers and the shell's textures are in ihs/ (Rust).
//
// Dart records on its UI thread.  Rive's replay worker, called the render
// thread here, replays the recording and is the only thread that uses GL.

#include "rive_native/external.hpp"

#if !defined(RIVE_CANVAS) || !defined(RIVE_ORE)
#error "--with_ihs needs --with_rive_canvas and Ore: frames are replayed"
#endif

#include "rive/renderer/gl/render_context_gl_impl.hpp"
#include "rive/renderer/gl/render_target_gl.hpp"
#include "rive/renderer/rive_renderer.hpp"
#include "rive_native/deferred_consumer.hpp"
#include "rive_native/deferred_host.hpp"
#include <atomic>
#include <cstdlib>
#include <future>
#include <memory>
#include <mutex>
#include <thread>

extern "C"
{
  // ihs/src/host.rs.  All on the render thread.
  void rive_ihs_with_work(void (*frame)(void*), void* userData);
  uint32_t rive_ihs_target(const void* host);
  void rive_ihs_present(const void* host);
}

namespace
{
using rive_native::DeferredRenderThread;

// Never freed: deleting GL objects at process exit can hang the driver.
std::atomic<rive::gpu::RenderContext*> g_context{nullptr};
std::atomic<std::thread::id> g_renderThread{};

void postToRenderThread(std::function<void()> task)
{
  DeferredRenderThread::instance().post(std::move(task));
}

void runOnRenderThread(const std::function<void()>& task)
{
  if (std::this_thread::get_id() == g_renderThread.load())
  {
    task();
    return;
  }
  std::promise<void> done;
  DeferredRenderThread::instance().post([&] {
    task();
    done.set_value();
  });
  done.get_future().wait();
}

// One Flutter texture.
class IhsRenderer : public rive_native::DeferredTextureHost
{
public:
  IhsRenderer(const void* host, uint32_t width, uint32_t height)
      : m_host(host), m_width(width), m_height(height)
  {}

  // hostMutex held, on the platform thread.  Dart has normally left the
  // session by now; after a hot restart nobody has.
  void retire()
  {
    if (m_deferredSession != nullptr)
    {
      m_deferredSession->abandonTargetFrame(m_screenTarget);
      m_deferredSession->detach(this);
      m_deferredSession = nullptr;
    }
  }

  bool deferredFlush()
  {
    rive_native::DeferredFrameJob job;
    if (snapshotDeferredFrame(job))
    {
      enqueueDeferredReplay(job, [this, job] {
        auto frame = [&] { replay(job); };
        rive_ihs_with_work(
            [](void* f) { (*static_cast<decltype(frame)*>(f))(); },
            &frame);
      });
    }
    return true;
  }

  // Null when there is no memory for the target.  Render thread.
  rive::Renderer* begin(bool clear, uint32_t color, bool inkbleed)
  {
    const uint32_t texture = rive_ihs_target(m_host);
    auto* context = g_context.load();
    if (texture == 0 || context == nullptr)
    {
      return nullptr;
    }
    if (m_renderer == nullptr)
    {
      m_target = rive::make_rcp<rive::gpu::TextureRenderTargetGL>(
          m_width,
          m_height);
      m_target->setTargetTexture(texture);
      m_renderer = std::make_unique<rive::RiveRenderer>(context);
    }
    // Presenting the last frame changed GL state behind Rive's back.
    context->static_impl_cast<rive::gpu::RenderContextGLImpl>()
        ->invalidateGLState();
    context->beginFrame({
        .renderTargetWidth = m_width,
        .renderTargetHeight = m_height,
        .loadAction = clear ? rive::gpu::LoadAction::clear
                            : rive::gpu::LoadAction::preserveRenderTarget,
        .clearColor = color,
        .enableInkbleed = inkbleed,
    });
    return m_renderer.get();
  }

  void setInkbleed(bool enabled) { m_inkbleed.store(enabled); }
  bool inkbleed() const { return m_inkbleed.load(); }

private:
  void replay(const rive_native::DeferredFrameJob& job);

  void end()
  {
    auto* context = g_context.load();
    context->flush({.renderTarget = m_target.get()});
    context->static_impl_cast<rive::gpu::RenderContextGLImpl>()
        ->unbindGLInternalResources();
    rive_ihs_present(m_host);
  }

  const void* m_host;
  const uint32_t m_width;
  const uint32_t m_height;
  rive::rcp<rive::gpu::TextureRenderTargetGL> m_target;
  std::unique_ptr<rive::RiveRenderer> m_renderer;
  std::atomic<bool> m_inkbleed{false};
};

class IhsFrameSink : public rive_native::HostFrameSink
{
public:
  IhsFrameSink(IhsRenderer* renderer, const rive_native::DeferredFrameJob& job)
      : HostFrameSink(job.doClear, job.color, job.target, job.replayOre)
      , m_renderer(renderer)
  {
    m_screenMode.enableInkbleed = renderer->inkbleed();
  }

  rive::gpu::RenderContext* renderContext() override { return g_context; }

  rive::Renderer* beginScreen(uint64_t, bool clear, uint32_t color) override
  {
    return m_renderer->begin(clear, color, m_screenMode.enableInkbleed);
  }

private:
  IhsRenderer* m_renderer;
};

void IhsRenderer::replay(const rive_native::DeferredFrameJob& job)
{
  IhsFrameSink sink(this, job);
  rive_native::replayDeferredFrame(job, sink, [this] { end(); });
}

// Runs fn on a renderer Dart may still use, or returns fallback.
template <typename R, typename F>
R withLive(IhsRenderer* renderer, R fallback, F&& fn)
{
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
  return rive_native::hostIsLive(renderer) ? fn() : fallback;
}
} // namespace

// ---- For ihs/src/host.rs ----

extern "C" void rive_ihs_rt_post(void (*task)(void*), void* userData)
{
  postToRenderThread([task, userData] { task(userData); });
}

extern "C" bool rive_ihs_rt_make_render_context(
    void* (*getProcAddress)(const char*))
{
  if (!gladLoadCustomLoader(reinterpret_cast<GLADloadfunc>(getProcAddress)))
  {
    fprintf(stderr, "rive_native: no OpenGL ES functions\n");
    return false;
  }
  // A way back should a driver draw wrong without MSAA.
  rive::gpu::RenderContextGLImpl::ContextOptions options;
  options.disablePixelLocalStorage = getenv("RIVE_IHS_MSAA") != nullptr;
  auto context = rive::gpu::RenderContextGLImpl::MakeContext(options);
  if (context == nullptr)
  {
    fprintf(stderr, "rive_native: Rive cannot use this GPU context\n");
    return false;
  }
  fprintf(
      stderr,
      "rive_native: rendering with %s, %s, %s\n",
      glGetString(GL_RENDERER),
      glGetString(GL_VERSION),
      context->platformFeatures().supportsRasterOrderingMode ? "one sample"
                                                             : "MSAA");
  g_renderThread = std::this_thread::get_id();
  g_context = context.release();
  rive_native::setRenderThreadRunner(runOnRenderThread);
  rive_native::setRenderThreadPoster(postToRenderThread);
  return true;
}

extern "C" void* rive_ihs_renderer_new(
    const void* host,
    uint32_t width,
    uint32_t height)
{
  auto* renderer = new IhsRenderer(host, width, height);
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
  rive_native::noteHostCreated(renderer);
  return renderer;
}

extern "C" void rive_ihs_renderer_retire(void* pointer)
{
  auto* renderer = static_cast<IhsRenderer*>(pointer);
  std::lock_guard<std::mutex> lock(rive_native::hostMutex());
  rive_native::noteHostDestroyed(renderer);
  renderer->retire();
}

// Takes no lock: Dart may hold hostMutex while it waits for this thread.
extern "C" void rive_ihs_renderer_delete(void* pointer)
{
  delete static_cast<IhsRenderer*>(pointer);
}

// ---- For Dart, as on the other platforms ----

EXPORT rive::Factory* riveFactory() { return g_context.load(); }

EXPORT void* nativeTexture(IhsRenderer*) { return nullptr; }

EXPORT rive::Renderer* makeRenderer(IhsRenderer* renderer)
{
  return withLive<rive::Renderer*>(renderer, nullptr, [&] {
    return renderer->deferredScreenRenderer();
  });
}

EXPORT bool clear(IhsRenderer* renderer, bool doClear, uint32_t color)
{
  return withLive(renderer, false, [&] {
    if (renderer->deferredSession() == nullptr)
    {
      rive_native::warnNoDeferredSession();
      return false;
    }
    renderer->deferredClear(doClear, color);
    return true;
  });
}

EXPORT bool flush(IhsRenderer* renderer, float)
{
  return withLive(renderer, false, [&] {
    return renderer->deferredSession() != nullptr && renderer->deferredFlush();
  });
}

EXPORT int riveTextureCanAcceptDeferredFrame(IhsRenderer* renderer)
{
  return withLive(renderer, true, [&] {
    return renderer->deferredReplayHasRoom();
  });
}

EXPORT void riveTextureSetInkbleed(IhsRenderer* renderer, bool enabled)
{
  withLive(renderer, false, [&] {
    renderer->setInkbleed(enabled);
    return true;
  });
}

EXPORT void riveTextureUseDeferredSession(IhsRenderer* renderer, void* session)
{
  withLive(renderer, false, [&] {
    renderer->useDeferredSession(
        static_cast<rive::cmd::DeferredSession*>(session));
    return true;
  });
}
