#include "rive_native/external.hpp"
#include <atomic>
#include <mutex>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#include <Windows.h>
#include <windowsx.h>

// A host that stops reading the movement can no longer unlock either.
static const ULONGLONG kUnheardMilliseconds = 1000;
static const wchar_t* kWindowProcProperty = L"rivePointerLockWindowProc";

static std::mutex s_movementMutex;
static float s_movement[2] = {0.0f, 0.0f};
static ULONGLONG s_lastTaken = 0;
static std::atomic<bool> s_wanted{false};
static std::atomic<HWND> s_target{nullptr};
// Window thread only.
static HWND s_lockWindow = nullptr;
static POINT s_lockOrigin = {};
static HCURSOR s_lockCursor = nullptr;

static UINT lockMessage()
{
  static const UINT message = RegisterWindowMessageW(L"rivePointerLock");
  return message;
}

static POINT lockCenter(HWND hwnd)
{
  RECT client = {};
  GetClientRect(hwnd, &client);
  return {client.right / 2, client.bottom / 2};
}

static void applyPointerLock(HWND hwnd, bool locked)
{
  if (locked == (s_lockWindow != nullptr))
  {
    return;
  }
  if (!locked)
  {
    hwnd = s_lockWindow;
    s_lockWindow = nullptr;
    KillTimer(hwnd, (UINT_PTR)&s_lockWindow);
    ClipCursor(nullptr);
    SetCursorPos(s_lockOrigin.x, s_lockOrigin.y);
    // Flutter sets its cursor only when it changes.
    SetCursor(s_lockCursor);
    return;
  }
  RECT clip;
  POINT center = lockCenter(hwnd);
  if (!GetCursorPos(&s_lockOrigin) || !GetClientRect(hwnd, &clip))
  {
    s_wanted = false;
    return;
  }
  ClientToScreen(hwnd, &center);
  MapWindowPoints(hwnd, nullptr, (POINT*)&clip, 2);
  // Clipped so a click between recenterings cannot land on another window.
  if (!ClipCursor(&clip))
  {
    s_wanted = false;
    return;
  }
  SetCursorPos(center.x, center.y);
  s_lockWindow = hwnd;
  s_lockCursor = SetCursor(nullptr);
  SetTimer(hwnd, (UINT_PTR)&s_lockWindow, kUnheardMilliseconds / 4, nullptr);
}

static void losePointerLock(HWND hwnd)
{
  s_wanted = false;
  applyPointerLock(hwnd, false);
}

static LRESULT CALLBACK
lockWindowProc(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam)
{
  WNDPROC original = (WNDPROC)GetPropW(hwnd, kWindowProcProperty);
  if (message == lockMessage())
  {
    // An ask the host already took back is not applied.
    if ((wParam != 0) == s_wanted.load())
    {
      applyPointerLock(hwnd, wParam != 0);
    }
    return 0;
  }
  if (message == WM_NCDESTROY)
  {
    if (hwnd == s_lockWindow)
    {
      losePointerLock(hwnd);
    }
    HWND target = hwnd;
    s_target.compare_exchange_strong(target, nullptr);
    RemovePropW(hwnd, kWindowProcProperty);
    SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)original);
  }
  else if (hwnd == s_lockWindow)
  {
    switch (message)
    {
      case WM_SETCURSOR:
        if (LOWORD(lParam) == HTCLIENT)
        {
          SetCursor(nullptr);
          return TRUE;
        }
        break;
      case WM_KILLFOCUS:
        losePointerLock(hwnd);
        break;
      case WM_TIMER:
        if (wParam == (UINT_PTR)&s_lockWindow)
        {
          std::unique_lock<std::mutex> guard(s_movementMutex);
          if (GetTickCount64() - s_lastTaken > kUnheardMilliseconds)
          {
            guard.unlock();
            losePointerLock(hwnd);
          }
          return 0;
        }
        break;
      case WM_MOUSEMOVE:
      {
        const POINT center = lockCenter(hwnd);
        const int x = GET_X_LPARAM(lParam) - center.x;
        const int y = GET_Y_LPARAM(lParam) - center.y;
        if (x == 0 && y == 0)
        {
          // Our own recentering.
          return 0;
        }
        // Flutter's logical pixels.
        const float scale = 96.0f / (float)GetDpiForWindow(hwnd);
        {
          std::lock_guard<std::mutex> guard(s_movementMutex);
          s_movement[0] += (float)x * scale;
          s_movement[1] += (float)y * scale;
        }
        POINT screen = center;
        ClientToScreen(hwnd, &screen);
        SetCursorPos(screen.x, screen.y);
      }
        [[fallthrough]];
      case WM_LBUTTONDOWN:
      case WM_LBUTTONUP:
      case WM_RBUTTONDOWN:
      case WM_RBUTTONUP:
      case WM_MBUTTONDOWN:
      case WM_MBUTTONUP:
      case WM_XBUTTONDOWN:
      case WM_XBUTTONUP:
      {
        // Flutter sees the pointer where it froze.
        POINT at = s_lockOrigin;
        ScreenToClient(hwnd, &at);
        lParam = MAKELPARAM(at.x, at.y);
        break;
      }
      default:
        break;
    }
  }
  return CallWindowProcW(original, hwnd, message, wParam, lParam);
}

// The window of ours under the cursor, hearing its messages through
// lockWindowProc from here on.
static HWND lockTarget()
{
  POINT at;
  DWORD process = 0;
  HWND hwnd = GetCursorPos(&at) ? WindowFromPoint(at) : nullptr;
  if (hwnd == nullptr || GetWindowThreadProcessId(hwnd, &process) == 0 ||
      process != GetCurrentProcessId())
  {
    return nullptr;
  }
  if (GetPropW(hwnd, kWindowProcProperty) == nullptr)
  {
    // The property first: the procedure reads it from its first message.
    if (!SetPropW(
            hwnd,
            kWindowProcProperty,
            (HANDLE)GetWindowLongPtrW(hwnd, GWLP_WNDPROC)))
    {
      return nullptr;
    }
    SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)lockWindowProc);
  }
  return hwnd;
}

EXPORT void rivePointerLock(bool locked)
{
  HWND hwnd = locked ? lockTarget() : s_target.load();
  if (hwnd == nullptr)
  {
    s_wanted = false;
    return;
  }
  if (locked)
  {
    std::lock_guard<std::mutex> guard(s_movementMutex);
    s_movement[0] = s_movement[1] = 0.0f;
    s_lastTaken = GetTickCount64();
  }
  s_target = hwnd;
  s_wanted = locked;
  // The cursor belongs to the window's thread, which may not be this one.
  PostMessageW(hwnd, lockMessage(), locked, 0);
}

// False once the lock is gone, as after nothing took the movement for a while.
EXPORT bool rivePointerLockTakeMovement(float* out)
{
  std::lock_guard<std::mutex> guard(s_movementMutex);
  out[0] = s_movement[0];
  out[1] = s_movement[1];
  s_movement[0] = s_movement[1] = 0.0f;
  s_lastTaken = GetTickCount64();
  return s_wanted;
}
