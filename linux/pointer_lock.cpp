#include "pointer_lock.h"

#include "include/rive_native/rive_native_plugin.h"

#include <atomic>
#include <mutex>

#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef RIVE_POINTER_LOCK_WAYLAND
#include <gdk/gdkwayland.h>
#include <cstring>
#include "wayland/pointer-constraints-unstable-v1-client-protocol.h"
#include "wayland/relative-pointer-unstable-v1-client-protocol.h"
#endif

// A host that stops reading the movement can no longer unlock either.
static const gint64 kUnheardMicroseconds = G_USEC_PER_SEC;
// X has no relative mode, so the held pointer is read this often.
static const guint kX11PollMilliseconds = 4;
static const guint kWatchdogMilliseconds = 250;

static std::mutex s_movementMutex;
static float s_movement[2] = {0.0f, 0.0f};
static gint64 s_lastTaken = 0;
static std::atomic<bool> s_wanted{false};

// Everything below belongs to the GTK thread.
static GtkWidget* s_view = nullptr;
static GdkSeat* s_seat = nullptr;
static guint s_timer = 0;
static bool s_grabbed = false;
static bool s_x11 = false;
// Root coordinates: where the pointer froze and where it is held.
static int s_frozen[2] = {0, 0};
static int s_hold[2] = {0, 0};

static void applyPointerLock(bool locked);

static void losePointerLock()
{
  s_wanted = false;
  applyPointerLock(false);
}

static void addMovement(float dx, float dy)
{
  std::lock_guard<std::mutex> guard(s_movementMutex);
  s_movement[0] += dx;
  s_movement[1] += dy;
}

static gboolean onGrabBroken(GtkWidget*, GdkEvent*, gpointer)
{
  s_grabbed = false;
  losePointerLock();
  return FALSE;
}

// The grab's cursor hides the pointer whatever cursor Flutter sets meanwhile.
static bool grabHidden(GdkWindow* window)
{
  GdkCursor* blank = gdk_cursor_new_for_display(
      gdk_window_get_display(window),
      GDK_BLANK_CURSOR);
  s_grabbed = gdk_seat_grab(
                  s_seat,
                  window,
                  GDK_SEAT_CAPABILITY_ALL_POINTING,
                  TRUE,
                  blank,
                  nullptr,
                  nullptr,
                  nullptr) == GDK_GRAB_SUCCESS;
  g_object_unref(blank);
  return s_grabbed;
}

#ifdef RIVE_POINTER_LOCK_WAYLAND
static zwp_pointer_constraints_v1* s_constraints = nullptr;
static zwp_relative_pointer_manager_v1* s_relativeManager = nullptr;
static zwp_locked_pointer_v1* s_lockedPointer = nullptr;
static zwp_relative_pointer_v1* s_relativePointer = nullptr;

static void onGlobal(
    void*,
    wl_registry* registry,
    uint32_t name,
    const char* interface,
    uint32_t)
{
  if (strcmp(interface, zwp_pointer_constraints_v1_interface.name) == 0)
  {
    s_constraints = static_cast<zwp_pointer_constraints_v1*>(wl_registry_bind(
        registry,
        name,
        &zwp_pointer_constraints_v1_interface,
        1));
  }
  else if (
      strcmp(interface, zwp_relative_pointer_manager_v1_interface.name) == 0)
  {
    s_relativeManager = static_cast<zwp_relative_pointer_manager_v1*>(
        wl_registry_bind(
            registry,
            name,
            &zwp_relative_pointer_manager_v1_interface,
            1));
  }
}
static void onGlobalRemove(void*, wl_registry*, uint32_t) {}
static const wl_registry_listener kRegistryListener = {
    onGlobal,
    onGlobalRemove};

// The compositor grants the lock some time after the ask, if at all, and the
// cursor stays in sight until it does.
static void onLocked(void*, zwp_locked_pointer_v1*)
{
  if (s_view == nullptr ||
      !grabHidden(gtk_widget_get_window(gtk_widget_get_toplevel(s_view))))
  {
    losePointerLock();
  }
}
static void onUnlocked(void*, zwp_locked_pointer_v1*) { losePointerLock(); }
static const zwp_locked_pointer_v1_listener kLockedPointerListener = {
    onLocked,
    onUnlocked};

static void onRelativeMotion(
    void*,
    zwp_relative_pointer_v1*,
    uint32_t,
    uint32_t,
    wl_fixed_t dx,
    wl_fixed_t dy,
    wl_fixed_t,
    wl_fixed_t)
{
  addMovement((float)wl_fixed_to_double(dx), (float)wl_fixed_to_double(dy));
}
static const zwp_relative_pointer_v1_listener kRelativePointerListener = {
    onRelativeMotion};

static bool lockWayland(GdkWindow* window)
{
  GdkDisplay* gdkDisplay = gdk_window_get_display(window);
  wl_display* display = gdk_wayland_display_get_wl_display(gdkDisplay);
  static bool s_bound = false;
  if (!s_bound)
  {
    s_bound = true;
    wl_registry* registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &kRegistryListener, nullptr);
    wl_display_roundtrip(display);
    wl_registry_destroy(registry);
  }
  if (s_constraints == nullptr || s_relativeManager == nullptr)
  {
    return false;
  }
  wl_pointer* pointer = gdk_wayland_device_get_wl_pointer(
      gdk_seat_get_pointer(s_seat));
  s_lockedPointer = zwp_pointer_constraints_v1_lock_pointer(
      s_constraints,
      gdk_wayland_window_get_wl_surface(window),
      pointer,
      nullptr,
      ZWP_POINTER_CONSTRAINTS_V1_LIFETIME_ONESHOT);
  zwp_locked_pointer_v1_add_listener(
      s_lockedPointer,
      &kLockedPointerListener,
      nullptr);
  s_relativePointer = zwp_relative_pointer_manager_v1_get_relative_pointer(
      s_relativeManager,
      pointer);
  zwp_relative_pointer_v1_add_listener(
      s_relativePointer,
      &kRelativePointerListener,
      nullptr);
  return true;
}

static void unlockWayland()
{
  if (s_relativePointer != nullptr)
  {
    zwp_relative_pointer_v1_destroy(s_relativePointer);
    s_relativePointer = nullptr;
  }
  if (s_lockedPointer != nullptr)
  {
    zwp_locked_pointer_v1_destroy(s_lockedPointer);
    s_lockedPointer = nullptr;
  }
}
#endif

static void warpPointer(const int position[2])
{
  GdkDevice* pointer = gdk_seat_get_pointer(s_seat);
  gdk_device_warp(
      pointer,
      gdk_display_get_default_screen(gdk_seat_get_display(s_seat)),
      position[0],
      position[1]);
}

static bool lockX11(GdkWindow* window)
{
  if (!grabHidden(window))
  {
    return false;
  }
  gdk_device_get_position(
      gdk_seat_get_pointer(s_seat),
      nullptr,
      &s_frozen[0],
      &s_frozen[1]);
  // Held mid window, the furthest a frame's move has to go to leave it.
  gdk_window_get_origin(window, &s_hold[0], &s_hold[1]);
  s_hold[0] += gdk_window_get_width(window) / 2;
  s_hold[1] += gdk_window_get_height(window) / 2;
  warpPointer(s_hold);
  return true;
}

static gboolean onTimer(gpointer)
{
  gint64 lastTaken;
  {
    std::lock_guard<std::mutex> guard(s_movementMutex);
    lastTaken = s_lastTaken;
  }
  if (s_view == nullptr ||
      g_get_monotonic_time() - lastTaken > kUnheardMicroseconds)
  {
    s_timer = 0;
    losePointerLock();
    return G_SOURCE_REMOVE;
  }
  if (s_x11)
  {
    int position[2];
    gdk_device_get_position(
        gdk_seat_get_pointer(s_seat),
        nullptr,
        &position[0],
        &position[1]);
    if (position[0] != s_hold[0] || position[1] != s_hold[1])
    {
      addMovement(
          (float)(position[0] - s_hold[0]),
          (float)(position[1] - s_hold[1]));
      warpPointer(s_hold);
    }
  }
  return G_SOURCE_CONTINUE;
}

static void applyPointerLock(bool locked)
{
  if (locked == (s_seat != nullptr))
  {
    return;
  }
  if (!locked)
  {
    if (s_timer != 0)
    {
      g_source_remove(s_timer);
      s_timer = 0;
    }
#ifdef RIVE_POINTER_LOCK_WAYLAND
    unlockWayland();
#endif
    if (s_x11)
    {
      warpPointer(s_frozen);
    }
    if (s_grabbed)
    {
      gdk_seat_ungrab(s_seat);
      s_grabbed = false;
    }
    gdk_display_flush(gdk_seat_get_display(s_seat));
    s_seat = nullptr;
    s_x11 = false;
    return;
  }
  GdkWindow* window = s_view == nullptr ? nullptr
                                        : gtk_widget_get_window(
                                              gtk_widget_get_toplevel(s_view));
  if (window == nullptr)
  {
    s_wanted = false;
    return;
  }
  GdkDisplay* display = gdk_window_get_display(window);
  s_seat = gdk_display_get_default_seat(display);
  {
    std::lock_guard<std::mutex> guard(s_movementMutex);
    s_movement[0] = s_movement[1] = 0.0f;
    s_lastTaken = g_get_monotonic_time();
  }
  bool held = false;
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(display))
  {
    s_x11 = held = lockX11(window);
  }
#endif
#ifdef RIVE_POINTER_LOCK_WAYLAND
  if (GDK_IS_WAYLAND_DISPLAY(display))
  {
    held = lockWayland(window);
  }
#endif
  if (!held)
  {
    s_seat = nullptr;
    s_wanted = false;
    return;
  }
  s_timer = g_timeout_add(
      s_x11 ? kX11PollMilliseconds : kWatchdogMilliseconds,
      onTimer,
      nullptr);
}

void rive_pointer_lock_set_view(GtkWidget* view)
{
  s_view = view;
  g_object_add_weak_pointer(G_OBJECT(view), (gpointer*)&s_view);
  g_signal_connect(
      gtk_widget_get_toplevel(view),
      "grab-broken-event",
      G_CALLBACK(onGrabBroken),
      nullptr);
}

extern "C" FLUTTER_PLUGIN_EXPORT void rivePointerLock(bool locked)
{
  s_wanted = locked;
  g_main_context_invoke(
      nullptr,
      [](gpointer data) -> gboolean {
        applyPointerLock(GPOINTER_TO_INT(data) != 0);
        return G_SOURCE_REMOVE;
      },
      GINT_TO_POINTER(locked ? 1 : 0));
}

// False once the lock is gone, as after nothing took the movement for a while.
extern "C" FLUTTER_PLUGIN_EXPORT bool rivePointerLockTakeMovement(float* out)
{
  std::lock_guard<std::mutex> guard(s_movementMutex);
  out[0] = s_movement[0];
  out[1] = s_movement[1];
  s_movement[0] = s_movement[1] = 0.0f;
  s_lastTaken = g_get_monotonic_time();
  return s_wanted;
}
