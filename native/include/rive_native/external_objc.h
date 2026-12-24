#ifndef _SBS_EXTERNAL_OBJC_H_
#define _SBS_EXTERNAL_OBJC_H_

#include <cstdint>
#import <Metal/Metal.h>

// Called before each flush command buffer commits. The plugin registers it,
// because the runtime ships in its own framework and cannot link the plugin.
typedef void (*RivePreCommitCallback)(
    id<MTLCommandBuffer> commandBuffer,
    void* nativeRenderTexture,
    void* renderer,
    void* textureRegistry);

extern "C" void riveSetPreCommitCallback(RivePreCommitCallback callback);

#endif
