#import <Cocoa/Cocoa.h>

#include "rive_native/external.hpp"
#include <atomic>
#include <mutex>

// A host that stops reading the movement can no longer unlock either.
static const NSTimeInterval kUnheardSeconds = 1.0;

static std::mutex s_movementMutex;
static float s_movement[2] = {0.0f, 0.0f};
static NSTimeInterval s_lastTaken = 0.0;
static std::atomic<bool> s_wanted{false};
static id s_monitor = nil;

static void applyPointerLock(bool locked)
{
  if (locked == (s_monitor != nil))
  {
    return;
  }
  locked ? [NSCursor hide] : [NSCursor unhide];
  CGAssociateMouseAndMouseCursorPosition(!locked);
  if (!locked)
  {
    [NSEvent removeMonitor:s_monitor];
    s_monitor = nil;
    return;
  }
  {
    std::lock_guard<std::mutex> guard(s_movementMutex);
    s_movement[0] = s_movement[1] = 0.0f;
    s_lastTaken = NSProcessInfo.processInfo.systemUptime;
  }
  // A frozen cursor reports no position change, so Flutter hears no moves.
  s_monitor = [NSEvent
      addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved |
                                           NSEventMaskLeftMouseDragged |
                                           NSEventMaskRightMouseDragged |
                                           NSEventMaskOtherMouseDragged
                                   handler:^NSEvent*(NSEvent* event) {
                                     std::lock_guard<std::mutex> guard(
                                         s_movementMutex);
                                     if (NSProcessInfo.processInfo
                                                 .systemUptime -
                                             s_lastTaken >
                                         kUnheardSeconds)
                                     {
                                       s_wanted = false;
                                       dispatch_async(
                                           dispatch_get_main_queue(), ^{
                                             applyPointerLock(false);
                                           });
                                       return event;
                                     }
                                     s_movement[0] += (float)event.deltaX;
                                     s_movement[1] += (float)event.deltaY;
                                     return event;
                                   }];
}

EXPORT void rivePointerLock(bool locked)
{
  s_wanted = locked;
  if ([NSThread isMainThread])
  {
    applyPointerLock(locked);
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    applyPointerLock(locked);
  });
}

// False once the lock is gone, as after nothing took the movement for a while.
EXPORT bool rivePointerLockTakeMovement(float* out)
{
  std::lock_guard<std::mutex> guard(s_movementMutex);
  out[0] = s_movement[0];
  out[1] = s_movement[1];
  s_movement[0] = s_movement[1] = 0.0f;
  s_lastTaken = NSProcessInfo.processInfo.systemUptime;
  return s_wanted;
}
