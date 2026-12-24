// Vulkan render side of the Android hardware buffer present. Implemented
// only when building --with_vulkan (RIVE_VULKAN); without it the entry points
// below report Vulkan unavailable.
//
// Everything Flutter-facing (the buffer ring, slot bookkeeping, fence waits,
// pushes) is shared with the GL image mode in rive_native_android.cpp. This
// replaces only what GL does with EGLImages and EGL syncs: each slot's
// AHardwareBuffer is imported as a VkImage the Rive render target draws into,
// and each frame's completion is exported as a sync fd the push thread polls.
//
// Render thread only, like all GPU work in the plugin.

#pragma once

#include <cstdint>
#include <memory>

struct AHardwareBuffer;

namespace rive
{
namespace gpu
{
class RenderContext;
} // namespace gpu
} // namespace rive

namespace rive_native_android
{
// The process-wide Vulkan render context, created on first call. Null when
// this device cannot render into hardware buffers with Vulkan (no driver,
// missing extensions, device creation failure); the caller then uses GL.
#ifdef RIVE_VULKAN
rive::gpu::RenderContext* vulkanRenderContext();
// After a texture is destroyed: frees what the backend and the renderer
// deferred, as far as the GPU has finished with it. After the last one, waits
// (bounded) for the GPU first.
void vulkanReleaseAfterTexture(bool wasLast);
// Whether a lost device or a failed submit has ended rendering for good.
bool vulkanStopped();
#else
inline rive::gpu::RenderContext* vulkanRenderContext() { return nullptr; }
inline void vulkanReleaseAfterTexture(bool) {}
inline bool vulkanStopped() { return false; }
#endif

// Slots per texture a VulkanImageTarget holds.
constexpr int kVulkanMaxSlots = 4;

// Frame-completion fd from VulkanImageTarget::endFrame when the frame could
// not be submitted.
constexpr int kVulkanSubmitFailed = -2;

// One texture's slots as Vulkan images, and the render target drawing into
// them. Slot indices are the texture's; the buffers stay owned by the Kotlin
// side.
class VulkanImageTarget
{
public:
  static std::unique_ptr<VulkanImageTarget> Make(
      uint32_t width,
      uint32_t height);
  virtual ~VulkanImageTarget() = default;

  // Imports the slot's buffer. The import holds its own reference to it.
  virtual bool allocate(int slot, AHardwareBuffer*) = 0;
  // Frees the slot's image once the GPU has finished with it.
  virtual void free(int slot) = 0;
  virtual bool allocated(int slot) const = 0;

  // The frame's command buffer and the frame numbers its flush will use, for
  // the canvases and Ore passes the replay records into the same frame. Opens
  // it if the screen has not yet: they can replay ahead of it. Null when none
  // could be opened.
  virtual void* openFrameCommandBuffer(
      uint64_t* currentFrameNumber,
      uint64_t* safeFrameNumber) = 0;
  // After each replay. Submits canvas work whose screen frame was dropped:
  // the renderer already counts it as drawn.
  virtual void submitDroppedFrame() = 0;

  // Opens the frame's command buffer, takes the slot back from Flutter's
  // side and points the render target at the frame. With preserve the
  // frame draws over the last one: drawOverPrevious says whether there is
  // one to draw over (false means clear).
  virtual bool beginFrame(int slot, bool preserve, bool* drawOverPrevious) = 0;
  // Flushes the render context into the frame's command buffer, hands the
  // slot to Flutter's side and submits. Returns the frame's sync fd, -1
  // when the work has already completed, or kVulkanSubmitFailed.
  virtual int endFrame(rive::gpu::RenderContext*) = 0;
};

#ifndef RIVE_VULKAN
inline std::unique_ptr<VulkanImageTarget> VulkanImageTarget::Make(
    uint32_t,
    uint32_t)
{
  return nullptr;
}
#endif
} // namespace rive_native_android
