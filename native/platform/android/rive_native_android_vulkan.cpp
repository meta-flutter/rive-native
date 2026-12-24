// Vulkan render side of the Android hardware buffer present; see
// rive_native_android_vulkan.hpp.
//
// No swapchain and no window surface: a texture's slots are the
// AHardwareBuffers the Kotlin side dequeued, imported with
// VK_ANDROID_external_memory_android_hardware_buffer. After each frame the
// slot is released to VK_QUEUE_FAMILY_FOREIGN_EXT so Flutter (another
// device or GL context) reads resolved memory, and the submission signals a
// semaphore exported as a sync fd for the push thread.

#ifdef RIVE_VULKAN

#include "rive_native_android_vulkan.hpp"

#include <android/hardware_buffer.h>
#include <dlfcn.h>
#include <unistd.h>
#include <android/log.h>
#include <vulkan/vulkan.h>
#include <vulkan/vulkan_android.h>

#include <algorithm>
#include <deque>
#include <iterator>
#include <vector>
#include <limits>

#include "rive/renderer/render_context.hpp"
#include "rive/renderer/vulkan/render_context_vulkan_impl.hpp"
#include "rive/renderer/vulkan/render_target_vulkan.hpp"
#include "rive_vk_bootstrap/vulkan_device.hpp"
#include "rive_vk_bootstrap/vulkan_instance.hpp"

#define LOG_TAG "RiveNative"
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)

namespace rive_native_android
{
namespace
{
using rive::gpu::vkutil::ImageAccess;

// What the render target needs from a slot image: color output, and input
// attachment or transfers for blend modes. An AHardwareBuffer allows input
// attachments when it has GPU_SAMPLED_IMAGE, and transfers always.
constexpr VkImageUsageFlags kSlotUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT |
                                         VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT |
                                         VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                                         VK_IMAGE_USAGE_TRANSFER_DST_BIT;
// The Kotlin side allocates RGBA_8888 buffers.
constexpr VkFormat kSlotFormat = VK_FORMAT_R8G8B8A8_UNORM;
// Slots are handed to Flutter's side in this layout and taken back from it.
constexpr VkImageLayout kForeignLayout = VK_IMAGE_LAYOUT_GENERAL;

const char* kDeviceExtensions[] = {
    VK_ANDROID_EXTERNAL_MEMORY_ANDROID_HARDWARE_BUFFER_EXTENSION_NAME,
    VK_EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME,
    VK_KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
};

#define RIVE_VK_HWBUF_DEVICE_COMMANDS(F)                                       \
  F(vkGetDeviceQueue)                                                          \
  F(vkCreateCommandPool)                                                       \
  F(vkAllocateCommandBuffers)                                                  \
  F(vkFreeCommandBuffers)                                                      \
  F(vkResetCommandBuffer)                                                      \
  F(vkBeginCommandBuffer)                                                      \
  F(vkEndCommandBuffer)                                                        \
  F(vkCreateFence)                                                             \
  F(vkDestroyFence)                                                            \
  F(vkResetFences)                                                             \
  F(vkGetFenceStatus)                                                          \
  F(vkWaitForFences)                                                           \
  F(vkCreateSemaphore)                                                         \
  F(vkDestroySemaphore)                                                        \
  F(vkQueueSubmit)                                                             \
  F(vkGetSemaphoreFdKHR)                                                       \
  F(vkCmdCopyImage)                                                            \
  F(vkCreateImage)                                                             \
  F(vkDestroyImage)                                                            \
  F(vkCreateImageView)                                                         \
  F(vkDestroyImageView)                                                        \
  F(vkAllocateMemory)                                                          \
  F(vkFreeMemory)                                                              \
  F(vkBindImageMemory)                                                         \
  F(vkGetAndroidHardwareBufferPropertiesANDROID)

// An imported slot buffer.
struct SlotImage
{
  VkImage image = VK_NULL_HANDLE;
  VkDeviceMemory memory = VK_NULL_HANDLE;
  VkImageView view = VK_NULL_HANDLE;
  // Last access on our queue; meaningless while released.
  ImageAccess access;
  // Released to the foreign queue family, in kForeignLayout, after its
  // last frame.
  bool released = false;
};

// Process-wide instance, device, render context, and the submissions every
// texture's frames go through. Created once and kept for the process, like
// the GL context.
class VulkanBackend
{
public:
  static VulkanBackend* get()
  {
    static VulkanBackend* backend = [] {
      auto* b = new VulkanBackend();
      if (!b->initialize())
      {
        delete b;
        return static_cast<VulkanBackend*>(nullptr);
      }
      return b;
    }();
    return backend;
  }

  rive::gpu::RenderContext* renderContext() const
  {
    return m_renderContext.get();
  }

  rive::gpu::RenderContextVulkanImpl* impl() const
  {
    return m_renderContext
        ->static_impl_cast<rive::gpu::RenderContextVulkanImpl>();
  }

  VkDevice device() const { return m_device->vkDevice(); }
  uint32_t queueFamily() const { return m_device->graphicsQueueFamilyIndex(); }

#define DECLARE(name) PFN_##name name = nullptr;
  RIVE_VK_HWBUF_DEVICE_COMMANDS(DECLARE)
#undef DECLARE

  // One frame's command buffer, and the fence and exportable semaphore its
  // submission signals. Reused once the fence has signaled, so the ring
  // grows to the number of frames in flight across all textures and the
  // render thread never waits for the GPU to get one.
  struct Submission
  {
    VkCommandBuffer commandBuffer = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    VkSemaphore semaphore = VK_NULL_HANDLE;
    uint64_t frameNumber = 0;
    bool inUse = false;
  };

  Submission* beginSubmission()
  {
    retireCompleted();
    if (m_stopped)
    {
      return nullptr;
    }
    Submission* submission = nullptr;
    for (auto& s : m_submissions)
    {
      if (!s.inUse)
      {
        submission = &s;
        break;
      }
    }
    if (submission == nullptr)
    {
      submission = makeSubmission();
      if (submission == nullptr)
      {
        return nullptr;
      }
    }
    VkCommandBufferBeginInfo beginInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    // The pool resets command buffers on begin.
    if (vkBeginCommandBuffer(submission->commandBuffer, &beginInfo) !=
        VK_SUCCESS)
    {
      LOGE("Rive Vulkan: could not begin a command buffer");
      return nullptr;
    }
    submission->inUse = true;
    return submission;
  }

  // A begun submission that will not be submitted. Its command buffer may
  // still be recording, which a later begin must not see.
  void abandonSubmission(Submission* submission)
  {
    vkResetCommandBuffer(submission->commandBuffer, 0);
    submission->inUse = false;
  }

  // The frame number a flush recorded now belongs to, and the one up to
  // which every frame's GPU work has completed. Rive's resource recycling
  // needs both across every texture sharing the context.
  uint64_t nextFrameNumber() { return ++m_frameNumber; }
  uint64_t safeFrameNumber() const
  {
    return m_inFlight.empty() ? m_frameNumber
                              : m_inFlight.front()->frameNumber - 1;
  }

  // Returns the frame's sync fd, -1 if the frame completed without one, or
  // kVulkanSubmitFailed.
  int submit(Submission* submission, uint64_t frameNumber)
  {
    if (vkEndCommandBuffer(submission->commandBuffer) != VK_SUCCESS ||
        vkResetFences(device(), 1, &submission->fence) != VK_SUCCESS)
    {
      LOGE("Rive Vulkan: could not end a command buffer");
      // The recording already consumed pending uploads and advanced
      // the renderer's layout tracking: nothing after it can be right.
      m_stopped = true;
      abandonSubmission(submission);
      return kVulkanSubmitFailed;
    }
    VkSubmitInfo submitInfo = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &submission->commandBuffer,
        .signalSemaphoreCount = 1,
        .pSignalSemaphores = &submission->semaphore,
    };
    VkResult result = vkQueueSubmit(m_queue, 1, &submitInfo, submission->fence);
    if (result != VK_SUCCESS)
    {
      LOGE("Rive Vulkan: vkQueueSubmit failed (%d)", result);
      // As above: the renderer's state already counts this work as
      // recorded, so stop rather than resume out of step with it.
      m_stopped = true;
      abandonSubmission(submission);
      return kVulkanSubmitFailed;
    }
    submission->frameNumber = frameNumber;
    m_inFlight.push_back(submission);
    // Exporting takes the pending signal out of the semaphore, which is
    // then free for this submission's next use.
    VkSemaphoreGetFdInfoKHR fdInfo = {
        .sType = VK_STRUCTURE_TYPE_SEMAPHORE_GET_FD_INFO_KHR,
        .semaphore = submission->semaphore,
        .handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
    };
    int fd = -1;
    if (vkGetSemaphoreFdKHR(device(), &fdInfo, &fd) != VK_SUCCESS)
    {
      // No fd to wait on, so finish the work here instead, the way GL
      // falls back to glFinish.
      const VkResult waited = vkWaitForFences(
          device(),
          1,
          &submission->fence,
          VK_TRUE,
          std::numeric_limits<uint64_t>::max());
      if (waited != VK_SUCCESS)
      {
        // Without a timeout this only fails when the device is lost
        // or out of memory. The work may still be pending, so the
        // frame is not published and its semaphore is left alone;
        // nothing is submitted after this.
        LOGE("Rive Vulkan: fence wait failed (%d)", waited);
        m_stopped = true;
        return kVulkanSubmitFailed;
      }
      // The signal was never taken out of the semaphore, and a binary
      // semaphore must not be signaled twice: replace it.
      vkDestroySemaphore(device(), submission->semaphore, nullptr);
      submission->semaphore = makeExportableSemaphore();
      if (submission->semaphore == VK_NULL_HANDLE)
      {
        // Leave the submission out of the ring for good.
        submission->inUse = true;
        m_inFlight.pop_back();
      }
    }
    // -1 is also a valid export: the work had already completed.
    return fd;
  }

  // Frees an image once every frame submitted so far has completed.
  void retire(const SlotImage& slot)
  {
    m_retired.push_back({m_frameNumber, slot});
  }

  // A texture is gone: free what it held, and let the renderer free what it
  // deferred too. Both otherwise wait for the next frame, which may never
  // come. After the last texture, wait (bounded) for the frames in flight.
  void releaseAfterTexture(bool wasLast)
  {
    std::vector<VkFence> fences;
    for (const Submission* s : m_inFlight)
    {
      fences.push_back(s->fence);
    }
    constexpr uint64_t kMaxWaitNs = 1000000000; // 1 s
    if (wasLast && !fences.empty())
    {
      vkWaitForFences(
          device(),
          static_cast<uint32_t>(fences.size()),
          fences.data(),
          VK_TRUE,
          kMaxWaitNs);
    }
    retireCompleted();
    // The current number moves on, as at every flush: with current equal to
    // safe the renderer would delete later releases at once, including ones a
    // canvas flush (which does not advance) is still recording against. Frames
    // still in flight stay unsafe and are left to a later frame.
    const uint64_t safe = safeFrameNumber();
    impl()->vulkanContext()->advanceFrameNumber(nextFrameNumber(), safe);
  }

  bool stopped() const { return m_stopped; }

  // Imports a buffer as an image the render target can draw into.
  bool import(
      AHardwareBuffer* buffer,
      uint32_t width,
      uint32_t height,
      SlotImage* out)
  {
    // The import is only valid for a buffer of the image's size whose
    // usage covers the image's: the Kotlin ring allocates exactly that,
    // but below API 33 the usage is whatever the allocator granted.
    // Resolved at runtime: the entry point is API 26 and minSdk is 21.
    using DescribeFn = void (*)(const AHardwareBuffer*, AHardwareBuffer_Desc*);
    static const auto describe = reinterpret_cast<DescribeFn>(
        dlsym(RTLD_DEFAULT, "AHardwareBuffer_describe"));
    if (describe != nullptr)
    {
      AHardwareBuffer_Desc desc = {};
      describe(buffer, &desc);
      constexpr uint64_t kNeededUsage = AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT |
                                        AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE;
      if (desc.width != width || desc.height != height ||
          (desc.usage & kNeededUsage) != kNeededUsage)
      {
        LOGE(
            "Rive Vulkan: buffer %ux%u usage 0x%llx does not fit a "
            "%ux%u render target",
            desc.width,
            desc.height,
            static_cast<unsigned long long>(desc.usage),
            width,
            height);
        return false;
      }
    }
    VkDevice device = this->device();
    VkAndroidHardwareBufferFormatPropertiesANDROID formatProperties = {
        .sType =
            VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_FORMAT_PROPERTIES_ANDROID,
    };
    VkAndroidHardwareBufferPropertiesANDROID properties = {
        .sType = VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID,
        .pNext = &formatProperties,
    };
    if (vkGetAndroidHardwareBufferPropertiesANDROID(
            device,
            buffer,
            &properties) != VK_SUCCESS ||
        formatProperties.format != kSlotFormat ||
        properties.memoryTypeBits == 0)
    {
      LOGE(
          "Rive Vulkan: unusable hardware buffer (format %d)",
          formatProperties.format);
      return false;
    }

    VkExternalMemoryImageCreateInfo externalInfo = {
        .sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
        .handleTypes =
            VK_EXTERNAL_MEMORY_HANDLE_TYPE_ANDROID_HARDWARE_BUFFER_BIT_ANDROID,
    };
    VkImageCreateInfo imageInfo = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .pNext = &externalInfo,
        .imageType = VK_IMAGE_TYPE_2D,
        .format = kSlotFormat,
        .extent = {width, height, 1},
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = kSlotUsage,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    // A failed create leaves its output undefined, so each handle is
    // kept only when its call succeeded.
    if (vkCreateImage(device, &imageInfo, nullptr, &out->image) != VK_SUCCESS)
    {
      out->image = VK_NULL_HANDLE;
      LOGE("Rive Vulkan: vkCreateImage failed");
      return false;
    }
    VkImportAndroidHardwareBufferInfoANDROID importInfo = {
        .sType = VK_STRUCTURE_TYPE_IMPORT_ANDROID_HARDWARE_BUFFER_INFO_ANDROID,
        .buffer = buffer,
    };
    VkMemoryDedicatedAllocateInfo dedicatedInfo = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
        .pNext = &importInfo,
        .image = out->image,
    };
    VkMemoryAllocateInfo allocateInfo = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .pNext = &dedicatedInfo,
        .allocationSize = properties.allocationSize,
        .memoryTypeIndex = static_cast<uint32_t>(
            __builtin_ctz(properties.memoryTypeBits)),
    };
    VkImageViewCreateInfo viewInfo = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = out->image,
        .viewType = VK_IMAGE_VIEW_TYPE_2D,
        .format = kSlotFormat,
        .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1},
    };
    VkResult result = vkAllocateMemory(
        device,
        &allocateInfo,
        nullptr,
        &out->memory);
    if (result != VK_SUCCESS)
    {
      out->memory = VK_NULL_HANDLE;
    }
    else
    {
      result = vkBindImageMemory(device, out->image, out->memory, 0);
    }
    if (result == VK_SUCCESS)
    {
      result = vkCreateImageView(device, &viewInfo, nullptr, &out->view);
      if (result != VK_SUCCESS)
      {
        out->view = VK_NULL_HANDLE;
      }
    }
    if (result != VK_SUCCESS)
    {
      LOGE("Rive Vulkan: hardware buffer import failed");
      destroy(*out);
      *out = {};
      return false;
    }
    return true;
  }

  void destroy(const SlotImage& slot)
  {
    if (slot.view != VK_NULL_HANDLE)
    {
      vkDestroyImageView(device(), slot.view, nullptr);
    }
    if (slot.image != VK_NULL_HANDLE)
    {
      vkDestroyImage(device(), slot.image, nullptr);
    }
    if (slot.memory != VK_NULL_HANDLE)
    {
      vkFreeMemory(device(), slot.memory, nullptr);
    }
  }

private:
  bool initialize()
  {
    m_instance = rive_vkb::VulkanInstance::Create({
        .appName = "Rive Flutter",
        .idealAPIVersion = VK_API_VERSION_1_3,
    });
    if (m_instance == nullptr)
    {
      LOGE("Rive Vulkan: no instance");
      return false;
    }
    m_device = rive_vkb::VulkanDevice::Create(
        *m_instance,
        {
            .headless = true,
            // The app's rendering must win the GPU over Rive's, as with
            // GL's low context priority.
            .queueGlobalPriority = VK_QUEUE_GLOBAL_PRIORITY_LOW_KHR,
            .extraExtensions = rive::make_span(
                kDeviceExtensions,
                std::size(kDeviceExtensions)),
        });
    if (m_device == nullptr)
    {
      LOGE("Rive Vulkan: no device with hardware buffer import");
      return false;
    }
#define LOAD(name)                                                             \
  name = m_device->loadDeviceFunc<PFN_##name>(#name);                          \
  if (name == nullptr)                                                         \
  {                                                                            \
    LOGE("Rive Vulkan: missing " #name);                                       \
    return false;                                                              \
  }
    RIVE_VK_HWBUF_DEVICE_COMMANDS(LOAD)
#undef LOAD
    if (!supportsSlotImages() || !supportsSyncFdExport() || !probeImport())
    {
      return false;
    }

    m_renderContext = rive::gpu::RenderContextVulkanImpl::MakeContext(
        m_instance->vkInstance(),
        m_device->vkPhysicalDevice(),
        m_device->vkDevice(),
        queueFamily(),
        m_device->vulkanFeatures(),
        m_instance->getVkGetInstanceProcAddrPtr(),
        // The Android emulator's driver crashes naming objects.
        rive::gpu::RenderContextVulkanImpl::ContextOptions{
            .enableDebugNames = false,
        });
    if (m_renderContext == nullptr)
    {
      LOGE("Rive Vulkan: no render context");
      return false;
    }

    vkGetDeviceQueue(device(), queueFamily(), 0, &m_queue);
    // Scripted canvases submit their own command buffers to this queue.
    impl()->setCanvasQueue(m_queue, queueFamily());

    VkCommandPoolCreateInfo poolInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
        .queueFamilyIndex = queueFamily(),
    };
    if (vkCreateCommandPool(device(), &poolInfo, nullptr, &m_pool) !=
        VK_SUCCESS)
    {
      LOGE("Rive Vulkan: no command pool");
      return false;
    }
    LOGI("Rive Vulkan: %s", m_device->name().c_str());
    return true;
  }

  // Whether an RGBA_8888 hardware buffer can be imported as an image the
  // render target can use.
  bool supportsSlotImages()
  {
    auto getFormatProperties = m_instance->loadInstanceFunc<
        PFN_vkGetPhysicalDeviceImageFormatProperties2>(
        "vkGetPhysicalDeviceImageFormatProperties2");
    if (getFormatProperties == nullptr)
    {
      return false;
    }
    VkPhysicalDeviceExternalImageFormatInfo externalInfo = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
        .handleType =
            VK_EXTERNAL_MEMORY_HANDLE_TYPE_ANDROID_HARDWARE_BUFFER_BIT_ANDROID,
    };
    VkPhysicalDeviceImageFormatInfo2 formatInfo = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
        .pNext = &externalInfo,
        .format = kSlotFormat,
        .type = VK_IMAGE_TYPE_2D,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = kSlotUsage,
    };
    VkExternalImageFormatProperties externalProperties = {
        .sType = VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES,
    };
    VkImageFormatProperties2 properties = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2,
        .pNext = &externalProperties,
    };
    if (getFormatProperties(
            m_device->vkPhysicalDevice(),
            &formatInfo,
            &properties) != VK_SUCCESS ||
        !(externalProperties.externalMemoryProperties.externalMemoryFeatures &
          VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT))
    {
      LOGE("Rive Vulkan: hardware buffer images unsupported");
      return false;
    }
    return true;
  }

  // Imports one real buffer, as the GL path's probe does: a driver can
  // report the format importable and still refuse the buffers the writer
  // hands out, and the backend cannot change once textures exist.
  bool probeImport()
  {
    using AllocateFn = int (*)(const AHardwareBuffer_Desc*, AHardwareBuffer**);
    using ReleaseFn = void (*)(AHardwareBuffer*);
    const auto allocate = reinterpret_cast<AllocateFn>(
        dlsym(RTLD_DEFAULT, "AHardwareBuffer_allocate"));
    const auto release = reinterpret_cast<ReleaseFn>(
        dlsym(RTLD_DEFAULT, "AHardwareBuffer_release"));
    if (allocate == nullptr || release == nullptr)
    {
      return false;
    }
    AHardwareBuffer_Desc desc = {};
    desc.width = 4;
    desc.height = 4;
    desc.layers = 1;
    desc.format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
    desc.usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE |
                 AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT;
    AHardwareBuffer* buffer = nullptr;
    if (allocate(&desc, &buffer) != 0 || buffer == nullptr)
    {
      LOGE("Rive Vulkan: probe buffer allocation failed");
      return false;
    }
    SlotImage image;
    const bool ok = import(buffer, 4, 4, &image);
    if (ok)
    {
      // Never used by the GPU, so no need to defer.
      destroy(image);
    }
    release(buffer);
    if (!ok)
    {
      LOGE("Rive Vulkan: hardware buffer probe import failed");
    }
    return ok;
  }

  bool supportsSyncFdExport()
  {
    auto getSemaphoreProperties = m_instance->loadInstanceFunc<
        PFN_vkGetPhysicalDeviceExternalSemaphoreProperties>(
        "vkGetPhysicalDeviceExternalSemaphoreProperties");
    if (getSemaphoreProperties == nullptr)
    {
      return false;
    }
    VkPhysicalDeviceExternalSemaphoreInfo info = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_SEMAPHORE_INFO,
        .handleType = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
    };
    VkExternalSemaphoreProperties properties = {
        .sType = VK_STRUCTURE_TYPE_EXTERNAL_SEMAPHORE_PROPERTIES,
    };
    getSemaphoreProperties(m_device->vkPhysicalDevice(), &info, &properties);
    if (!(properties.externalSemaphoreFeatures &
          VK_EXTERNAL_SEMAPHORE_FEATURE_EXPORTABLE_BIT))
    {
      LOGE("Rive Vulkan: sync fd semaphores unsupported");
      return false;
    }
    return true;
  }

  VkSemaphore makeExportableSemaphore()
  {
    VkExportSemaphoreCreateInfo exportInfo = {
        .sType = VK_STRUCTURE_TYPE_EXPORT_SEMAPHORE_CREATE_INFO,
        .handleTypes = VK_EXTERNAL_SEMAPHORE_HANDLE_TYPE_SYNC_FD_BIT,
    };
    VkSemaphoreCreateInfo semaphoreInfo = {
        .sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
        .pNext = &exportInfo,
    };
    VkSemaphore semaphore = VK_NULL_HANDLE;
    if (vkCreateSemaphore(device(), &semaphoreInfo, nullptr, &semaphore) !=
        VK_SUCCESS)
    {
      // The output is undefined on failure.
      return VK_NULL_HANDLE;
    }
    return semaphore;
  }

  Submission* makeSubmission()
  {
    Submission s;
    VkCommandBufferAllocateInfo allocateInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = m_pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkFenceCreateInfo fenceInfo = {
        .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
    };
    // Created in stages, freeing whatever succeeded when a later stage
    // fails: the next frame retries, so a partial failure must not leak
    // under the memory pressure that caused it.
    if (vkAllocateCommandBuffers(device(), &allocateInfo, &s.commandBuffer) !=
        VK_SUCCESS)
    {
      LOGE("Rive Vulkan: could not allocate a command buffer");
      return nullptr;
    }
    if (vkCreateFence(device(), &fenceInfo, nullptr, &s.fence) != VK_SUCCESS)
    {
      LOGE("Rive Vulkan: could not create a fence");
      vkFreeCommandBuffers(device(), m_pool, 1, &s.commandBuffer);
      return nullptr;
    }
    s.semaphore = makeExportableSemaphore();
    if (s.semaphore == VK_NULL_HANDLE)
    {
      LOGE("Rive Vulkan: could not create a semaphore");
      vkDestroyFence(device(), s.fence, nullptr);
      vkFreeCommandBuffers(device(), m_pool, 1, &s.commandBuffer);
      return nullptr;
    }
    // A deque keeps earlier submissions where textures point at them.
    m_submissions.push_back(s);
    return &m_submissions.back();
  }

  // Frees submissions and retired images whose GPU work has completed.
  // Oldest first, stopping at the first still running: one fence check per
  // call in steady state, and a later submission that finished early just
  // waits its turn.
  void retireCompleted()
  {
    while (!m_inFlight.empty())
    {
      VkResult status = vkGetFenceStatus(device(), m_inFlight.front()->fence);
      if (status == VK_ERROR_DEVICE_LOST && !m_stopped)
      {
        // Nothing completes after this, so stop submitting rather
        // than grow the ring by one submission every frame.
        LOGE("Rive Vulkan: device lost");
        m_stopped = true;
      }
      if (status != VK_SUCCESS)
      {
        break;
      }
      m_inFlight.front()->inUse = false;
      m_inFlight.pop_front();
    }
    const uint64_t safe = safeFrameNumber();
    while (!m_retired.empty() && m_retired.front().first <= safe)
    {
      destroy(m_retired.front().second);
      m_retired.pop_front();
    }
  }

  std::unique_ptr<rive_vkb::VulkanInstance> m_instance;
  std::unique_ptr<rive_vkb::VulkanDevice> m_device;
  std::unique_ptr<rive::gpu::RenderContext> m_renderContext;
  VkQueue m_queue = VK_NULL_HANDLE;
  VkCommandPool m_pool = VK_NULL_HANDLE;
  std::deque<Submission> m_submissions;
  // Submitted and not yet known complete, in submission order.
  std::deque<Submission*> m_inFlight;
  uint64_t m_frameNumber = 0;
  std::deque<std::pair<uint64_t, SlotImage>> m_retired;
  bool m_stopped = false;
};

class VulkanImageTargetImpl final : public VulkanImageTarget
{
public:
  VulkanImageTargetImpl(VulkanBackend* backend, uint32_t width, uint32_t height)
      : m_backend(backend)
      , m_width(width)
      , m_height(height)
      , m_renderTarget(
            backend->impl()
                ->makeRenderTarget(width, height, kSlotFormat, kSlotUsage))
  {}

  ~VulkanImageTargetImpl() override
  {
    if (m_submission != nullptr)
    {
      m_backend->abandonSubmission(m_submission);
    }
    // Deferred until the GPU is done: usually by the time the texture's
    // teardown calls vulkanReleaseAfterTexture, else at a later frame.
    for (int i = 0; i < kVulkanMaxSlots; i++)
    {
      free(i);
    }
  }

  bool allocate(int slot, AHardwareBuffer* buffer) override
  {
    SlotImage image;
    if (!m_backend->import(buffer, m_width, m_height, &image))
    {
      LOGE("Rive Vulkan slot %d: import failed", slot);
      return false;
    }
    m_slots[slot] = image;
    return true;
  }

  void free(int slot) override
  {
    if (m_slots[slot].image != VK_NULL_HANDLE)
    {
      m_backend->retire(m_slots[slot]);
      m_slots[slot] = {};
    }
  }

  bool allocated(int slot) const override
  {
    return m_slots[slot].image != VK_NULL_HANDLE;
  }

  bool beginFrame(int slot, bool preserve, bool* drawOverPrevious) override
  {
    if (m_renderTarget == nullptr || !allocated(slot))
    {
      return false;
    }
    // Preserve draws over the last frame. The slots that hold it belong
    // to Flutter, which never hands them back, so a texture that
    // preserves renders into an image of its own and copies each frame
    // into its slot. Once it has one, its clearing frames render there
    // too, so the image always holds the last frame.
    if (preserve && m_preserved == nullptr)
    {
      m_preserved = m_backend->impl()->vulkanContext()->makeTexture2D(
          {
              .format = kSlotFormat,
              .extent = {m_width, m_height, 1},
              .usage = kSlotUsage,
          },
          "preserved frame");
      if (m_preserved->vkImage() == VK_NULL_HANDLE)
      {
        LOGE("Rive Vulkan: no memory for a preserved frame");
        m_preserved = nullptr;
        return false;
      }
      m_preservedHasFrame = false;
    }
    if (!openSubmission())
    {
      return false;
    }
    VkCommandBuffer commandBuffer = m_submission->commandBuffer;
    acquire(commandBuffer, slot);
    m_slot = slot;
    m_renderingPreserved = m_preserved != nullptr;
    if (!m_renderingPreserved)
    {
      *drawOverPrevious = false;
      m_renderTarget->setTargetImageView(
          m_slots[slot].view,
          m_slots[slot].image,
          m_slots[slot].access);
      return true;
    }
    *drawOverPrevious = preserve && m_preservedHasFrame;
    m_renderTarget->setTargetImageView(
        m_preserved->vkImageView(),
        m_preserved->vkImage(),
        m_preserved->lastAccess());
    return true;
  }

  int endFrame(rive::gpu::RenderContext* renderContext) override
  {
    if (m_submission == nullptr)
    {
      return kVulkanSubmitFailed;
    }
    VkCommandBuffer commandBuffer = m_submission->commandBuffer;
    const uint64_t frameNumber = m_frameNumber;
    renderContext->flush({
        .renderTarget = m_renderTarget.get(),
        .externalCommandBuffer = commandBuffer,
        .currentFrameNumber = frameNumber,
        .safeFrameNumber = m_safeFrameNumber,
    });
    if (m_renderingPreserved)
    {
      m_preserved->lastAccess() = m_renderTarget->targetLastAccess();
      copyPreservedToSlot(commandBuffer, m_slot);
      m_preservedHasFrame = true;
    }
    else
    {
      m_slots[m_slot].access = m_renderTarget->targetLastAccess();
    }
    release(commandBuffer, m_slot);
    Submission* submission = m_submission;
    m_submission = nullptr;
    return m_backend->submit(submission, frameNumber);
  }

  void* openFrameCommandBuffer(
      uint64_t* currentFrameNumber,
      uint64_t* safeFrameNumber) override
  {
    if (!openSubmission())
    {
      return nullptr;
    }
    *currentFrameNumber = m_frameNumber;
    *safeFrameNumber = m_safeFrameNumber;
    return m_submission->commandBuffer;
  }

  void submitDroppedFrame() override
  {
    if (m_submission == nullptr)
    {
      return;
    }
    Submission* submission = m_submission;
    m_submission = nullptr;
    const int fenceFd = m_backend->submit(submission, m_frameNumber);
    if (fenceFd >= 0)
    {
      close(fenceFd);
    }
  }

private:
  using Submission = VulkanBackend::Submission;

  // Opens this frame's submission if it is not open yet, and reserves its
  // frame numbers: Ore work recorded into it and the flush that ends it
  // belong to the same frame.
  bool openSubmission()
  {
    if (m_submission != nullptr)
    {
      return true;
    }
    m_submission = m_backend->beginSubmission();
    if (m_submission == nullptr)
    {
      return false;
    }
    // Safe first: the new frame's number is in no submission yet, so
    // asked afterwards it would count as complete.
    m_safeFrameNumber = m_backend->safeFrameNumber();
    m_frameNumber = m_backend->nextFrameNumber();
    return true;
  }

  // VulkanContext fills sType and a whole-image color range.
  void barrier(
      VkCommandBuffer commandBuffer,
      VkPipelineStageFlags srcStages,
      VkPipelineStageFlags dstStages,
      VkImageMemoryBarrier imageBarrier)
  {
    m_backend->impl()->vulkanContext()->imageMemoryBarrier(
        commandBuffer,
        srcStages,
        dstStages,
        0,
        imageBarrier);
  }

  // Takes a released slot back from the foreign queue family. A slot that
  // was never released (just imported) needs no transfer: its content is
  // undefined and its first frame clears or copies over it.
  void acquire(VkCommandBuffer commandBuffer, int slot)
  {
    SlotImage& image = m_slots[slot];
    if (!image.released)
    {
      return;
    }
    constexpr VkAccessFlags kAllAccess = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT |
                                         VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                                         VK_ACCESS_INPUT_ATTACHMENT_READ_BIT |
                                         VK_ACCESS_TRANSFER_READ_BIT |
                                         VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier(
        commandBuffer,
        VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
        VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
        {
            .dstAccessMask = kAllAccess,
            // Flutter never releases the image back, so this acquire
            // pairs with no release: it names the layout our own
            // release left the image in, with no transition.
            .oldLayout = kForeignLayout,
            .newLayout = kForeignLayout,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_FOREIGN_EXT,
            .dstQueueFamilyIndex = m_backend->queueFamily(),
            .image = image.image,
        });
    image.access = {
        .pipelineStages = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
        .accessMask = kAllAccess,
        .layout = kForeignLayout,
    };
    image.released = false;
  }

  // Hands the slot to the foreign queue family, where Flutter's GL context
  // or Vulkan device reads it, with any compression or fast clear the
  // driver kept on our side resolved.
  void release(VkCommandBuffer commandBuffer, int slot)
  {
    SlotImage& image = m_slots[slot];
    barrier(
        commandBuffer,
        VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
        VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,
        {
            .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
            .oldLayout = image.access.layout,
            .newLayout = kForeignLayout,
            .srcQueueFamilyIndex = m_backend->queueFamily(),
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_FOREIGN_EXT,
            .image = image.image,
        });
    image.released = true;
  }

  // Copies the frame just rendered into the preserved image into the
  // slot Flutter will get.
  void copyPreservedToSlot(VkCommandBuffer commandBuffer, int slot)
  {
    SlotImage& dst = m_slots[slot];
    m_preserved->barrier(
        commandBuffer,
        {
            .pipelineStages = VK_PIPELINE_STAGE_TRANSFER_BIT,
            .accessMask = VK_ACCESS_TRANSFER_READ_BIT,
            .layout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        });
    barrier(
        commandBuffer,
        dst.access.pipelineStages,
        VK_PIPELINE_STAGE_TRANSFER_BIT,
        {
            .srcAccessMask = dst.access.accessMask,
            .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
            // The copy covers the whole image.
            .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = VK_IMAGE_LAYOUT_GENERAL,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = dst.image,
        });
    VkImageCopy region = {
        .srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
        .dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
        .extent = {m_width, m_height, 1},
    };
    m_backend->vkCmdCopyImage(
        commandBuffer,
        m_preserved->vkImage(),
        VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        dst.image,
        VK_IMAGE_LAYOUT_GENERAL,
        1,
        &region);
    dst.access = {
        .pipelineStages = VK_PIPELINE_STAGE_TRANSFER_BIT,
        .accessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .layout = VK_IMAGE_LAYOUT_GENERAL,
    };
  }

  VulkanBackend* const m_backend;
  const uint32_t m_width;
  const uint32_t m_height;
  const rive::rcp<rive::gpu::RenderTargetVulkanImpl> m_renderTarget;
  SlotImage m_slots[kVulkanMaxSlots];
  Submission* m_submission = nullptr;
  uint64_t m_frameNumber = 0;
  uint64_t m_safeFrameNumber = 0;
  // Only for a texture that preserves: its frames, owned by this device.
  rive::rcp<rive::gpu::vkutil::Texture2D> m_preserved;
  bool m_preservedHasFrame = false;
  bool m_renderingPreserved = false;
  int m_slot = 0;
};
} // namespace

void vulkanReleaseAfterTexture(bool wasLast)
{
  if (VulkanBackend* backend = VulkanBackend::get())
  {
    backend->releaseAfterTexture(wasLast);
  }
}

bool vulkanStopped()
{
  VulkanBackend* backend = VulkanBackend::get();
  return backend != nullptr && backend->stopped();
}

rive::gpu::RenderContext* vulkanRenderContext()
{
  VulkanBackend* backend = VulkanBackend::get();
  return backend != nullptr ? backend->renderContext() : nullptr;
}

std::unique_ptr<VulkanImageTarget> VulkanImageTarget::Make(
    uint32_t width,
    uint32_t height)
{
  VulkanBackend* backend = VulkanBackend::get();
  if (backend == nullptr)
  {
    return nullptr;
  }
  return std::make_unique<VulkanImageTargetImpl>(backend, width, height);
}
} // namespace rive_native_android

#endif // RIVE_VULKAN
