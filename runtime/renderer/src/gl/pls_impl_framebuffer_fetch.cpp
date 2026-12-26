/*
 * Copyright 2023 Rive
 */

// Pixel local storage as extra color attachments, read back with
// EXT_shader_framebuffer_fetch.  On a tiled GPU the planes live and die in
// tile memory: they are cleared at the start and discarded at the end, so
// nothing but color goes to memory.
//
// For GPUs with neither EXT_shader_pixel_local_storage nor
// EXT_multisampled_render_to_texture, such as the Raspberry Pi 5's V3D 7.1.

#include "rive/renderer/gl/render_context_gl_impl.hpp"

#include "rive/renderer/gl/gl_utils.hpp"
#include "rive/renderer/gl/render_target_gl.hpp"
#include "shaders/constants.glsl"

#include "generated/shaders/glsl.glsl.exports.h"

#include <array>

namespace rive::gpu
{
class RenderContextGLImpl::PLSImplFramebufferFetch
    : public RenderContextGLImpl::PixelLocalStorageImpl
{
public:
  void getSupportedInterlockModes(
      const GLCapabilities& capabilities,
      PlatformFeatures* platformFeatures) const override
  {
    assert(capabilities.EXT_shader_framebuffer_fetch);
    platformFeatures->supportsRasterOrderingMode = true;
  }

  void resizeTransientPLSBacking(
      uint32_t width,
      uint32_t height,
      uint32_t planeCount) override
  {
    for (GLuint i = 1; i < PLS_PLANE_COUNT; ++i)
    {
      m_planes[i] = glutils::Texture::Zero();
    }
    if (width != 0 && height != 0 && planeCount != 0)
    {
      // The shaders declare every plane, so all are attached even when
      // planeCount says a frame needs fewer.
      constexpr static GLenum kFormats[PLS_PLANE_COUNT] =
          {0, GL_R32UI, GL_RGBA8, GL_R32UI};
      static_assert(CLIP_PLANE_IDX == 1);
      static_assert(SCRATCH_COLOR_PLANE_IDX == 2);
      static_assert(COVERAGE_PLANE_IDX == 3);
      glActiveTexture(GL_TEXTURE0);
      for (GLuint i = 1; i < PLS_PLANE_COUNT; ++i)
      {
        m_planes[i] = glutils::Texture();
        glBindTexture(GL_TEXTURE_2D, m_planes[i]);
        glTexStorage2D(GL_TEXTURE_2D, 1, kFormats[i], width, height);
      }
    }
    glBindFramebuffer(GL_FRAMEBUFFER, m_fbo);
    for (GLuint i = 1; i < PLS_PLANE_COUNT; ++i)
    {
      glFramebufferTexture2D(
          GL_FRAMEBUFFER,
          GL_COLOR_ATTACHMENT0 + i,
          GL_TEXTURE_2D,
          m_planes[i],
          0);
    }
    glDrawBuffers(PLS_PLANE_COUNT, kDrawBuffers.data());
  }

  void applyPipelineStateOverrides(
      const DrawBatch&,
      const FlushDescriptor&,
      const PlatformFeatures&,
      PipelineState* pipelineState) const override
  {
    // The planes are color attachments; the shaders do the blending.
    pipelineState->colorWriteEnabled = true;
    pipelineState->blendEquation = gpu::BlendEquation::none;
  }

  void activatePixelLocalStorage(
      RenderContextGLImpl* impl,
      const FlushDescriptor& desc) override
  {
    assert(desc.interlockMode == gpu::InterlockMode::rasterOrdering);
    assert(!desc.fixedFunctionColorOutput);
    auto renderTarget = static_cast<RenderTargetGL*>(desc.renderTarget);
    impl->state()->setPipelineState(gpu::COLOR_ONLY_PIPELINE_STATE);

    if (auto framebufferRenderTarget = lite_rtti_cast<
            FramebufferRenderTargetGL*>(renderTarget))
    {
      // An external framebuffer cannot take our attachments, so draw into its
      // offscreen texture and copy.
      framebufferRenderTarget->allocateOffscreenTargetTexture();
      if (desc.colorLoadAction == LoadAction::preserveRenderTarget)
      {
        framebufferRenderTarget->bindDestinationFramebuffer(
            GL_READ_FRAMEBUFFER);
        framebufferRenderTarget->bindTextureFramebuffer(GL_DRAW_FRAMEBUFFER);
        glutils::BlitFramebuffer(
            desc.renderTargetUpdateBounds,
            renderTarget->height(),
            renderTarget->bottomUp());
      }
    }

    glBindFramebuffer(GL_FRAMEBUFFER, m_fbo);
    glFramebufferTexture2D(
        GL_FRAMEBUFFER,
        GL_COLOR_ATTACHMENT0 + COLOR_PLANE_IDX,
        GL_TEXTURE_2D,
        renderTarget->renderTexture(),
        0);
    assert(
        glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);

    // Do not load what is about to be cleared.
    const bool preserveColor = desc.colorLoadAction ==
                               LoadAction::preserveRenderTarget;
    glInvalidateFramebuffer(
        GL_FRAMEBUFFER,
        preserveColor ? PLS_PLANE_COUNT - 1 : PLS_PLANE_COUNT,
        kDrawBuffers.data() + (preserveColor ? 1 : 0));

    if (desc.colorLoadAction == LoadAction::clear)
    {
      float clearColor4f[4];
      UnpackColorToRGBA32FPremul(desc.colorClearValue, clearColor4f);
      glClearBufferfv(GL_COLOR, COLOR_PLANE_IDX, clearColor4f);
    }
    constexpr static GLuint kZeroUint[4]{};
    constexpr static GLfloat kZeroFloat[4]{};
    const GLuint coverageClear[4]{desc.coverageClearValue};
    glClearBufferuiv(GL_COLOR, CLIP_PLANE_IDX, kZeroUint);
    glClearBufferfv(GL_COLOR, SCRATCH_COLOR_PLANE_IDX, kZeroFloat);
    glClearBufferuiv(GL_COLOR, COVERAGE_PLANE_IDX, coverageClear);
  }

  void deactivatePixelLocalStorage(
      RenderContextGLImpl* impl,
      const FlushDescriptor& desc) override
  {
    // Only color leaves tile memory.
    static_assert(COLOR_PLANE_IDX == 0);
    glInvalidateFramebuffer(
        GL_FRAMEBUFFER,
        PLS_PLANE_COUNT - 1,
        kDrawBuffers.data() + 1);

    if (auto framebufferRenderTarget = lite_rtti_cast<
            FramebufferRenderTargetGL*>(
            static_cast<RenderTargetGL*>(desc.renderTarget)))
    {
      framebufferRenderTarget->bindTextureFramebuffer(GL_READ_FRAMEBUFFER);
      framebufferRenderTarget->bindDestinationFramebuffer(GL_DRAW_FRAMEBUFFER);
      impl->state()->setPipelineState(gpu::COLOR_ONLY_PIPELINE_STATE);
      glutils::BlitFramebuffer(
          desc.renderTargetUpdateBounds,
          framebufferRenderTarget->height(),
          framebufferRenderTarget->bottomUp());
    }
  }

  void pushShaderDefines(gpu::InterlockMode, std::vector<const char*>* defines)
      const override
  {
    defines->push_back(GLSL_PLS_IMPL_FRAMEBUFFER_FETCH);
  }

private:
  constexpr static std::array<GLenum, PLS_PLANE_COUNT> kDrawBuffers = {
      GL_COLOR_ATTACHMENT0,
      GL_COLOR_ATTACHMENT1,
      GL_COLOR_ATTACHMENT2,
      GL_COLOR_ATTACHMENT3};

  glutils::Framebuffer m_fbo;
  // Index 0, color, is the render target's own texture.
  std::array<glutils::Texture, PLS_PLANE_COUNT> m_planes = {
      glutils::Texture::Zero(),
      glutils::Texture::Zero(),
      glutils::Texture::Zero(),
      glutils::Texture::Zero()};
};

std::unique_ptr<RenderContextGLImpl::PixelLocalStorageImpl>
RenderContextGLImpl::MakePLSImplFramebufferFetch()
{
  return std::make_unique<PLSImplFramebufferFetch>();
}
} // namespace rive::gpu
