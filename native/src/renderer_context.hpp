#ifndef RENDERER_CONTEXT_HPP
#define RENDERER_CONTEXT_HPP

#include "rive/refcnt.hpp"
#include "rive/renderer/render_context.hpp"
#include "rive_native/deferred_consumer.hpp"
#include <CoreFoundation/CoreFoundation.h>
#include <condition_variable>
#include <memory>
#include <mutex>

// How many of a context's frames the GPU has yet to finish. Shared with the
// frames' completion handlers, which can outlive the context.
class FramesInFlight
{
public:
  void add()
  {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_count++;
  }

  void finish()
  {
    {
      std::lock_guard<std::mutex> lock(m_mutex);
      m_count--;
    }
    m_finished.notify_all();
  }

  void waitForFewerThan(int limit)
  {
    std::unique_lock<std::mutex> lock(m_mutex);
    m_finished.wait(lock, [&] { return m_count < limit; });
  }

private:
  std::mutex m_mutex;
  std::condition_variable m_finished;
  int m_count = 0;
};

/// Holds a Rive GPU RenderContext and the retained CF pointer to the
/// Metal device that created it. Ref-counted so multiple consumers
/// (production renderer, headless test renderer) can share ownership.
class RiveNativeRendererContext : public rive::RefCnt<RiveNativeRendererContext>
{
public:
  RiveNativeRendererContext(
      std::unique_ptr<rive::gpu::RenderContext>&& context,
      void* deviceRetainedCF)
      : actual(std::move(context))
      , m_deviceRetainedCF(deviceRetainedCF)
  {}

  ~RiveNativeRendererContext()
  {
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
    rive_native::releaseContextDeferredState(actual.get());
#endif
    if (m_deviceRetainedCF)
    {
      CFRelease(m_deviceRetainedCF);
      m_deviceRetainedCF = nullptr;
    }
  }

  std::unique_ptr<rive::gpu::RenderContext> actual;
  const std::shared_ptr<FramesInFlight>
      framesInFlight = std::make_shared<FramesInFlight>();

private:
  void* m_deviceRetainedCF = nullptr;
};

#endif // RENDERER_CONTEXT_HPP
