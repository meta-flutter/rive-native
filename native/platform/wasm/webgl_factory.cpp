#include "rive/rive_types.hpp"

#include "rive/renderer/rive_render_image.hpp"
#include "rive/renderer/gl/render_context_gl_impl.hpp"
#include "rive/renderer/rive_renderer.hpp"
#include "rive/renderer/gl/render_target_gl.hpp"
#include "rive/renderer/ore/ore_context.hpp"

#include <emscripten.h>
#include <emscripten/bind.h>
#include <emscripten/val.h>
#include <emscripten/html5.h>
#include <pthread.h>
#if defined(__EMSCRIPTEN_PTHREADS__)
#include <emscripten/proxying.h>
#include <emscripten/threading.h>
#endif
using namespace emscripten;

#include <atomic>
#include <stdint.h>
#include <stdio.h>
#include <string>
#include <map>
#include <mutex>
#include <set>
#include <vector>

using namespace rive;
using namespace rive::gpu;

class WebGL2Renderer;
class WebGL2RenderImage;
class WebGL2RenderBuffer;

using PLSResourceID = uint64_t;
using WasmPtr = uint32_t;

static std::atomic<PLSResourceID> s_nextWebGL2BufferID;
static std::atomic<int> s_nextRendererID{0};
// Keys Module["images"]. Unlike the image's address, never reused, so a
// delete posted to another thread cannot hit a newer image.
static std::atomic<uint32_t> s_nextImageID{1};
// Guards the image <-> renderer texture links. A renderer only links images
// from its own thread, but an image's last ref can drop on any thread.
static std::mutex s_imageTexturesMutex;

#define EXPORT extern "C" EMSCRIPTEN_KEEPALIVE

#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
#include "rive/renderer/cmd/deferred_session.hpp"
#include "rive_native/deferred_consumer.hpp"
#include "rive_native/deferred_host.hpp"
#endif

// Singleton RiveRenderFactory implementation for WebGL 2.
// All objects are context free and keyed to actual resources the the specific
// GL contexts.
class WebGL2Factory : public RiveRenderFactory
{
public:
  static WebGL2Factory* Instance()
  {
    static WebGL2Factory s_webGLFactory;
    return &s_webGLFactory;
  }

  // Register GL contexts for resource deletion notifications.
  void registerContext(WebGL2Renderer* renderer)
  {
    m_renderers.insert(renderer);
  }
  void unregisterContext(WebGL2Renderer* renderer)
  {
    m_renderers.erase(renderer);
  }

  // Hooks for WebGL 2 objects to notify all contexts when they get deleted.
  void onWebGL2BufferDeleted(WebGL2RenderBuffer*);

  rcp<RenderImage> decodeImage(Span<const uint8_t> encodedBytes) override;
  rcp<RenderBuffer> makeRenderBuffer(
      RenderBufferType,
      RenderBufferFlags,
      size_t sizeInBytes) override;

private:
  WebGL2Factory() = default;

  rcp<RenderImage> onMakeImageFromPixels(
      uint32_t width,
      uint32_t height,
      Span<const uint8_t> rgbaPremul) override;

  std::set<WebGL2Renderer*> m_renderers;
};

EM_JS(
    void,
    decode_image,
    (uintptr_t renderImage,
     uint32_t imageID,
     uintptr_t imgDataPtr,
     int imgDataLength),
    {
      // clang-format off
          var images = Module["images"];
          if (!images)
          {
              images = new Map();
              Module["images"] = images;
          }

          // Copy out of the heap since a SharedArrayBuffer cannot back a Blob.
          // Use the live wasmMemory.buffer, a cached HEAP8 can detach on grow.
          var heap = new Uint8Array(wasmMemory.buffer);
          var sourceView = heap.subarray(imgDataPtr, imgDataPtr + imgDataLength);
          var buffer = new Uint8Array(imgDataLength);
          buffer.set(sourceView);
          var blob = new Blob([buffer]);
          if (typeof Image === "undefined" && typeof createImageBitmap !== "undefined") {
              // Workers have no Image, decode with createImageBitmap premultiplied
              // since browsers ignore UNPACK_PREMULTIPLY_ALPHA_WEBGL for ImageBitmap.
              createImageBitmap(blob, {premultiplyAlpha: "premultiply", colorSpaceConversion: "none"}).then(function(bitmap) {
                  images.set(imageID, bitmap);
                  Module["_setWebImage"](renderImage, bitmap.width, bitmap.height);
              }).catch(function(err) {
                  // Surface decode failures instead of an unhandled rejection.
                  console.error("rive deferred worker: createImageBitmap failed (len=" + imgDataLength + ")", err);
              });
          } else {
              var image = new Image();
              images.set(imageID, image);
              image.src = URL.createObjectURL(blob);
              image.onload = function() {
                  Module["_setWebImage"](renderImage, image.width, image.height);
              };
          }
      // clang-format on
    });

// RAII utility to set and restore the current GL context.
class ScopedGLContextMakeCurrent
{
public:
  ScopedGLContextMakeCurrent(EMSCRIPTEN_WEBGL_CONTEXT_HANDLE contextGL)
      : m_contextGL(contextGL)
      , m_previousContext(emscripten_webgl_get_current_context())
  {
    if (m_contextGL == m_previousContext)
    {
      m_ok = m_contextGL != 0;
    }
    else
    {
      // Handle 0 reports success while binding nothing, and a handle
      // from another thread resolves to nothing at all. Either way GL
      // calls would land on an undefined GLctx and throw out of wasm.
      m_ok = m_contextGL != 0 && emscripten_webgl_make_context_current(
                                     m_contextGL) == EMSCRIPTEN_RESULT_SUCCESS;
    }
    if (!m_ok)
    {
      static int warnings = 0;
      if (warnings < 8)
      {
        warnings++;
        fprintf(
            stderr,
            "rive_native: no GL context for handle %d on this "
            "thread, skipping GL work\n",
            (int)m_contextGL);
      }
    }
  }

  ~ScopedGLContextMakeCurrent()
  {
    // Restoring 0 would unbind the context and leave the next unguarded GL
    // call with nothing current, so leave ours bound instead.
    if (m_ok && m_previousContext != 0 && m_contextGL != m_previousContext)
    {
      emscripten_webgl_make_context_current(m_previousContext);
    }
  }

  // False when nothing is bound, callers must not issue GL.
  bool ok() const { return m_ok; }

private:
  const EMSCRIPTEN_WEBGL_CONTEXT_HANDLE m_contextGL;
  const EMSCRIPTEN_WEBGL_CONTEXT_HANDLE m_previousContext;
  bool m_ok;
};

EM_JS(
    void,
    upload_image,
    (EMSCRIPTEN_WEBGL_CONTEXT_HANDLE gl, uint32_t imageID),
    {
      var images = Module["images"];
      if (!images)
      {
        return;
      }

      var image = images.get(imageID);
      if (!image)
      {
        return;
      }
      gl = GL.getContext(gl).GLctx;
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
      gl.texImage2D(
          gl.TEXTURE_2D,
          0,
          gl.RGBA,
          gl.RGBA,
          gl.UNSIGNED_BYTE,
          image);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    });

EM_JS(void, delete_image, (uint32_t imageID), {
  var images = Module["images"];
  if (!images)
  {
    return;
  }

  var image = images.get(imageID);
  if (!image)
  {
    return;
  }
  // ImageBitmap (worker decode) must be closed explicitly.
  if (image.close)
  {
    image.close();
  }
  images.delete(imageID);
});

// High-level, context agnostic RenderImage for the WebGL2 system. Wraps a blob
// of encoded image data, which is then decoded and uploaded to a texture on
// each separate context.
class WebGL2RenderImage
    : public LITE_RTTI_OVERRIDE(RenderImage, WebGL2RenderImage)
{
public:
  WebGL2RenderImage(Span<const uint8_t> encodedBytes)
  {
    m_Width = 0;
    m_Height = 0;

    ref();
    decode_image(
        reinterpret_cast<uintptr_t>(this),
        m_id,
        // decode_image copies these so we don't need to allocate
        // storage for them
        reinterpret_cast<uintptr_t>(encodedBytes.data()),
        encodedBytes.size());
  }

  // Premultiplied RGBA8 pixels, kept to upload to each renderer that draws
  // the image.
  WebGL2RenderImage(
      uint32_t width,
      uint32_t height,
      Span<const uint8_t> rgbaPremul)
      : m_readyToUpload(true)
      , m_pixels(rgbaPremul.begin(), rgbaPremul.end())
  {
    m_Width = static_cast<int>(width);
    m_Height = static_cast<int>(height);
  }

  ~WebGL2RenderImage();

  void setWebImage(int width, int height)
  {
    m_Width = width;
    m_Height = height;
    m_readyToUpload = true;
    decodedAsync();
  }

  // Uploads to the renderer's context once, on its first draw after the
  // decode lands. Null until then.
  RenderImage* prep(WebGL2Renderer* webglRenderer);

  // Unlinks the renderer and hands back its texture, for the renderer to
  // free with its context current. Under s_imageTexturesMutex.
  rcp<RiveRenderImage> forgetRenderer(WebGL2Renderer* webglRenderer)
  {
    auto it = m_renderImages.find(webglRenderer);
    if (it == m_renderImages.end())
    {
      return nullptr;
    }
    auto renderImage = std::move(it->second);
    m_renderImages.erase(it);
    return renderImage;
  }

private:
  const uint32_t m_id = s_nextImageID++;
  bool m_readyToUpload = false;
  // decode_image put the element in this thread's Module["images"], which
  // another thread's Module cannot see, and only renderers on this thread
  // get a texture.
  const pthread_t m_thread = pthread_self();
  // One texture per renderer that drew this image: each canvas has its own
  // GL context, and widgets showing one file share its images.
  std::map<WebGL2Renderer*, rcp<RiveRenderImage>> m_renderImages;
  // Set for an image made from pixels rather than decoded by the browser.
  const std::vector<uint8_t> m_pixels;
};

EM_JS(void, notify_image_decoded, (), {
  if (Module["onImageDecoded"])
  {
    Module["onImageDecoded"]();
  }
});

// A still scene drew without this image and draws no more on its own.
static void notifyImageDecoded()
{
#if defined(__EMSCRIPTEN_PTHREADS__)
  if (!emscripten_is_main_runtime_thread())
  {
    emscripten_proxy_async(
        emscripten_proxy_get_system_queue(),
        emscripten_main_runtime_thread_id(),
        [](void*) { notify_image_decoded(); },
        nullptr);
    return;
  }
#endif
  notify_image_decoded();
}

EXPORT void setWebImage(WebGL2RenderImage* renderImage, int width, int height)
{
  renderImage->setWebImage(width, height);
  renderImage->unref();
  notifyImageDecoded();
}

// Shared object that holds the contents of a WebGL2Buffer. PLS buffers are
// synchronized to these contents on every draw.
class WebGL2BufferData : public RefCnt<WebGL2BufferData>
{
public:
  WebGL2BufferData(size_t sizeInBytes) : m_data(new uint8_t[sizeInBytes]) {}

  const uint8_t* contents() const { return m_data.get(); }

  uint8_t* writableAddress()
  {
    ++m_mutationID;
    return m_data.get();
  }

  // Used to know when a PLS buffer is out of sync.
  PLSResourceID mutationID() const { return m_mutationID; }

private:
  std::unique_ptr<uint8_t[]> m_data;
  PLSResourceID
      m_mutationID = 1; // So a 0-initialized PLS buffer will be out of sync.
};

// High-level, context agnostic RenderBuffer for the WebGL2 system. Wraps the
// buffer contents in a shared CPU-side WebGL2BufferData object, against which
// low-level PLS buffers are synchronized.
class WebGL2RenderBuffer
    : public LITE_RTTI_OVERRIDE(RenderBuffer, WebGL2RenderBuffer)
{
public:
  WebGL2RenderBuffer(
      RenderBufferType type,
      RenderBufferFlags flags,
      size_t sizeInBytes)
      : lite_rtti_override(type, flags, sizeInBytes)
      , m_bufferData(make_rcp<WebGL2BufferData>(sizeInBytes))
  {}

  ~WebGL2RenderBuffer()
  {
    WebGL2Factory::Instance()->onWebGL2BufferDeleted(this);
  }

  PLSResourceID uniqueID() const { return m_uniqueID; }
  rcp<WebGL2BufferData> bufferData() { return m_bufferData; }

  void* onMap() override { return m_bufferData->writableAddress(); }
  void onUnmap() override {}

private:
  const PLSResourceID m_uniqueID = ++s_nextWebGL2BufferID;
  rcp<WebGL2BufferData> m_bufferData;
};

// Wraps a PLS renderBuffer and keeps its contents synchronized to the given
// WebGL2BufferData.
class PLSSynchronizedBuffer
{
public:
  PLSSynchronizedBuffer(WebGL2Renderer*, WebGL2RenderBuffer*);

  ~PLSSynchronizedBuffer()
  {
    ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
    m_renderBuffer.reset();
  }

  rcp<RenderBuffer> get()
  {
    if (m_mutationID != m_webglBufferData->mutationID())
    {
      ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
      void* contents = m_renderBuffer->map();
      memcpy(
          contents,
          m_webglBufferData->contents(),
          m_renderBuffer->sizeInBytes());
      m_mutationID = m_webglBufferData->mutationID();
      m_renderBuffer->unmap();
    }
    return m_renderBuffer;
  }

private:
  const EMSCRIPTEN_WEBGL_CONTEXT_HANDLE m_contextGL;
  const rcp<WebGL2BufferData> m_webglBufferData;
  rcp<RenderBuffer> m_renderBuffer;
  PLSResourceID m_mutationID = 0; // Tells when we are out of sync with the
                                  // WebGL2BufferData.
};

// Wraps a tightly coupled RiveRenderer, RenderContext, and ore::Context, all
// bound to a single WebGL2 context. This is the single owner of both the PLS
// rendering context and the Ore GPU scripting context for a given canvas.
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
class WebGL2Renderer : public RiveRenderer,
                       public rive_native::DeferredTextureHost
#else
class WebGL2Renderer : public RiveRenderer
#endif
{
public:
  WebGL2Renderer(
      std::unique_ptr<RenderContext> renderContext,
      int width,
      int height)
      : RiveRenderer(renderContext.get())
      , m_renderContext(std::move(renderContext))
      , m_rendererID(++s_nextRendererID)
  {
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
    // Match the immediate path's opaque default before any recorded clear.
    m_deferredColor = 0xff000000;
#endif
    // Same GL context as the PLS RenderContext.
    m_oreContext = m_renderContext->impl()->makeOreContext();
    resize(width, height);
  }

  ~WebGL2Renderer()
  {
    // Destroy GL-owning members here, while our context is current: the
    // guard's scope ends before implicit member destruction would run.
    ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
    releaseImages();
    m_oreContext.reset();
    m_plsSynchronizedBuffers.clear();
    m_renderTarget.reset();
    m_renderContext.reset();
  }

  EMSCRIPTEN_WEBGL_CONTEXT_HANDLE contextGL() const { return m_contextGL; }

  PLSResourceID currentFrameID() const { return m_currentFrameID; }

  RenderContext* gpuRenderContext() const { return m_renderContext.get(); }
  ore::Context* oreContext() const { return m_oreContext.get(); }

  RenderContextGLImpl* renderContextGL() const
  {
    return m_renderContext->static_impl_cast<RenderContextGLImpl>();
  }

  void resize(int width, int height)
  {
    GLint sampleCount = 0;
    bool canInkbleed = false;
    ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
    if (makeCurrent.ok())
    {
      glBindFramebuffer(GL_FRAMEBUFFER, 0);
      glGetIntegerv(GL_SAMPLES, &sampleCount);
      // Inkbleed draws straight into the canvas's framebuffer, single
      // sampled, with the canvas's own depth and stencil. Only a canvas made
      // with depth and stencil and without antialias has them.
      auto attachmentBitSize = [](GLenum attachment, GLenum sizeParam) {
        GLint objectType = GL_NONE;
        glGetFramebufferAttachmentParameteriv(
            GL_FRAMEBUFFER,
            attachment,
            GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE,
            &objectType);
        GLint size = 0;
        if (objectType != GL_NONE)
        {
          glGetFramebufferAttachmentParameteriv(
              GL_FRAMEBUFFER,
              attachment,
              sizeParam,
              &size);
        }
        return size;
      };
      canInkbleed = sampleCount <= 1 &&
                    attachmentBitSize(
                        GL_DEPTH,
                        GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE) >= 24 &&
                    attachmentBitSize(
                        GL_STENCIL,
                        GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE) >= 8;
    }
    m_canInkbleed = canInkbleed;
    m_renderTarget = make_rcp<FramebufferRenderTargetGL>(
        width,
        height,
        0,
        sampleCount);
  }

  // Whether this canvas's framebuffer can draw inkbleed (shrinkbleed). Read
  // on the thread that owns the GL context.
  bool canInkbleed() const { return m_canInkbleed; }

  // Whether frames opened from now on ask for inkbleed. Set and read on the
  // page; a worker frame carries the value it was flushed with.
  void setInkbleed(bool enabled) { m_inkbleed = enabled; }

  RenderContext::FrameDescriptor makeFrameDescriptor(
      gpu::LoadAction loadAction,
      ColorInt color,
      bool inkbleed = false)
  {
    RenderContext::FrameDescriptor frameDescriptor = {
        .renderTargetWidth = m_renderTarget->width(),
        .renderTargetHeight = m_renderTarget->height(),
        .loadAction = loadAction,
        .clearColor = color,
    };
    if (inkbleed && m_canInkbleed)
    {
      frameDescriptor.enableInkbleed = true;
    }
    else if (m_renderTarget->sampleCount() > 1)
    {
      // Use MSAA if we were given a canvas with 'antialias: true'.
      frameDescriptor.msaaSampleCount = m_renderTarget->sampleCount();
    }
    else if (
        !m_renderContext->platformFeatures().supportsRasterOrderingMode &&
        !m_renderContext->platformFeatures().supportsAtomicMode)
    {
      // Always use MSAA if we don't have
      // WEBGL_shader_pixel_local_storage.
      frameDescriptor.msaaSampleCount = 4;
    }
    return frameDescriptor;
  }

  // "clear()" is our hook for the beginning of a frame.
  // TODO: Give this a better name!!
  void clear(ColorInt color)
  {
    freeOrphanedImageTextures();
    m_renderContext->beginFrame(
        makeFrameDescriptor(gpu::LoadAction::clear, color, m_inkbleed));
    ++m_currentFrameID;
  }

#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  // Hides the draining base method: the worker teardown orders drains; the
  // real ore context late binds here (no renderer at session creation).
  void useDeferredSession(rive::cmd::DeferredSession* session)
  {
    if (m_deferredSession == session)
    {
      return;
    }
    unbindDeferredSession();
    if (session != nullptr)
    {
      joinDeferredSession(session);
      // A worker renderer's device lives on the worker, which answered
      // these when it made the context.
      session->bindReplayCaps(
          m_workerMode ? m_workerCaps
                       : rive::ore::ReplayCaps::from(*m_oreContext));
      // Scripts ran at import with no device at all. This is the first
      // one to exist, so hand it over too: a size-less gpuCanvas() needs
      // it when layout finally calls resize().
      session->bindRenderContext(gpuRenderContext());
    }
  }
  void unbindDeferredSession()
  {
    if (m_deferredSession != nullptr)
    {
      leaveDeferredSession();
    }
  }
  // This renderer's GL lives on the replay worker, so flush replays there.
  // The selector names the transferred OffscreenCanvas for resizing. On the
  // worker, before the renderer is published to the page.
  void markWorkerMode(std::string canvasSelector)
  {
    m_workerMode = true;
    m_workerCanvasSelector = std::move(canvasSelector);
    m_workerCaps = rive::ore::ReplayCaps::from(*m_oreContext);
  }
  bool workerMode() const { return m_workerMode; }
  // Page side. Resizing clears the canvas, so the next frame carries the size
  // and the worker applies it in the task that draws.
  void resizeWithNextFrame(int width, int height)
  {
    m_nextFrameWidth = width;
    m_nextFrameHeight = height;
  }
  // On the worker, before any GL for this renderer. The browser can take a
  // context away at any time (too many on the page, a GPU reset). GL calls
  // on a lost one do nothing, and those that hand back an object hand back
  // null, which throws out of wasm at its next use. Sticky: a lost context
  // does not come back for this renderer, the page retires it instead.
  bool workerContextLost()
  {
    if (m_workerContextLost.load(std::memory_order_relaxed))
    {
      return true;
    }
    if (!emscripten_is_webgl_context_lost(m_contextGL))
    {
      return false;
    }
    markWorkerContextLost();
    return true;
  }
  // On the worker. Also the browser's webglcontextlost event lands here, which
  // is how an idle pooled canvas, with no job to find its loss, is known lost
  // before the page hands it to another consumer.
  void markWorkerContextLost()
  {
    if (m_workerContextLost.exchange(true, std::memory_order_acq_rel))
    {
      return;
    }
    fprintf(
        stderr,
        "rive_native: the replay worker's WebGL context for %s was lost\n",
        m_workerCanvasSelector.c_str());
  }
  // On the page.
  bool workerContextLostSeen() const
  {
    return m_workerContextLost.load(std::memory_order_acquire);
  }
  bool deferredFlush();
#endif

  void saveClipRect(float l, float t, float r, float b)
  {
    save();
    rcp<RenderPath> rect(WebGL2Factory::Instance()->makeEmptyRenderPath());
    rect->moveTo(l, t);
    rect->lineTo(r, t);
    rect->lineTo(r, b);
    rect->lineTo(l, b);
    rect->close();
    clipPath(rect.get());
  }

  void restoreClipRect() { restore(); }

  void drawImage(
      const RenderImage* renderImage,
      const ImageSampler imageSampler,
      BlendMode blendMode,
      float opacity,
      float additiveness) override
  {
    // Canvas textures are already RiveRenderImages — draw directly.
    if (lite_rtti_cast<const RiveRenderImage*>(renderImage) != nullptr)
    {
      RiveRenderer::drawImage(
          renderImage,
          ImageSampler::LinearClamp(),
          blendMode,
          opacity,
          additiveness);
      return;
    }
    LITE_RTTI_CAST_OR_RETURN(
        webglRenderImage,
        const WebGL2RenderImage*,
        renderImage);
    renderImage = ((WebGL2RenderImage*)webglRenderImage)->prep(this);
    if (renderImage != nullptr)
    {
      // The renderImage is done decoding.
      RiveRenderer::drawImage(
          renderImage,
          ImageSampler::LinearClamp(),
          blendMode,
          opacity,
          additiveness);
    }
  }

  void drawImageMesh(
      const RenderImage* renderImage,
      const ImageSampler imageSampler,
      rcp<RenderBuffer> vertices_f32,
      rcp<RenderBuffer> uvCoords_f32,
      rcp<RenderBuffer> indices_u16,
      uint32_t vertexCount,
      uint32_t indexCount,
      BlendMode blendMode,
      float opacity,
      float additiveness) override
  {
    // Canvas textures are already RiveRenderImages — draw directly.
    if (lite_rtti_cast<const RiveRenderImage*>(renderImage) != nullptr)
    {
      int currentGL = emscripten_webgl_get_current_context();
      if (currentGL != (int)m_contextGL)
      {
        fprintf(
            stderr,
            "[drawImageMesh] CONTEXT MISMATCH! RiveRenderImage "
            "img=%p rendererGL=%d currentGL=%d\n",
            renderImage,
            (int)m_contextGL,
            currentGL);
      }
      RiveRenderer::drawImageMesh(
          renderImage,
          ImageSampler::LinearClamp(),
          contextBuffer(vertices_f32),
          contextBuffer(uvCoords_f32),
          contextBuffer(indices_u16),
          vertexCount,
          indexCount,
          blendMode,
          opacity,
          additiveness);
      return;
    }
    LITE_RTTI_CAST_OR_RETURN(
        webglRenderImage,
        const WebGL2RenderImage*,
        renderImage);
    renderImage = ((WebGL2RenderImage*)webglRenderImage)->prep(this);
    if (renderImage != nullptr)
    {
      // The renderImage is done decoding.
      LITE_RTTI_CAST_OR_RETURN(
          vertexBuffer,
          WebGL2RenderBuffer*,
          vertices_f32.get());
      LITE_RTTI_CAST_OR_RETURN(
          uvBuffer,
          WebGL2RenderBuffer*,
          uvCoords_f32.get());
      LITE_RTTI_CAST_OR_RETURN(
          indexBuffer,
          WebGL2RenderBuffer*,
          indices_u16.get());
      RiveRenderer::drawImageMesh(
          renderImage,
          ImageSampler::LinearClamp(),
          refPLSBuffer(vertexBuffer),
          refPLSBuffer(uvBuffer),
          refPLSBuffer(indexBuffer),
          vertexCount,
          indexCount,
          blendMode,
          opacity,
          additiveness);
    }
  }

  void drawImageMeshInstanced(
      const RenderImage* renderImage,
      const ImageSampler imageSampler,
      rcp<RenderBuffer> vertices_f32,
      rcp<RenderBuffer> uvCoords_f32,
      rcp<RenderBuffer> indices_u16,
      uint32_t vertexCount,
      uint32_t indexCount,
      rcp<ImageMeshInstances> instances) override
  {
    // Canvas textures are already RiveRenderImages — draw directly.
    if (lite_rtti_cast<const RiveRenderImage*>(renderImage) != nullptr)
    {
      RiveRenderer::drawImageMeshInstanced(
          renderImage,
          ImageSampler::LinearClamp(),
          contextBuffer(vertices_f32),
          contextBuffer(uvCoords_f32),
          contextBuffer(indices_u16),
          vertexCount,
          indexCount,
          std::move(instances));
      return;
    }
    LITE_RTTI_CAST_OR_RETURN(
        webglRenderImage,
        const WebGL2RenderImage*,
        renderImage);
    renderImage = ((WebGL2RenderImage*)webglRenderImage)->prep(this);
    if (renderImage != nullptr)
    {
      // The renderImage is done decoding.
      LITE_RTTI_CAST_OR_RETURN(
          vertexBuffer,
          WebGL2RenderBuffer*,
          vertices_f32.get());
      LITE_RTTI_CAST_OR_RETURN(
          uvBuffer,
          WebGL2RenderBuffer*,
          uvCoords_f32.get());
      LITE_RTTI_CAST_OR_RETURN(
          indexBuffer,
          WebGL2RenderBuffer*,
          indices_u16.get());
      RiveRenderer::drawImageMeshInstanced(
          renderImage,
          ImageSampler::LinearClamp(),
          refPLSBuffer(vertexBuffer),
          refPLSBuffer(uvBuffer),
          refPLSBuffer(indexBuffer),
          vertexCount,
          indexCount,
          std::move(instances));
    }
  }

  void flush()
  {
    ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
    if (!makeCurrent.ok())
    {
      return;
    }
    m_renderContext->flush({.renderTarget = m_renderTarget.get()});
  }

  // Images holding a texture in this context. Under s_imageTexturesMutex.
  void trackImage(WebGL2RenderImage* image) { m_images.insert(image); }
  void forgetImage(WebGL2RenderImage* image) { m_images.erase(image); }
  // An image that died on another thread hands its texture here, to be
  // freed on this renderer's thread. Under s_imageTexturesMutex.
  void adoptOrphanedImageTexture(rcp<RiveRenderImage> renderImage)
  {
    m_orphanedImageTextures.push_back(std::move(renderImage));
  }

  // Frees this context's image textures. A pooled renderer would otherwise
  // keep a copy of every image it drew until the image dies.
  void releaseImages()
  {
    ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
    std::vector<rcp<RiveRenderImage>> renderImages;
    {
      std::lock_guard<std::mutex> lock(s_imageTexturesMutex);
      for (WebGL2RenderImage* image : m_images)
      {
        renderImages.push_back(image->forgetRenderer(this));
      }
      m_images.clear();
      for (auto& renderImage : m_orphanedImageTextures)
      {
        renderImages.push_back(std::move(renderImage));
      }
      m_orphanedImageTextures.clear();
    }
  }

  void freeOrphanedImageTextures()
  {
    std::vector<rcp<RiveRenderImage>> renderImages;
    {
      std::lock_guard<std::mutex> lock(s_imageTexturesMutex);
      renderImages.swap(m_orphanedImageTextures);
    }
    if (!renderImages.empty())
    {
      ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
      renderImages.clear();
    }
  }

  // Delete our corresponding PLS buffer when a WebGL2RenderBuffer is deleted.
  void onWebGL2BufferDeleted(PLSResourceID webglBufferID)
  {
    m_plsSynchronizedBuffers.erase(webglBufferID);
  }

private:
  rcp<RenderBuffer> refPLSBuffer(WebGL2RenderBuffer* wglBuff)
  {
    PLSSynchronizedBuffer& synchronizedBuffer = m_plsSynchronizedBuffers
                                                    .try_emplace(
                                                        wglBuff->uniqueID(),
                                                        this,
                                                        wglBuff)
                                                    .first->second;
    return synchronizedBuffer.get();
  }

  // WebGL2Factory buffers are CPU side (the deferred replay makes them too),
  // so they need this context's copy; the GL flush silently drops a draw
  // whose buffers aren't RenderBufferGLImpls. Other buffers pass through.
  rcp<RenderBuffer> contextBuffer(const rcp<RenderBuffer>& buffer)
  {
    auto* wglBuff = lite_rtti_cast<WebGL2RenderBuffer*>(buffer.get());
    return wglBuff != nullptr ? refPLSBuffer(wglBuff) : buffer;
  }

  const EMSCRIPTEN_WEBGL_CONTEXT_HANDLE
      m_contextGL = emscripten_webgl_get_current_context();

  std::unique_ptr<RenderContext> m_renderContext;
  std::unique_ptr<ore::Context> m_oreContext;
  rcp<FramebufferRenderTargetGL> m_renderTarget;

  std::map<PLSResourceID, PLSSynchronizedBuffer> m_plsSynchronizedBuffers;
  std::set<WebGL2RenderImage*> m_images;
  std::vector<rcp<RiveRenderImage>> m_orphanedImageTextures;

  PLSResourceID m_currentFrameID = 0;
  const int m_rendererID;
  // Probed in resize(): the canvas's framebuffer is single sampled with
  // enough depth and stencil for inkbleed.
  bool m_canInkbleed = false;
  bool m_inkbleed = false;
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  bool m_workerMode = false;
  int m_nextFrameWidth = 0;
  int m_nextFrameHeight = 0;
  std::string m_workerCanvasSelector;
  rive::ore::ReplayCaps m_workerCaps;
  std::atomic<bool> m_workerContextLost{false};
#endif
};

#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
// Replays recorded frames into this renderer's canvas.
class WebGLTextureFrameSink : public rive_native::HostFrameSink
{
public:
  WebGLTextureFrameSink(
      WebGL2Renderer* renderer,
      uint64_t target,
      bool clear,
      ColorInt color,
      bool inkbleed)
      : HostFrameSink(clear, color, target)
      , m_renderer(renderer)
  {
    // One renderer is one canvas and its session's only display, so a
    // stale target id from before a repoint still presents here.
    m_acceptAnyScreenTarget = true;
    // Canvas frames (layer masks, scripted canvases) open with the screen's
    // mode, which can only inkbleed when the canvas's framebuffer allows it.
    m_screenMode.enableInkbleed = inkbleed && renderer->canInkbleed();
  }

  rive::gpu::RenderContext* renderContext() override
  {
    return m_renderer->gpuRenderContext();
  }

  rive::Factory* factory() override
  {
    // The wasm build has no CPU image codecs, so replay decode must use
    // the browser async path, same as the immediate pipeline.
    return WebGL2Factory::Instance();
  }

  // The renderer owns the ore context, not the render context.
  rive::ore::Context* oreContext() override { return m_renderer->oreContext(); }
  rive::ore::Context* existingOreContext() override
  {
    return m_renderer->oreContext();
  }

  // Decoded images upload to a context on first use, which the renderer's
  // draw overrides do; a paint samples its image without one, so prep it
  // here. Null until the browser decode lands.
  rive::RenderImage* prepForeignImage(rive::RenderImage* image) override
  {
    auto* webglImage = lite_rtti_cast<WebGL2RenderImage*>(image);
    return webglImage != nullptr ? webglImage->prep(m_renderer) : image;
  }

  rive::Renderer* beginScreen(uint64_t target, bool clear, uint32_t color)
      override
  {
    // One WebGL2Renderer is one canvas, transferred to the replay worker
    // or not, and the base sink has already refused every target but this
    // canvas's.
    (void)target;
    m_renderer->freeOrphanedImageTextures();
    m_renderer->gpuRenderContext()->beginFrame(m_renderer->makeFrameDescriptor(
        clear ? gpu::LoadAction::clear : gpu::LoadAction::preserveRenderTarget,
        color,
        m_screenMode.enableInkbleed));
    return m_renderer;
  }

  rive::Renderer* beginCanvasContent(
      rive::gpu::RenderCanvas* canvas,
      uint32_t clearColor) override
  {
    m_activeCanvas = canvas;
    // This override does not chain to the base, so it owes the canvas the
    // same backing the base would have given it.
    m_renderer->renderContextGL()->ensureCanvasBacking(canvas);
    auto* rc = m_renderer->gpuRenderContext();
    RenderContext::FrameDescriptor d{};
    d.renderTargetWidth = canvas->width();
    d.renderTargetHeight = canvas->height();
    d.loadAction = gpu::LoadAction::clear;
    d.clearColor = clearColor;
    // The same mode the base sink gives a canvas; its texture target
    // allocates its own depth and stencil.
    const FrameMode mode = canvasMode(canvas);
    d.msaaSampleCount = mode.msaaSampleCount;
    d.enableInkbleed = mode.enableInkbleed;
    d.disableRasterOrdering = mode.disableRasterOrdering;
    d.clockwiseFillOverride = mode.clockwiseFillOverride;
    d.inkbleedOverride = mode.inkbleedOverride;
    rc->beginFrame(d);
    // Draws go through the renderer so async decoded images get prepped.
    // save isolates the canvas content renderer state.
    m_renderer->save();
    return m_renderer;
  }
  void endCanvasContent() override
  {
    if (m_activeCanvas == nullptr)
    {
      return;
    }
    m_renderer->restore();
    HostFrameSink::endCanvasContent();
  }

private:
  WebGL2Renderer* m_renderer;
};

bool WebGL2Renderer::deferredFlush()
{
  if (!m_deferredSession->endTargetFrame(screenTarget()))
  {
    // Another target on this session is still recording and owns the
    // window; this canvas keeps the last frame.
    return true;
  }
  if (!m_deferredSession->recordedThisFrame())
  {
    // Nothing recorded, the canvas keeps the last frame.
    return true;
  }
#if defined(__EMSCRIPTEN_PTHREADS__)
  // Set only for a canvas transferred to the replay worker, which owns this
  // renderer's GL context; the banner below marks the inline route instead.
  if (m_workerMode)
  {
    // The Dart render gate paces the producer so the queue never backlogs.
    rive_native::DeferredFrameJob job;
    if (!snapshotDeferredFrame(job))
    {
      return true;
    }
    const int width = m_nextFrameWidth;
    const int height = m_nextFrameHeight;
    m_nextFrameWidth = 0;
    // Set on the page, so the frame takes the value it was flushed with.
    const bool inkbleed = m_inkbleed;
    job.consumer->enqueue(
        [this, job, width, height, inkbleed] {
          // Runs on the worker that owns this renderer's GL context.
          ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
          // Sizing the canvas reads the GL viewport back, which is null on a
          // lost context and throws.
          if (workerContextLost())
          {
            return;
          }
          if (width != 0)
          {
            emscripten_set_canvas_element_size(
                m_workerCanvasSelector.c_str(),
                width,
                height);
            resize(width, height);
          }
          if (!makeCurrent.ok())
          {
            return;
          }
          WebGLTextureFrameSink
              sink(this, job.target, job.doClear, job.color, inkbleed);
          rive_native::replayDeferredFrame(job, sink, [&] {
            // Implicit swap presents the OffscreenCanvas when the worker
            // returns to the event loop.
            m_renderContext->flush({.renderTarget = m_renderTarget.get()});
          });
        },
        m_contextGL);
    return true;
  }
#endif
  static bool bannered = false;
  if (!bannered)
  {
    bannered = true;
    fprintf(stderr, "rive_native: deferred replay active (web W1 inline)\n");
  }
  ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
  if (!makeCurrent.ok())
  {
    // No context to replay into, drop the frame so the stream cannot grow.
    m_deferredSession->resetFrame();
    return true;
  }
  auto replayStart = std::chrono::steady_clock::now();
  auto* consumer = rive_native::deferredConsumerFor(m_deferredSession);
  consumer->addRecordUs(static_cast<uint64_t>(
      std::chrono::duration<double, std::micro>(replayStart - m_recordStart)
          .count()));
  auto noteReplayed = [&] {
    consumer->addReplayUs(static_cast<uint64_t>(
        std::chrono::duration<double, std::micro>(
            std::chrono::steady_clock::now() - replayStart)
            .count()));
    consumer->addFrame();
  };
  auto* replayer = &consumer->replayer();
  WebGLTextureFrameSink sink(
      this,
      screenTarget(),
      m_deferredDoClear,
      m_deferredColor,
      m_inkbleed);
  replayer->replayFrame(*m_deferredSession, sink);
  if (!sink.began())
  {
    // Replay never opened the screen, reset so the stream cannot
    // accumulate.
    static int skips = 0;
    if (skips < 16)
    {
      skips++;
      fprintf(
          stderr,
          "rive deferred: replay did not reach screen (2D stream "
          "%zu bytes), resetting frame\n",
          m_deferredSession->commandBuffer().commandBytes().size());
    }
    m_deferredSession->resetFrame();
    noteReplayed();
    return true;
  }
  m_renderContext->flush({.renderTarget = m_renderTarget.get()});
  m_deferredSession->resetFrame();
  if (replayer->droppedDraws() != 0)
  {
    fprintf(
        stderr,
        "rive deferred: %u draws DROPPED this frame (mixed factories "
        "or replay bug)\n",
        replayer->droppedDraws());
  }
  noteReplayed();
  ++m_currentFrameID;
  return true;
}
#endif

WebGL2RenderImage::~WebGL2RenderImage()
{
  // The last ref can drop on another thread (the replay worker tears down
  // sessions that replayed on main). The textures belong to renderers on
  // m_thread, so they go back to those renderers to free.
  const bool onOwnThread = pthread_equal(pthread_self(), m_thread);
  {
    std::lock_guard<std::mutex> lock(s_imageTexturesMutex);
    for (auto& [webglRenderer, renderImage] : m_renderImages)
    {
      webglRenderer->forgetImage(this);
      if (onOwnThread)
      {
        ScopedGLContextMakeCurrent makeCurrent(webglRenderer->contextGL());
        renderImage.reset();
      }
      else
      {
        webglRenderer->adoptOrphanedImageTexture(std::move(renderImage));
      }
    }
  }
  if (onOwnThread)
  {
    delete_image(m_id);
  }
#if defined(__EMSCRIPTEN_PTHREADS__)
  else
  {
    emscripten_proxy_async(
        emscripten_proxy_get_system_queue(),
        m_thread,
        [](void* imageID) { delete_image((uint32_t)(uintptr_t)imageID); },
        (void*)(uintptr_t)m_id);
  }
#endif
}

RenderImage* WebGL2RenderImage::prep(WebGL2Renderer* webglRenderer)
{
  if (!pthread_equal(pthread_self(), m_thread))
  {
    // The element is in the decoding thread's Module["images"], and the
    // texture bookkeeping is only touched from that thread.
    return nullptr;
  }
  auto existing = m_renderImages.find(webglRenderer);
  if (existing != m_renderImages.end())
  {
    return existing->second.get();
  }
  if (!m_readyToUpload)
  {
    return nullptr;
  }
  // A texture past this context's limit would fail to allocate; draw
  // nothing instead of keeping an empty texture.
  const int maxTextureSize = static_cast<int>(
      webglRenderer->renderContextGL()->platformFeatures().maxTextureSize);
  if (m_Width > maxTextureSize || m_Height > maxTextureSize)
  {
    return nullptr;
  }
  ScopedGLContextMakeCurrent makeCurrent(webglRenderer->contextGL());
  if (!makeCurrent.ok())
  {
    // Uploading here would hit an unbound context, retry next draw.
    return nullptr;
  }
  GLuint textureId = 0;
  glGenTextures(1, &textureId);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, textureId);
  webglRenderer->renderContextGL()->state()->bindBuffer(
      GL_PIXEL_UNPACK_BUFFER,
      0);
  if (!m_pixels.empty())
  {
    glTexImage2D(
        GL_TEXTURE_2D,
        0,
        GL_RGBA8,
        m_Width,
        m_Height,
        0,
        GL_RGBA,
        GL_UNSIGNED_BYTE,
        m_pixels.data());
  }
  else
  {
    upload_image(emscripten_webgl_get_current_context(), m_id);
  }
  glGenerateMipmap(GL_TEXTURE_2D);
  glTexParameteri(
      GL_TEXTURE_2D,
      GL_TEXTURE_MIN_FILTER,
      GL_LINEAR_MIPMAP_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  auto renderImage = make_rcp<RiveRenderImage>(
      webglRenderer->renderContextGL()
          ->adoptImageTexture(m_Width, m_Height, textureId));
  std::lock_guard<std::mutex> lock(s_imageTexturesMutex);
  webglRenderer->trackImage(this);
  return (m_renderImages[webglRenderer] = std::move(renderImage)).get();
}

PLSSynchronizedBuffer::PLSSynchronizedBuffer(
    WebGL2Renderer* webglRenderer,
    WebGL2RenderBuffer* webglBuffer)
    : m_contextGL(webglRenderer->contextGL())
    , m_webglBufferData(webglBuffer->bufferData())

{
  ScopedGLContextMakeCurrent makeCurrent(m_contextGL);
  m_renderBuffer = webglRenderer->renderContextGL()->makeRenderBuffer(
      webglBuffer->type(),
      webglBuffer->flags(),
      webglBuffer->sizeInBytes());
}

rcp<RenderImage> WebGL2Factory::decodeImage(Span<const uint8_t> encodedBytes)
{
  return make_rcp<WebGL2RenderImage>(encodedBytes);
}

rcp<RenderImage> WebGL2Factory::onMakeImageFromPixels(
    uint32_t width,
    uint32_t height,
    Span<const uint8_t> rgbaPremul)
{
  return make_rcp<WebGL2RenderImage>(width, height, rgbaPremul);
}

rcp<RenderBuffer> WebGL2Factory::makeRenderBuffer(
    RenderBufferType type,
    RenderBufferFlags flags,
    size_t sizeInBytes)
{
  return make_rcp<WebGL2RenderBuffer>(type, flags, sizeInBytes);
}

void WebGL2Factory::onWebGL2BufferDeleted(WebGL2RenderBuffer* webglRenderBuffer)
{
  for (WebGL2Renderer* renderer : m_renderers)
  {
    renderer->onWebGL2BufferDeleted(webglRenderBuffer->uniqueID());
  }
}

// JS Hooks.
Factory* riveFactory() { return WebGL2Factory::Instance(); }

WasmPtr decodeImage(WasmPtr factoryPtr, emscripten::val byteArray)
{
  std::vector<unsigned char> vector;

  const auto l = byteArray["byteLength"].as<unsigned>();
  vector.resize(l);

  emscripten::val memoryView{emscripten::typed_memory_view(l, vector.data())};
  memoryView.call<void>("set", byteArray);

  auto actualFactory = factoryPtr == 0 ? riveFactory() : (Factory*)factoryPtr;
  rcp rcpImage = actualFactory->decodeImage(vector);
  // NOTE: ref so the image does not get disposed after the scope of this
  // function.
  rcpImage->ref();
  return (WasmPtr)rcpImage.get();
}

// Premultiplies straight RGBA, which Flutter web returns for some images
// whatever format is asked for. 0 when the size is wrong.
WasmPtr makeImageFromPixels(
    WasmPtr factoryPtr,
    uint32_t width,
    uint32_t height,
    emscripten::val rgba,
    bool straight)
{
  std::vector<uint8_t> pixels;
  const auto l = rgba["byteLength"].as<unsigned>();
  pixels.resize(l);
  emscripten::val memoryView{emscripten::typed_memory_view(l, pixels.data())};
  memoryView.call<void>("set", rgba);
  for (size_t i = 0; straight && i + 3 < pixels.size(); i += 4)
  {
    const uint32_t a = pixels[i + 3];
    for (size_t c = i; c < i + 3; ++c)
    {
      pixels[c] = static_cast<uint8_t>((pixels[c] * a + 127) / 255);
    }
  }

  auto factory = factoryPtr == 0 ? riveFactory() : (Factory*)factoryPtr;
  return (WasmPtr)factory->makeImageFromPixels(width, height, pixels).release();
}

WasmPtr makeRenderer(int width, int height)
{
  if (auto renderContext = RenderContextGLImpl::MakeContext())
  {
    auto ptr = new WebGL2Renderer(std::move(renderContext), width, height);
    return (WasmPtr)ptr;
  }
  return 0;
}

#if defined(RIVE_CANVAS) && defined(RIVE_ORE) &&                               \
    defined(__EMSCRIPTEN_PTHREADS__)
// Session to GL context, so teardown can make the owning context current.
// Touched only on the worker.
static std::map<void*, EMSCRIPTEN_WEBGL_CONTEXT_HANDLE> s_workerSessionGL;

// Renderer to bound session. The page binds worker renderers, so only the
// page touches this.
static std::map<WebGL2Renderer*, void*> s_pageRendererSession;

static void workerWipeDetachedRenderer(WebGL2Renderer* renderer);

// On the page. The worker only learns which context frees the session.
static void bindWorkerRenderer(
    WebGL2Renderer* renderer,
    rive::cmd::DeferredSession* session)
{
  renderer->useDeferredSession(session);
  if (session == nullptr)
  {
    s_pageRendererSession.erase(renderer);
  }
  else
  {
    s_pageRendererSession[renderer] = (void*)session;
  }
  rive::cmd::WebReplayWorker::Instance().post([renderer, session] {
    if (session != nullptr)
    {
      s_workerSessionGL[(void*)session] = renderer->contextGL();
    }
    else
    {
      workerWipeDetachedRenderer(renderer);
    }
  });
}

void rive_native::deferredWorkerSessionDetach(void* sessionPtr)
{
  std::vector<WebGL2Renderer*> bound;
  for (const auto& entry : s_pageRendererSession)
  {
    if (entry.second == sessionPtr)
    {
      bound.push_back(entry.first);
    }
  }
  for (WebGL2Renderer* renderer : bound)
  {
    bindWorkerRenderer(renderer, nullptr);
  }
}

// Detached renderers park in the reuse pool holding their last frame
// (preserveDrawingBuffer); wipe it, ungated by replay-left scissor/mask, and
// free the image textures the next session probably does not draw.
static void workerWipeDetachedRenderer(WebGL2Renderer* renderer)
{
  renderer->releaseImages();
  ScopedGLContextMakeCurrent makeCurrent(renderer->contextGL());
  if (makeCurrent.ok() && !renderer->workerContextLost())
  {
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glDisable(GL_SCISSOR_TEST);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    glClearColor(0, 0, 0, 0);
    glClear(GL_COLOR_BUFFER_BIT);
    renderer->renderContextGL()->invalidateGLState();
  }
}

// Runs on the replay worker. Resident resources are GL objects, so their
// context must be current for the deletes.
void rive_native::deferredWorkerSessionTeardown(
    void* sessionPtr,
    rive_native::DeferredConsumer* consumer)
{
  auto it = s_workerSessionGL.find(sessionPtr);
  if (it != s_workerSessionGL.end())
  {
    ScopedGLContextMakeCurrent makeCurrent(it->second);
    delete consumer;
    delete static_cast<rive::cmd::DeferredSession*>(sessionPtr);
    s_workerSessionGL.erase(it);
    return;
  }
  delete consumer;
  delete static_cast<rive::cmd::DeferredSession*>(sessionPtr);
}

static void workerContextLostEvent(WasmPtr rendererPtr)
{
  ((WebGL2Renderer*)rendererPtr)->markWorkerContextLost();
}

// On the worker. The canvas keeps the listener so that retiring the renderer
// can take it off again before the renderer is deleted.
static void listenForWorkerContextLoss(
    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE ctx,
    WebGL2Renderer* renderer)
{
  // clang-format off
  EM_ASM({
      var context = GL.contexts[$0];
      var canvas = context && context.GLctx.canvas;
      if (canvas && canvas.addEventListener) {
          var fn = $1;
          var renderer = $2;
          canvas._riveContextLost = function() { wasmTable.get(fn)(renderer); };
          canvas.addEventListener("webglcontextlost", canvas._riveContextLost);
      }
  }, (int)ctx, (int)(uintptr_t)&workerContextLostEvent, (int)(uintptr_t)renderer);
  // clang-format on
}

static void stopListeningForWorkerContextLoss(
    EMSCRIPTEN_WEBGL_CONTEXT_HANDLE ctx)
{
  // clang-format off
  EM_ASM({
      var context = GL.contexts[$0];
      var canvas = context && context.GLctx.canvas;
      if (canvas && canvas._riveContextLost) {
          canvas.removeEventListener("webglcontextlost", canvas._riveContextLost);
          canvas._riveContextLost = null;
      }
  }, (int)ctx);
  // clang-format on
}

// Runs on the replay worker in the same task that registered the canvas.
// Fills slot with the renderer pointer, or the failure sentinel so the
// producer can tell a dead renderer from one still being created. A canvas
// that can inkbleed gets the depth and stencil inkbleed draws with.
EXPORT void riveDeferredWorkerCreateRenderer(
    const char* canvasSelector,
    int width,
    int height,
    WasmPtr slotPtr,
    int canInkbleed)
{
  auto* slot = (std::atomic<uint32_t>*)slotPtr;
  WebGL2Renderer* renderer = nullptr;
  EmscriptenWebGLContextAttributes attrs;
  emscripten_webgl_init_context_attributes(&attrs);
  attrs.majorVersion = 2;
  attrs.minorVersion = 0;
  attrs.alpha = true;
  attrs.depth = canInkbleed != 0;
  attrs.stencil = canInkbleed != 0;
  attrs.antialias = false;
  attrs.premultipliedAlpha = true;
  attrs.preserveDrawingBuffer = true;
  // emscripten_webgl_commit_frame no longer presents in modern browsers, so
  // rely on implicit swap.
  attrs.explicitSwapControl = false;
  auto ctx = emscripten_webgl_create_context(canvasSelector, &attrs);
  if (ctx > 0)
  {
    emscripten_webgl_make_context_current(ctx);
    if (auto rc = RenderContextGLImpl::MakeContext())
    {
      renderer = new WebGL2Renderer(std::move(rc), width, height);
      renderer->markWorkerMode(canvasSelector);
      listenForWorkerContextLoss(ctx, renderer);
    }
  }
  if (renderer == nullptr)
  {
    fprintf(
        stderr,
        "rive_native: worker renderer creation FAILED for %s\n",
        canvasSelector);
  }
  // This release store publishes the renderer and its replay caps: the page
  // binds a session to it only after it acquires a non zero pointer from
  // this slot, so those fields never need their own synchronization.
  slot->store(
      renderer != nullptr ? (uint32_t)(uintptr_t)renderer : 0xffffffffu,
      std::memory_order_release);
}

// On the page, so only the recording thread touches the session. A
// transferred canvas can never transfer again, so a re-attach reuses the
// renderer and its GL context.
EXPORT void riveDeferredWorkerRendererUseSession(
    WasmPtr rendererPtr,
    WasmPtr sessionPtr)
{
  bindWorkerRenderer(
      (WebGL2Renderer*)rendererPtr,
      (rive::cmd::DeferredSession*)sessionPtr);
}

// Retires a worker renderer for good, which is the only place its GL context
// can be given back: the renderer outlives any one session, so session
// teardown must not destroy it, and the main thread cannot destroy a context
// that lives here.
//
// Posted, never awaited. Both the per session replay jobs and the session
// teardown go through the same serial WebReplayWorker queue, so this lands
// after everything already recorded against the renderer, and the main thread
// never waits on a worker job that could proxy back to it.
EXPORT void riveDeleteDeferredWorkerRenderer(WasmPtr rendererPtr)
{
  auto* renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  // The session outlives the renderer, so it lets go on the page first.
  renderer->unbindDeferredSession();
  s_pageRendererSession.erase(renderer);
  rive::cmd::WebReplayWorker::Instance().post([renderer] {
    auto ctx = renderer->contextGL();
    stopListeningForWorkerContextLoss(ctx);
    // ~WebGL2Renderer makes ctx current for its own GL deletes and
    // restores the previous context on the way out.
    delete renderer;
    for (auto it = s_workerSessionGL.begin(); it != s_workerSessionGL.end();)
    {
      if (it->second == ctx)
      {
        it = s_workerSessionGL.erase(it);
      }
      else
      {
        ++it;
      }
    }
    emscripten_webgl_destroy_context(ctx);
  });
}

// The screen recorder is valid before the worker renderer is ready.
EXPORT WasmPtr riveDeferredSessionScreenRenderer(WasmPtr sessionPtr)
{
  auto* session = (rive::cmd::DeferredSession*)sessionPtr;
  return (WasmPtr)(rive::Renderer*)session->screenRenderer();
}

// The canvas and render target are GL affine, so the worker resizes them.
EXPORT void resizeDeferredRendererOnWorker(
    WasmPtr rendererPtr,
    int width,
    int height)
{
  ((WebGL2Renderer*)rendererPtr)->resizeWithNextFrame(width, height);
}

// On the page. Whether the worker has found this renderer's context lost,
// which it learns from the browser's event or at the first replay after it.
EXPORT int riveDeferredWorkerRendererContextLost(WasmPtr rendererPtr)
{
  auto* renderer = (WebGL2Renderer*)rendererPtr;
  return renderer != nullptr && renderer->workerContextLostSeen() ? 1 : 0;
}

// Test hook: loses the worker renderer's context the way the browser does
// when it evicts one. Rides the worker queue, so it lands in order with the
// frames around it.
EXPORT void riveDebugLoseDeferredWorkerContext(WasmPtr rendererPtr)
{
  auto* renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  rive::cmd::WebReplayWorker::Instance().post([renderer] {
    // clang-format off
    EM_ASM({
        var context = GL.contexts[$0];
        var lose = context && context.GLctx.getExtension("WEBGL_lose_context");
        if (lose) {
            lose.loseContext();
        }
    }, (int)renderer->contextGL());
    // clang-format on
  });
}
#endif

EXPORT WasmPtr rendererContext() { return (WasmPtr)WebGL2Factory::Instance(); }

// Extract the gpu::RenderContext* from a WebGL2Renderer*.
EXPORT WasmPtr rendererGetGPURenderContext(WasmPtr rendererPtr)
{
  auto* renderer = (WebGL2Renderer*)rendererPtr;
  if (!renderer)
    return 0;
  return (WasmPtr)renderer->gpuRenderContext();
}

// Extract the ore::Context* from a WebGL2Renderer*.
// The renderer owns the ore::Context — created in the same GL context.
EXPORT WasmPtr rendererGetOreContext(WasmPtr rendererPtr)
{
  auto* renderer = (WebGL2Renderer*)rendererPtr;
  if (!renderer)
    return 0;
  return (WasmPtr)renderer->oreContext();
}

// Tell PLS that external code (ore) may have modified GL state.
// Must be called after any ore GL operations so PLS re-binds its
// internal textures, buffers, and VAOs on the next flush.
EXPORT void riveInvalidateGLState(WasmPtr renderContextPtr)
{
  auto* ctx = (gpu::RenderContext*)renderContextPtr;
  if (ctx)
  {
    ctx->static_impl_cast<gpu::RenderContextGLImpl>()->invalidateGLState();
  }
}

void deleteRenderer(WasmPtr rendererPtr)
{
  delete (WebGL2Renderer*)rendererPtr;
}

void clearRenderer(WasmPtr rendererPtr, uint32_t color)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  if (renderer->deferredSession() != nullptr)
  {
    // No GPU work in deferred mode, stash the clear for replay.
    renderer->deferredClear(true, (ColorInt)color);
    return;
  }
  if (renderer->workerMode())
  {
    // Its GL context belongs to the replay worker, so a detached session
    // must not fall back to rendering here.
    return;
  }
#endif
  renderer->clear((ColorInt)color);
}

void flushRenderer(WasmPtr rendererPtr)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  if (renderer->deferredSession() != nullptr)
  {
    renderer->deferredFlush();
    return;
  }
  if (renderer->workerMode())
  {
    static bool warned = false;
    if (!warned)
    {
      warned = true;
      fprintf(
          stderr,
          "rive_native: flush of a worker renderer with no deferred "
          "session, dropping the frame\n");
    }
    return;
  }
#endif
  renderer->flush();
}

// Frames opened after this ask for inkbleed (shrinkbleed). A canvas that
// can't draw it (MSAA, or made without depth and stencil) ignores it.
void rendererSetInkbleed(WasmPtr rendererPtr, bool enabled)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer != nullptr)
  {
    renderer->setInkbleed(enabled);
  }
}

// Returns the session recorder when deferred, else this renderer. The result
// is a rive::Renderer* and must only go to the generic renderer ops.
WasmPtr rendererDrawRenderer(WasmPtr rendererPtr)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return 0;
  }
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  if (auto* screen = renderer->deferredScreenRenderer())
  {
    return (WasmPtr)screen;
  }
#endif
  return (WasmPtr)(rive::Renderer*)renderer;
}

void rendererUseDeferredSession(WasmPtr rendererPtr, WasmPtr sessionPtr)
{
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  renderer->useDeferredSession((rive::cmd::DeferredSession*)sessionPtr);
#endif
}

void rendererReleaseImages(WasmPtr rendererPtr)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  renderer->releaseImages();
}

void resizeRenderer(WasmPtr rendererPtr, int width, int height)
{
  auto renderer = (WebGL2Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
#if defined(RIVE_CANVAS) && defined(RIVE_ORE)
  if (renderer->workerMode())
  {
    // Only the worker may touch its render target,
    // resizeDeferredRendererOnWorker is the way in.
    return;
  }
#endif
  renderer->resize(width, height);
}

void saveRenderer(WasmPtr rendererPtr)
{
  // The pointer may be the WebGL2Renderer or a deferred screen recorder.
  auto renderer = (rive::Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  renderer->save();
}

void restoreRenderer(WasmPtr rendererPtr)
{
  auto renderer = (rive::Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  renderer->restore();
}

void transformRenderer(
    WasmPtr rendererPtr,
    float xx,
    float xy,
    float yx,
    float yy,
    float tx,
    float ty)
{
  auto renderer = (rive::Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  rive::Mat2D matrix(xx, xy, yx, yy, tx, ty);
  renderer->transform(matrix);
}

void modulateOpacityRenderer(WasmPtr rendererPtr, float opacity)
{
  auto renderer = (rive::Renderer*)rendererPtr;
  if (renderer == nullptr)
  {
    return;
  }
  renderer->modulateOpacity(opacity);
}

EMSCRIPTEN_BINDINGS(Rive)
{
  function("decodeImage", &decodeImage);
  function("makeImageFromPixels", &makeImageFromPixels);
  function("makeRenderer", &makeRenderer);
  function("deleteRenderer", &deleteRenderer);
  function("clearRenderer", &clearRenderer);
  function("flushRenderer", &flushRenderer);
  function("rendererSetInkbleed", &rendererSetInkbleed);
  function("rendererUseDeferredSession", &rendererUseDeferredSession);
  function("rendererReleaseImages", &rendererReleaseImages);
  function("rendererDrawRenderer", &rendererDrawRenderer);
  function("resizeRenderer", &resizeRenderer);
  function("saveRenderer", &saveRenderer);
  function("restoreRenderer", &restoreRenderer);
  function("transformRenderer", &transformRenderer);
  function("modulateOpacityRenderer", &modulateOpacityRenderer);
}
