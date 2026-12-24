// Headless Metal rendering for test environments.
// This file is NOT compiled into flutter_runtime (end-user) builds.

#include "rive_native/external.hpp"
#include "renderer_context.hpp"
#include "rive/renderer/metal/render_context_metal_impl.h"
#include "rive/renderer/rive_renderer.hpp"
#include "rive_native/read_write_ring.hpp"
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
#include "rive_native/deferred_consumer.hpp"
#endif
#include <chrono>
#include <condition_variable>
#include <memory>
#include <mutex>
#include <unordered_map>

/// Holds a Metal device, command queue, and Rive render context for headless
/// rendering in test environments.
struct HeadlessContext
{
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  RiveNativeRendererContext* rendererContext; // ref-counted
};

/// A simplified Metal renderer for headless test rendering.
/// Uses a single render target (no triple-buffering) with a shared-mode buffer
/// for CPU-side pixel readback. Modeled after TestingWindowMetalTexture in the
/// runtime tests.
class HeadlessMetalRenderer
{
public:
  HeadlessMetalRenderer(HeadlessContext* ctx, uint32_t width, uint32_t height)
      : m_ctx(ctx)
      , m_width(width)
      , m_height(height)
  {
    auto renderCtxImpl = ctx->rendererContext->actual->static_impl_cast<
        rive::gpu::RenderContextMetalImpl>();
    m_renderTarget = renderCtxImpl->makeRenderTarget(
        MTLPixelFormatBGRA8Unorm, width, height);

    // Create a private texture for GPU rendering.
    MTLTextureDescriptor* desc = [[MTLTextureDescriptor alloc] init];
    desc.pixelFormat = MTLPixelFormatBGRA8Unorm;
    desc.width = width;
    desc.height = height;
    desc.usage = MTLTextureUsageRenderTarget;
    desc.textureType = MTLTextureType2D;
    desc.mipmapLevelCount = 1;
    desc.storageMode = MTLStorageModePrivate;
    m_renderTarget->setTargetTexture(
        [ctx->device newTextureWithDescriptor:desc]);

    // Create a shared buffer for CPU pixel readback.
    m_pixelReadBuff = [ctx->device
        newBufferWithLength:height * width * 4
                    options:MTLResourceStorageModeShared];

    m_renderer = std::make_unique<rive::RiveRenderer>(
        ctx->rendererContext->actual.get());
  }

  void begin(bool doClear, uint32_t color)
  {
    m_ctx->rendererContext->actual->beginFrame({
        .renderTargetWidth = m_width,
        .renderTargetHeight = m_height,
        .loadAction = doClear ? rive::gpu::LoadAction::clear
                              : rive::gpu::LoadAction::preserveRenderTarget,
        .clearColor = color,
    });
  }

  void end()
  {
    m_flushCommandBuffer = [m_ctx->queue commandBuffer];
    m_ctx->rendererContext->actual->flush(
        {.renderTarget = m_renderTarget.get(),
         .externalCommandBuffer = (__bridge void*)m_flushCommandBuffer});
    [m_flushCommandBuffer commit];
    [m_flushCommandBuffer waitUntilCompleted];
    m_flushCommandBuffer = nil;
  }

  /// Reads pixels from the GPU texture into the provided buffer.
  /// Buffer must be at least width * height * 4 bytes.
  /// Output format is RGBA8 (converted from BGRA8).
  bool readPixels(uint8_t* outputBuffer)
  {
    if (outputBuffer == nullptr)
    {
      return false;
    }

    id<MTLCommandBuffer> cmdBuf = [m_ctx->queue commandBuffer];
    id<MTLBlitCommandEncoder> blitEncoder = [cmdBuf blitCommandEncoder];

    [blitEncoder copyFromTexture:m_renderTarget->targetTexture()
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(m_width, m_height, 1)
                        toBuffer:m_pixelReadBuff
               destinationOffset:0
          destinationBytesPerRow:m_width * 4
        destinationBytesPerImage:m_height * m_width * 4];

    [blitEncoder endEncoding];
    [cmdBuf commit];
    [cmdBuf waitUntilCompleted];

    // Copy from shared buffer to output, converting BGRA → RGBA.
    const uint8_t* src = reinterpret_cast<const uint8_t*>(
        m_pixelReadBuff.contents);
    const size_t rowBytes = m_width * 4;
    for (uint32_t y = 0; y < m_height; ++y)
    {
      const uint8_t* srcRow = &src[y * rowBytes];
      uint8_t* dstRow = &outputBuffer[y * rowBytes];
      for (size_t x = 0; x < rowBytes; x += 4)
      {
        dstRow[x + 0] = srcRow[x + 2]; // R <- B
        dstRow[x + 1] = srcRow[x + 1]; // G
        dstRow[x + 2] = srcRow[x + 0]; // B <- R
        dstRow[x + 3] = srcRow[x + 3]; // A
      }
    }
    return true;
  }

  rive::RiveRenderer* renderer() { return m_renderer.get(); }

  uint32_t width() const { return m_width; }
  uint32_t height() const { return m_height; }

private:
  HeadlessContext* m_ctx;
  rive::rcp<rive::gpu::RenderTargetMetal> m_renderTarget;
  std::unique_ptr<rive::RiveRenderer> m_renderer;
  id<MTLBuffer> m_pixelReadBuff;
  id<MTLCommandBuffer> m_flushCommandBuffer;
  uint32_t m_width;
  uint32_t m_height;
};

// --- Headless FFI functions ---

EXPORT void* createHeadlessContext(bool disableFramebufferReads)
{
  @autoreleasepool
  {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (device == nil)
    {
      return nullptr;
    }
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (queue == nil)
    {
      return nullptr;
    }

    // Create the Rive render context. We __bridge_retained the device so
    // RiveNativeRendererContext can CFRelease it in its destructor.
    void* deviceRetained = (__bridge_retained void*)device;
    rive::gpu::RenderContextMetalImpl::ContextOptions options;
    options.disableFramebufferReads = disableFramebufferReads;
    auto ctx = rive::gpu::RenderContextMetalImpl::MakeContext(device, options);
    auto* rendererContext = new RiveNativeRendererContext(
        std::move(ctx), deviceRetained);

    auto* headless = new HeadlessContext();
    headless->device = device;
    headless->queue = queue;
    headless->rendererContext = rendererContext;
    return headless;
  }
}

EXPORT void* headlessContextFactory(void* headlessCtx)
{
  if (headlessCtx == nullptr)
  {
    return nullptr;
  }
  auto* ctx = static_cast<HeadlessContext*>(headlessCtx);
  return ctx->rendererContext->actual.get();
}

EXPORT void* createHeadlessRenderer(
    void* headlessCtx, uint32_t width, uint32_t height)
{
  if (headlessCtx == nullptr || width == 0 || height == 0)
  {
    return nullptr;
  }
  auto* ctx = static_cast<HeadlessContext*>(headlessCtx);
  return new HeadlessMetalRenderer(ctx, width, height);
}

EXPORT bool headlessClear(void* renderer, bool doClear, uint32_t color)
{
  if (renderer == nullptr)
  {
    return false;
  }
  static_cast<HeadlessMetalRenderer*>(renderer)->begin(doClear, color);
  return true;
}

EXPORT bool headlessFlush(void* renderer, float /*devicePixelRatio*/)
{
  if (renderer == nullptr)
  {
    return false;
  }
  static_cast<HeadlessMetalRenderer*>(renderer)->end();
  return true;
}

EXPORT rive::Renderer* headlessMakeRenderer(void* renderer)
{
  if (renderer == nullptr)
  {
    return nullptr;
  }
  return static_cast<HeadlessMetalRenderer*>(renderer)->renderer();
}

EXPORT bool headlessReadPixels(void* renderer, uint8_t* buffer)
{
  if (renderer == nullptr)
  {
    return false;
  }
  return static_cast<HeadlessMetalRenderer*>(renderer)->readPixels(buffer);
}

EXPORT void destroyHeadlessRenderer(void* renderer)
{
  if (renderer != nullptr)
  {
    delete static_cast<HeadlessMetalRenderer*>(renderer);
  }
}

EXPORT void destroyHeadlessContext(void* headlessCtx)
{
  if (headlessCtx == nullptr)
  {
    return;
  }
  auto* ctx = static_cast<HeadlessContext*>(headlessCtx);
  ctx->rendererContext->unref();
  delete ctx;
}

// A Flutter texture renderer without Flutter: the plugin's own
// createRiveRenderer on the headless device, so tests drive the real
// clear/flush/replay path. No texture registry, so nothing is presented.
static std::unordered_map<void*, ReadWriteRing*> g_textureRendererRings;

EXPORT void* createHeadlessTextureRenderer(
    void* headlessCtx, uint32_t width, uint32_t height)
{
  if (headlessCtx == nullptr || width == 0 || height == 0)
  {
    return nullptr;
  }
  auto* ctx = static_cast<HeadlessContext*>(headlessCtx);
  MTLTextureDescriptor* desc = [MTLTextureDescriptor
      texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                   width:width
                                  height:height
                               mipmapped:NO];
  desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> textures[3];
  for (auto& texture : textures)
  {
    texture = [ctx->device newTextureWithDescriptor:desc];
  }
  auto* ring = new ReadWriteRing();
  void* renderer = createRiveRenderer(
      nullptr,
      ctx->rendererContext,
      nullptr,
      (__bridge void*)ctx->queue,
      ring,
      (__bridge void*)textures[0],
      (__bridge void*)textures[1],
      (__bridge void*)textures[2],
      width,
      height);
  g_textureRendererRings[renderer] = ring;
  return renderer;
}

EXPORT void destroyHeadlessTextureRenderer(void* renderer)
{
  auto it = g_textureRendererRings.find(renderer);
  if (it == g_textureRendererRings.end())
  {
    return;
  }
  destroyRiveRenderer(renderer);
  delete it->second;
  g_textureRendererRings.erase(it);
}

#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
// Holds the shared deferred replay thread, as a replay slower than the
// display would, until released or until timeoutMs passes.
static std::mutex g_replayHoldMutex;
static std::condition_variable g_replayHoldReleased;
static bool g_replayHeld = false;

EXPORT void debugDeferredHoldReplay(uint32_t timeoutMs)
{
  {
    std::lock_guard<std::mutex> lock(g_replayHoldMutex);
    g_replayHeld = true;
  }
  rive_native::DeferredRenderThread::instance().post([timeoutMs] {
    std::unique_lock<std::mutex> lock(g_replayHoldMutex);
    g_replayHoldReleased.wait_for(
        lock, std::chrono::milliseconds(timeoutMs), [] {
          return !g_replayHeld;
        });
    g_replayHeld = false;
  });
}

EXPORT void debugDeferredReleaseReplay()
{
  std::lock_guard<std::mutex> lock(g_replayHoldMutex);
  g_replayHeld = false;
  g_replayHoldReleased.notify_all();
}
#endif
