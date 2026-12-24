# Android device testing

How the Android GL present path is tested on real devices, what testing found,
and the decisions that followed. Read this before changing how Rive textures
reach Flutter on Android, and add to it when you test again.

## The present path

`ANDROID_HARDWARE_BUFFERS.md` describes the hardware buffer path in detail for
reviewers: the Flutter contract it relies on, buffer ownership, push timing,
threads and locks, teardown and fallbacks.

An app that opts in with `RiveNative.init(androidHardwareBuffers: true)` gets,
on API 29 and up, each Rive texture rendering straight into hardware buffers
it owns and handing Flutter the finished buffer as an `Image` through
`TextureRegistry.createImageTexture()`. There is no window surface, no swap
and no blit: Flutter samples the same buffer Rive drew into. The plugin keeps
four buffers per texture (an `ImageWriter` whose Images are dequeued once and
never queued), waits each frame's EGL fence on a thread of its own, and pushes
the buffer at the producer's next tick, before that frame's raster acquires
the texture. Flutter holds one pushed Image at a time and never closes one it
consumed, so the plugin infers consumption at the next push: a previous Image
still open was consumed, a closed one was dropped and its buffer is dequeued
again. A texture's first frame is pushed as soon as its fence signals (a
widget that recreates its texture every frame only ever pushes first frames),
and a frame no tick follows up, the last one when a ticker stops, is pushed
from a timer. Released buffer rings are pooled by size so texture churn reuses
them.

Apps that do not opt in, devices below API 29, GL contexts that cannot do it
(no OpenGL ES 3, no EGL fence sync, no EGLImage extensions), and
`debug.rive.gl_ahb=0` all take the Surface path that follows; the example app
opts in, and `debug.rive.gl_ahb=1` opts a device in regardless of the app.

Flutter's `ImageReader` waits for each buffer's GPU fence on the platform
thread before it can use the buffer. On native Mali and PowerVR drivers, the
fence a swap produces covers every command submitted on the swapping EGL
context, not only the surface being swapped. So swapping every Rive texture
from one shared render context makes each widget wait on every other widget's
GPU work, and stalls the app's platform thread with it.

On the Surface path each texture therefore renders offscreen on the render
context, and a present thread with its own context blits the finished frame
to the texture's window surface and swaps. The texture presents directly
from the render context instead whenever that cannot run: no present context
or pbuffer, no OpenGL ES 3 config or context, no EGL fence sync, a
multisampled window config, or GL provided by ANGLE (below).

## Running the benchmark

The example app has a renderer benchmark page that opens straight from a deep
link, which is what scripted runs use:

```sh
adb shell "am start -a android.intent.action.VIEW \
  -d 'riveexample://bench?asset=little_machine.riv&count=4&stats=1' \
  com.example.rive_example"
```

Parameters: `asset` (one of the page's feather-free and feathered files),
`count` (1-16 widgets), `shared=1` (one `RivePanel` texture instead of one per
widget), `move=1`, `dots` (0-60 animating Flutter dots), `layout=1`
(`RenderResolution.layout()`), `pages` (0-20 kept-alive pages),
`renderer=flutter`, and `stats=1`, which logs one `[rive-bench]` line a
second with the app's frame rate and Rive's replay rate.

Locally, measure from a perfetto trace rather than the app's own counters:
`queueBuffer` into each `ImageReader-*` is that texture's real update rate,
and the raster thread's `queueBuffer` is the app's frame rate. `dumpsys
meminfo <package>` reports `Graphics:` for the whole process, which includes
Flutter's buffers as well as Rive's textures, so compare two builds of the same
app rather than reading one total. `DIAGNOSTICS.md` documents the
`debug.rive.gl_fbo` and `debug.rive.gl_msaa` switches for A/B tests on one
build.

On a device farm, `packages/rive_flutter/example/tool/browserstack_bench.py`
runs the page on BrowserStack App Automate across a device list and prints a
table. Credentials come from the environment and outputs stay under the
example's ignored `build/` directory.

## What to compare against

Compare against 0.14.11, not 0.15.0-dev.2. The 0.15.0-dev releases used one
pacing budget for every texture, which starves whichever textures tick last:
with 8 widgets, 3 drew and the other 5 stayed blank. That makes dev.2 look
fast and cheap exactly where it is failing, both in frame rate and memory.
0.14.11 draws every widget. It predates the replay counters, but it draws
inside the app's frames, so its app frame rate is also its update rate.

Do not compare feathered content against the Flutter renderer: it does not draw
vector feathering, so it is rendering something different.

## Devices

Local: a Galaxy Tab A7 Lite (PowerVR GE8320, GPU bound) and a Pixel 8a
(Mali-G715). On BrowserStack, chosen for spread of GPU vendor, GL
implementation, refresh rate and tier:

| Device | Android | GPU | Why |
| --- | --- | --- | --- |
| Galaxy S20 | 10 | Mali-G77 | oldest driver available |
| Vivo Y21 | 11 | PowerVR GE8320 | low end, same GPU as the Tab A7 Lite |
| Galaxy M32 | 11 | Mali-G52 | low-end Mali |
| Pixel 6 | 12 | Mali-G78, 90 Hz | |
| Galaxy S22 | 12 | Xclipse 920 | GL through ANGLE on Vulkan 1.1 |
| Pixel 7 | 13 | Mali-G710, 90 Hz | |
| Galaxy S23 | 13 | Adreno 740 | |
| Galaxy S24 | 14 | Xclipse 940 | GL through ANGLE on Vulkan 1.3 |
| Galaxy Tab A9+ | 14 | Adreno | low-end tablet |

## Native GL and ANGLE

On Samsung's Xclipse GPUs, OpenGL ES is ANGLE translating to Vulkan rather
than a native driver. Logcat shows it at startup, for example `I/ANGLE ...
Renderer (ANGLE (Samsung Xclipse 920) on Vulkan 1.1.179)`, and the renderer
reports it as `isANGLESystemDriver`.

The offscreen present regressed badly there. On the S22, per widget:

| Scenario | 0.14.11 | Offscreen present | Direct present |
| --- | --- | --- | --- |
| 4 small | 30.3 | 24.1 | 30.0 |
| 8 small | 29.5 | 13.1 | 29.9 |
| 4 clip-heavy | 25.6 | 7.5 | 30.0 |

The direct present runs at full rate, so the context-wide fence the offscreen
path works around does not exist on ANGLE, and the offscreen path's context
switches and blits are pure cost. The S24's newer ANGLE regressed only
slightly (clip-heavy 24.4 against 25.9 direct), but never gained.

Decision: when GL is ANGLE, present directly. The log then reads `Rive GL
present: direct (ANGLE)`. Verified afterwards on the S22 (29.8, 29.9, 29.9)
and S24, with the Pixel 7 still on the offscreen path.

On these devices Vulkan is the native driver and Rive's Vulkan backend is the
long-term answer, since it removes the translation layer altogether.

## Results, 2026-09-22

Updates per second per widget, then the app's frame rate. 0.14.11 shows the app
frame rate only, which is also its update rate. The clip-heavy file was a
standalone app's `rope.riv`; the runner above uses the example app's
`vehicles.riv`, so its numbers are not directly comparable to these.

| Device | Scenario | 0.14.11 | 0.15.0-dev.2 | This change |
| --- | --- | --- | --- | --- |
| Galaxy S20 | 4 small | 53.6 | 29.9, app 60.4 | 59.7, app 59.7 |
| | 8 small | 45.6 | 14.9, app 60.1 | 55.3, app 57.9 |
| | 4 clip-heavy | 29.5 | 22.6, app 52.5 | 30.7, app 59.7 |
| Vivo Y21 | 4 small | not captured | 29.2, app 59.1 | 39.9, app 52.1 |
| | 8 small | not captured | 14.7, app 58.9 | 22.1, app 51.3 |
| | 4 clip-heavy | not captured | 5.8, app 14.7 | 5.0, app 59.2 |
| Galaxy M32 | 4 small | 31.0 | 29.6, app 60.0 | 59.2, app 58.7 |
| | 8 small | 23.9 | 14.9, app 60.3 | 50.4, app 55.7 |
| | 4 clip-heavy | 14.2 | 14.3, app 41.5 | 19.8, app 49.7 |
| Pixel 6 | 4 small | 59.9 | 30.0, app 60.1 | 59.9, app 59.4 |
| | 8 small | 59.6 | 15.0, app 60.2 | 60.0, app 60.0 |
| | 4 clip-heavy | 39.3 | 28.3, app 57.7 | 53.6, app 59.4 |
| Galaxy S22 | 4 small | 30.3 | 15.0, app 30.3 | 29.8, app 29.7 |
| | 8 small | 29.5 | 7.6, app 30.0 | 29.9, app 29.9 |
| | 4 clip-heavy | 25.6 | 14.6, app 29.8 | 29.9, app 30.2 |
| Pixel 7 | 4 small | 89.6 | 45.0, app 89.8 | 89.8, app 89.8 |
| | 8 small | 86.1 | 22.5, app 90.2 | 90.1, app 90.0 |
| | 4 clip-heavy | 42.9 | 32.0, app 64.7 | 49.8, app 90.9 |
| Galaxy S23 | 4 small | 30.1 | 15.1, app 30.0 | 30.0, app 30.3 |
| | 8 small | 29.9 | 7.6, app 30.1 | 30.0, app 30.2 |
| | 4 clip-heavy | 24.1 | 14.9, app 30.0 | 30.0, app 30.3 |
| Galaxy S24 | 4 small | 30.1 | 15.0, app 29.7 | 30.0, app 30.1 |
| | 8 small | 30.0 | 7.5, app 30.0 | 30.0, app 29.9 |
| | 4 clip-heavy | 22.5 | 14.2, app 28.9 | 25.9, app 25.8 |
| Galaxy Tab A9+ | 4 small | 51.8 | 34.5, app 72.5 | 66.0, app 66.7 |
| | 8 small | 39.0 | 17.9, app 72.0 | 52.9, app 59.4 |
| | 4 clip-heavy | 15.0 | 12.7, app 31.3 | 10.6, app 70.1 |

S22 and S24 rows for this change are from the verification run after the
ANGLE decision. One trade-off is visible on low-end Adreno: on the Tab A9+ a
clip-heavy widget updates about a third less often than on 0.14.11 (10.6
against 15.0 a second), while the app runs at 70 fps instead of 15, because
0.14.11 held the whole app to Rive's pace.

## Hardware buffer present against the Surface path, 2026-09-23

Same build, same scenario, the present chosen with `debug.rive.gl_ahb`, on the
two local devices. Per-widget updates/s, then the app's frame rate. "Present
CPU" is the threads that hand frames to Flutter, in ms of CPU per second: the
push thread for hardware buffers, the two present threads for the Surface path.

| Device | Scenario | Hardware buffers | Surface | Present CPU | Graphics |
| --- | --- | --- | --- | --- | --- |
| Pixel 8a | 1 small | 59.9, app 60 | 59.9, app 60 | 35 / 219 | 130 / 159 MB |
| | 8 small | 59.9, app 61 | 59.9, app 59 | 54 / 965 | 142 / 167 MB |
| | 16 small | 59.9, app 59 | 54-59, app 60 | 66 / 956 | 146 / 187 MB |
| | 1 feathered | 59.8, app 60 | 59.9, app 60 | 27 / 190 | 146 / 172 MB |
| | 4 feathered | 23.0, app 60 | 25.3, app 59 | 39 / 334 | 162 / 194 MB |
| | 4 feathered, panel | 36.9, app 59 | 33.3, app 59 | <20 / 122 | 202 / 235 MB |
| | 6 moving and scaling + 60 Flutter dots | app 51 | app 42 | 147 / 791 | 169 / 287 MB |
| Galaxy Tab A7 Lite | 1 small | 60.9, app 60 | 60.9, app 61 | 30 / 266 | 46 / 56 MB |
| | 4 small | 50.6, app 61 | 41.8, app 60 | - | - |
| | 8 small | 27.8-30.1, app 58-35 | 23.1, app 58 | 51 / 693 | 46 / 54 MB |
| | 8 small, panel | 52.3, app 57 | 46.9, app 58 | 43 / 224 | 53 / 69 MB |
| | 1 feathered | 24.8, app 61 | 24.1, app 60 | 41 / 125 | 58 / 66 MB |
| | 4 feathered | 9.9, app 55 | 10.0, app 57 | 49 / 177 | 55 / 59 MB |
| | 6 moving and scaling + 60 Flutter dots | app 14 | app 10 | - | 75 / 74 MB |

The Tab's 8-small row sits on an edge: the Surface path's present threads
held Rive at 23 updates/s there, which was also about 3 records per frame on
the main thread. Without that bottleneck the pacing gate admits 28-30/s, and
at ~1.3 ms per record on the A53 cores a run that lands at 30/s spends ~7
records a frame and drops the app to 35 fps, while a run at 28/s keeps 58.
Every other row keeps the app's frame rate and matches or raises the content
rate. The feathered rows on the Pixel are within the run-to-run spread (a
repeat gave 26.2 against 25.1).

## Hardware buffer present on BrowserStack, 2026-09-25

`browserstack_bench.py` with two example APKs: merged master (Surface path) and this branch with the example opted in. Updates per second per widget, then the app's frame rate. Every device took the hardware buffer path in the opted-in build, including the Galaxy S20 on Android 10 (API 29, the floor) and the two ANGLE devices; the usage the allocator granted was 0x330 with the pre-33 constructors and 0x300 from the Builder on 33+. The last column is Flutter's "Dropping PlatformView Frame" count as a share of pushes, excluding each scenario's first 3 seconds (startup pushes race the first rasters on every device, 0 to 29 drops there).

| Device | Scenario | Surface | Hardware buffers | Dropped |
| --- | --- | --- | --- | --- |
| Galaxy S20 | 4 small | 60.1, app 60.3 | 60.0, app 60.2 | 0.2% |
| | 8 small | 54.8, app 58.5 | 59.9, app 60.3 | 0.5% |
| | 4 complex | 60.1, app 59.8 | 59.9, app 60.2 | 0.2% |
| Vivo Y21 | 4 small | 40.5, app 55.7 | 41.8, app 57.3 | 0.5% |
| | 8 small | 22.5, app 54.1 | 23.3, app 57.4 | 0.5% |
| | 4 complex | 47.5, app 53.8 | 50.2, app 58.6 | 0.5% |
| Galaxy M32 | 4 small | 59.6, app 59.6 | 59.8, app 59.8 | 0.2% |
| | 8 small | 49.4, app 54.6 | 55.1, app 58.1 | 2.4% |
| | 4 complex | 60.3, app 59.9 | 60.3, app 60.4 | 0.3% |
| Pixel 6 | 4 small | 89.8, app 89.9 | 90.1, app 89.8 | 0.1% |
| | 8 small | 89.8, app 89.5 | 90.1, app 89.6 | 0.0% |
| | 4 complex | 89.8, app 89.7 | 90.0, app 89.8 | 0.0% |
| Galaxy S22 | 4 small | 29.9, app 29.6 | 29.9, app 30.1 | 0.0% |
| | 8 small | 29.7, app 29.7 | 29.9, app 29.9 | 0.2% |
| | 4 complex | 29.9, app 29.9 | 30.0, app 30.0 | 0.0% |
| Pixel 7 | 4 small | 89.8, app 90.7 | 89.6, app 89.4 | 0.0% |
| | 8 small | 90.2, app 91.0 | 89.9, app 89.4 | 0.0% |
| | 4 complex | 90.2, app 90.0 | 89.9, app 89.5 | 0.0% |
| Galaxy S23 | 4 small | 30.0, app 30.0 | 30.0, app 30.2 | 0.0% |
| | 8 small | 30.0, app 30.1 | 29.9, app 29.9 | 0.0% |
| | 4 complex | 30.0, app 29.8 | 29.9, app 29.9 | 0.0% |
| Galaxy S24 | 4 small | 30.0, app 30.0 | 30.0, app 30.2 | 0.1% |
| | 8 small | 30.0, app 29.9 | 30.0, app 30.2 | 0.0% |
| | 4 complex | 30.0, app 30.1 | 29.9, app 30.1 | 0.2% |
| Galaxy Tab A9+ | 4 small | 68.2, app 67.9 | 66.1, app 65.9 | 1.4% |
| | 8 small | 55.5, app 60.3 | 57.8, app 61.0 | 1.7% |
| | 4 complex | 70.3, app 70.2 | 67.4, app 67.0 | 2.0% |

The Flutter-renderer control scenario was within 1/s on every device. Where the Surface path's present threads had been the limit (8 small on the S20, M32 and Tab A9+), the hardware buffer path raises the rate by 2 to 11 updates a second across the two runs; everywhere else the two are within the run-to-run spread (the Surface column matches the 2026-09-22 run above within 1 to 3/s). A second run of the Tab A9+ and M32 put the spread at 1 to 4/s on the Tab A9+ (4 small 68.7 against 69.8, 4 complex 71.3 against 71.2, and its Flutter-renderer control moved from 64.3 to 72.8 between the two runs) and repeated the 8-small gain on both: Tab A9+ 53.2 to 64.3, M32 47.3 to 54.4. Drop rates repeated too (M32 8 small 2.3%, Tab A9+ 1.6 to 2.5%).

A dropped frame is one Flutter replaced with the next push before its raster acquired it: the newer frame is shown, the older one's render is wasted and its slot dequeues a fresh buffer. It happens when the UI thread runs two ticks between raster acquires, so it clusters on the devices whose raster thread runs behind the UI thread (the Tab A9+ and the M32 at 8 widgets), and never on the two local devices.

## After the rebase onto #14530, 2026-10-02

#14530 made the last render texture out release the render context's drawing memory and let a texture marked destroyed mid-frame flush; this branch now also counts image-mode textures toward that last-out release and empties the Kotlin ring pool with it. Re-measured, same build, present chosen with the switch:

| Device | Scenario | Hardware buffers | Surface | Present CPU (ms/s) | Graphics |
| --- | --- | --- | --- | --- | --- |
| Pixel 8a | 8 small | 59.7/s, app 59.9 | 59.8/s, app 59.5 | 52 / 968 | 142 / 172 MB |
| Pixel 8a | 6 moving and scaling + 60 dots | app 48 to 60 | app 38 to 54 | 55 / 802 | 153 to 192 / 210 to 340 MB |

Both rows are unchanged from the 2026-09-23 table within run-to-run spread, so #14530 changes nothing visible in these scenes. The churn row is three 90 s runs per present sampled every 10 s plus one traced run (53.1 against 41.4 fps, 168 against 239 MB, push thread 55 ms/s against present threads 802). A first pass at this row measured six static widgets: the bench reads every intent extra as a string, so `--ez move 1` arrives as "true" and parses as off, and the static scene runs at 60 fps on both presents. The churn scene is `--ei move 1 --ei dots 60`. Behind the keyguard the app reports 0 fps at about 24 MB, so a locked device reads as a failure, not a slow run.

The Tab A7 Lite's two reported rows were re-measured on the same build: 8 small 29.1/s at app 43 fps against 23.3/s at 56.8 (the documented edge), 8 small panel 52.0/s at 58.6 fps against 46.7/s at 55.4, graphics 46 and 54 MB against 54 and 70 MB.

Last texture out, 20 cycles of opening the example's one-widget "Rive Widget" page for 3 s and leaving it for 3 s (the texture is removed a second after the pop, with no texture left): same process, no error lines, and every open allocated fresh rings, which shows the pool was emptied each time. Graphics memory while open against after the release: Tab A7 Lite 76 against 71 MB, Pixel 8a 183 against 129 MB, both flat across the 20 cycles. The example's memory cleanup page (a texture created and destroyed 9 times a second) on the Tab for 2 min: 117 to 132 MB, no errors.

## Vulkan against GL hardware buffers, 2026-09-26

Same build, same scenario, the backend chosen with `debug.rive.vulkan` (1 and 0) and `debug.rive.gl_ahb=1`, so both sides hand Flutter hardware buffers. Per-widget updates/s, then the app's frame rate. "Render CPU" is Rive's render thread in ms of CPU per second.

| Device | Scenario | Vulkan | GL | Render CPU | Graphics |
| --- | --- | --- | --- | --- | --- |
| Pixel 8a | 1 small | 59.8, app 60 | 59.8, app 59 | 93 / 174 | 155 / 129 MB |
| | 8 small | 58.5, app 59 | 59.7, app 61 | 415 / 482 | 155 / 141 MB |
| | 16 small | 59.4, app 59, 54 drops/s | 59.9, app 59 | 481 / 640 | 161 / 148 MB |
| | 1 full screen | 59.9, app 60 | 59.9, app 60 | 95 / 185 | 165 / 141 MB |
| | 4 feathered | 28.5, app 60 | 22.9, app 59 | 366 / 368 | 173 / 163 MB |
| | 4 feathered, panel | 41.8, app 58 | 37.1, app 58 | 320 / 347 | 226 / 202 MB |
| | 6 moving and scaling + 60 Flutter dots (after #14530; app and graphics are means of two 90 s runs) | app 54.5 | app 52.4 | 617 / 680 | 204 / 172 MB |

Before the queue asked for low global priority, the 4 feathered row ran the app at 41 fps with Flutter's raster thread waiting 350 ms/s on fences; GL avoids the same stall with its low context priority.

The 16 small row is a known issue: Flutter's window falls into buffer stuffing (its raster thread waits 11-13 ms per frame for a free window buffer, 7.4 s of a 10 s trace against 0.05 s on GL), so it acquires Rive's images late and a push is replaced unconsumed about 54 times a second. It reproduced in every 16-widget run and in none at 8 widgets or on GL. Flutter's GPU work completes in about 1 ms on both backends; the trigger is not known.

A scripted-canvas file (three Ore scenes: colored, textured and shadow-mapped cubes) renders the same on GL (Surface and hardware buffers, on both devices) as with the published 0.15.0-dev.2 build, which has no Vulkan compiled in, and on Vulkan on the Pixel at 60 fps.

The Galaxy Tab A7 Lite (PowerVR GE8320, Vulkan 1.1) falls back to GL: the renderer refuses PowerVR below Vulkan 1.3. The failed attempt adds about 29 ms to a warm `RiveNative.init`. With that check lifted in a local build, the first frame reached Flutter 7.0 s after launch against 1.55 s on GL: about 0.9 s of instance, device and render context creation and about 4.7 s replaying the first frame, which is pipeline compilation. No swapchain is involved, so the 7-11 s first frame measured on this device with per-texture swapchains was pipelines too.

## Vulkan on BrowserStack, 2026-10-05

Two universal builds of the example's Renderer benchmark page, one asking for OpenGL ES with hardware buffers, one for Vulkan (`example/tool/browserstack_bench.py --scenarios backends`). Per-widget updates/s; every Vulkan run reported Vulkan as the running backend. Samsung devices run at 30 Hz on BrowserStack, so 30 is the ceiling there.

| Device | GPU (GL driver) | 8 small | 8 complex | 4 feathered | 8 feathered |
| --- | --- | --- | --- | --- | --- |
| Galaxy S22, Android 12 | Xclipse 920 (ANGLE) | 29.8 / 29.9 | 29.1 / 29.8 | 25.3 / 29.9 | 16.3 / 29.9 |
| Galaxy S22+, Android 12 | Xclipse 920 (ANGLE) | 29.8 / 29.9 | 29.7 / 29.9 | 24.5 / 30.0 | 14.1 / 29.8 |
| Galaxy S24, Android 14 | Xclipse 940 (ANGLE) | 30.0 / 29.9 | 30.0 / 30.0 | 12.1 / 30.0 | 14.8 / 30.0 |
| Galaxy S24, Android 16 | Xclipse 940 (ANGLE) | 30.0 / 30.0 | 30.0 / 30.0 | 13.9 / 30.0 | 12.2 / 30.0 |
| Galaxy S26, Android 16 | Xclipse 960 (ANGLE) | 29.9 / 30.0 | 30.0 / 29.9 | 19.5 / 30.0 | 19.8 / 30.0 |
| Galaxy S23, Android 13 | Adreno (native) | 29.9 / 30.0 | 30.0 / 30.0 | 29.9 / 30.0 | 30.0 / 29.9 |
| Pixel 7, Android 13 | Mali (native, 90 Hz) | 89.5 / 89.3 | 89.8 / 89.6 | 19.0 / 22.8 | 14.9 / 17.1 |
| Galaxy Tab A9+, Android 14 | Adreno (native) | 54.9 / 53.5 | 57.6 / 58.5 | 20.8 / 18.8 | 13.5 / 12.3 |

Cells are GL / Vulkan. On every Xclipse device Vulkan holds the 30 Hz ceiling with feathered content where GL through ANGLE drops to 12-25; on the Android 14 S24, 4 feathered widgets on GL pulled the whole app down to 13.8 fps. The Tab A9+ is the one device where Vulkan is slower, by about 10% on feathered content. "Small" is `little_machine.riv`, "complex" `vehicles.riv`, "feathered" `rewards.riv`, one texture per widget.

The same builds across Pixel generations (cells GL / Vulkan; small and complex reach the refresh rate on both everywhere):

| Device | GPU | 4 feathered | 8 feathered |
| --- | --- | --- | --- |
| Pixel 6, Android 12 (90 Hz) | Mali-G78 | 23.1 / 20.7 | 13.2 / 11.8 |
| Pixel 8, Android 14 | Mali-G715 | 23.1 / 28.4 | 17.6 / 20.5 |
| Pixel 9, Android 16 | Mali-G715 | 24.7 / 29.6 | 20.2 / 22.0 |
| Pixel 10, Android 16 | PowerVR DXT-48 | 52.5 / 37.6 | 33.8 / 23.0 |
| Pixel 11, Android 17 | PowerVR CXTP-48 (GL through ANGLE) | 60.0 / 60.0 | 59.7 / 39.5 |

On the PowerVR Pixels, Vulkan is 24-34% slower than GL with separate textures. Drawn into one `RivePanel` (`--scenarios panel`) the two are equal: 8 feathered widgets 40.0 / 40.7 on the Pixel 10 and 59.9 / 59.4 on the Pixel 11 (Pixel 9: 28.6 / 29.4). The cost scales with the number of textures, not with the content.

## Vulkan on BrowserStack, 2026-12-22

Master (`dbd80267215`) against this branch, two rounds, app and scenarios as above. Master and the branch are level on both GL paths on every device but the Galaxy S22 and Tab A9+, whose GL runs vary by up to a third between rounds with no consistent loss. No crash or lost device, including 40 Vulkan launches on a Pixel 7. Updates per second per widget with 8 feathered widgets, this branch:

| Device | GPU | GL, default | GL, hardware buffers | Vulkan | Vulkan vs GL hardware buffers |
| --- | --- | --- | --- | --- | --- |
| Galaxy S20, Android 10 | Mali-G77 | 8.8 | 7.5 | 11.5 | +54% |
| Galaxy M32, Android 11 | reports Mali-G57 MC3 | 7.8 | 9.5 | 10.5 | +10% |
| Galaxy S22, Android 12 | Xclipse 920 (GL through ANGLE) | 16.9 | 17.2 | 29.9 | 1.7x, at the 30 Hz cap |
| Galaxy S24, Android 16 | Xclipse 940 (GL through ANGLE) | 12.8 | 12.7 | 30.0 | 2.4x, at the 30 Hz cap |
| Pixel 7, Android 13 | Mali-G710 | 14.5 | 14.4 | 20.7 | +43% |
| Pixel 9, Android 16 | Mali-G715 | 17.7 | 20.0 | 25.9 | +30% |
| Galaxy S23, Android 13 | Adreno 740 | 30.0 | 30.0 | 30.0 | equal, at the 30 Hz cap |
| Galaxy Tab A9+, Android 14 | Adreno 619 | 15.4 | 16.4 | 17.0 | +4% |
| Pixel 10, Android 16 | PowerVR DXT-48 | 29.7 | 30.4 | 9.7 | -68% |

The Pixel 10 dropped from 23 since the October run. #16525 (Vulkan tessellation in a compute shader) causes it: on the Pixel 10, builds from the commit before it and from the commit itself run 8 feathered widgets at 22.0 and 9.7 updates per second, and 4 widgets at 36.3 and 41.9. The Pixel 11 went from 39.5 to 37.0 over the same period.

## Flutter against the native Android runtime, 2026-12-22

The 2026-10-06 comparison below, repeated with both apps built from this branch on master `dbd80267215`. Displayed updates per second per widget, mean of three BrowserStack runs.

| Device | Widgets | GL: Flutter / native | Vulkan: Flutter / native |
| --- | --- | --- | --- |
| Pixel 10 | 4 | 48.7 / 48.0 | 42.5 / 42.6 |
| | 8 | 30.4 / 28.0 | 8.8 / 15.5 |
| Pixel 11 | 4 | 59.8 / 55.5 | 59.9 / 58.0 |
| | 8 | 59.9 / 53.8 | 36.9 / 37.2 |
| Pixel 9 | 4 | 24.8 / 18.7 | 33.6 / 19.5 |
| | 8 | 20.0 / 14.3 | 26.0 / 15.2 |
| Galaxy S24, Android 16 | 4 | 14.0 / 13.2 | 30.0 / 29.9 |
| | 8 | 12.7 / 11.6 | 29.9 / 30.2 |

Flutter matches or beats native everywhere except 8 widgets on Vulkan on the Pixel 10. Native dropped there too since October (23.0 to 15.5), but Flutter dropped further; the reason is not known. Flutter runs vary by under 0.5 between rounds, native by up to 7.

## Flutter against the native Android runtime, 2026-10-06

The native runtime's example app with a throwaway activity: the same `rewards.riv` in the same grid (`ceil(sqrt(n))` square columns, `Fit.Contain`), one `Rive` composable and `TextureView` per widget, GL or Vulkan per launch. Both sides count frames displayed: Flutter the pushes it consumed, native the frames each `TextureView` latched. Flutter displayed every frame Rive rendered. Mean of three BrowserStack runs of 25 s per scenario, renderer's default mode; most cells vary by under 1 between runs.

| Device | Widgets | GL: Flutter / native | Vulkan: Flutter / native |
| --- | --- | --- | --- |
| Pixel 10 | 4 | 52.1 / 51.4 | 37.3 / 37.8 |
| | 8 | 31.2 / 31.5 | 22.7 / 23.0 |
| Pixel 11 | 4 | 59.3 / 55.5 | 59.7 / 58.5 |
| | 8 | 59.7 / 55.0 | 39.5 / 39.9 |
| Pixel 9 | 4 | 24.6 / 21.3 | 29.6 / 25.4 |
| | 8 | 20.2 / 14.9 | 22.0 / 15.4 |
| Galaxy S24, Android 16 | 4 | 13.9 / 12.4 | 30.0 / 30.0 |
| | 8 | 12.3 / 10.6 | 30.0 / 30.3 |

Flutter matches or beats the native runtime in every cell, so the hardware buffer handoff adds no cost on either backend. The PowerVR Vulkan gap appears in both, which places it in the renderer.

Graphics memory on a Pixel 8a, fresh launch, mean of three samples after 25 s; GL -> Vulkan, the Vulkan premium in brackets:

| File | Widgets | Flutter | Native runtime |
| --- | --- | --- | --- |
| `rewards.riv` | 1 | 146 -> 164 MB (+18) | 97 -> 131 MB (+34) |
| | 8 | 164 -> 173 MB (+9) | 123 -> 140 MB (+17) |
| `hero.riv` | 1 | 233 -> 355 MB (+122) | 188 -> 323 MB (+135) |
| | 8 | 252 -> 360 MB (+108) | 212 -> 333 MB (+121) |

The native runtime pays the same Vulkan premium or more, so it comes from the renderer: mostly fixed per process and larger for image-heavy files. Flutter's premium shrinks as widgets are added, since a Vulkan texture costs less than a GL one here. Flutter sits 35-50 MB above native on both backends, the same on GL and Vulkan.

## Vulkan soak, 2026-10-05

Pixel 8a, Vulkan unless noted; samples every 30 s. Same process throughout every run, no errors logged.

| Run | Frame rate | Graphics | Open files |
| --- | --- | --- | --- |
| 8 feathered widgets, 45 min | 53-63 | 175-178 MB | 279-283 |
| Never-clearing painter (preserve every frame), 15 min | 56-63 | 177-181 MB | 200-204 |
| Scripted canvas (`ore.riv`), 15 min | 56-63 | 167 MB | 200-203 |
| GL hardware buffers, 8 feathered widgets, 15 min (control) | 55-63 | 165 MB | 290-298 |
| 60 background and foreground cycles | 56-63 after each return | 175 MB at the end | |
| 40 rotations | 63 after the last | | 338 |
| Example app, 50 rounds opening and closing a one-widget page | | 202-209 MB open, 154-157 MB closed, flat from round 3 | |

`hero.riv`, the file behind earlier device-lost reports on the native runtime's Vulkan path (resources freed while a submission still used them), on Vulkan, 2026-10-06. Every run kept its process and logged no Vulkan, Mali or Flutter error:

| Run | Result |
| --- | --- |
| 16 widgets, 3 min | 56 fps, 375 MB |
| 5 min churn every 400 ms: widget count, separate textures against one panel, a page pushed and popped, and every third step the file swapped with `rewards.riv` (200 swaps) | rendering after it, 61 fps |
| 6 widgets moving and scaling (texture recreated about 4 times a second each), 3 min | 57 fps |
| 40 background and foreground cycles, 8 widgets | 63 fps after the last |
| 30 rotations, 8 moving widgets | 42 fps after the last |
| 5 min of all of it at once: churn and file swaps, backgrounding every 25 s, rotation every 9 s, `RUNNING_CRITICAL` memory trim every 40 s | 56 fps after it |

With 4 widgets, Vulkan starts at 361 MB against 242 MB on GL hardware buffers. After 2 minutes of churn and 2 minutes idle, Vulkan sits at 445 MB and GL at 336 MB: both keep a similar amount after churn, and neither grows.

Six widgets moving and scaling continuously (the churn scene) aborted after 9.7 minutes on Vulkan, and GL hardware buffers leak at the same rate: see the `ImageWriter` known issue in `ANDROID_HARDWARE_BUFFERS.md`. The Galaxy Tab A7 Lite, on the GL fallback, ran the same scene for 20 minutes at 12-17 fps (its ceiling for that scene) with 72-77 MB and no growth; it runs Android 13, which does not leak.

## Stress, 2026-09-22

Leaks show as growth, not as a level, so these are worth rerunning after any
change to texture lifetime. On the Tab A7 Lite and Pixel 8a:

| | 4 min churning widget count, mode and route | 45 s idle after | 3 min of a texture created and destroyed ~9 times a second |
| --- | --- | --- | --- |
| Galaxy Tab A7 Lite | 80 MB | 81 MB | 186-191 MB, flat |
| Pixel 8a | 200 MB | 198 MB | 434-491 MB, oscillating, no trend |

Hardware buffer present, 2026-09-23, 8 small widgets, 60 background and
foreground cycles with 1, 3 and 8 second pauses in rotation: no crash, same
process throughout, rendering resumed every cycle, graphics 46-47 MB flat on
the Tab A7 Lite and 154 MB rising to 162 MB by cycle 20 then flat on the
Pixel 8a; a foreground-only control of the same length held 144 MB flat, so
the extra ~18 MB is what backgrounding retains, not growth. Rotation to
landscape and back with 4 widgets: same process, no errors, textures
recreated at the new size.

The same page for 3 minutes on the hardware buffer path (2026-09-23): Pixel
8a 275-307 MB oscillating with no trend, Galaxy Tab A7 Lite 129 MB flat, no errors
on either.

Real-world soak on the hardware buffer path, 2026-09-24 (opt-in build). Every run kept the same process and logged no GL, Flutter or native error lines:

| | Galaxy Tab A7 Lite | Pixel 8a |
| --- | --- | --- |
| Bench app, 4 min churning widget count, mode and route | 74-126 MB, settled at 74 MB | 152-179 MB, no trend |
| Bench app, 8 small widgets for 12-15 min, memory-trim signal every 2 min, screen off and on every 3 min | 45-49 MB in the foreground; each screen cycle left the app behind the keyguard at 40-42 MB and it rendered again at 58-65 fps when the keyguard cleared | 142-145 MB flat at 54-63 fps; trim signals had no effect (screen cycles skipped, the device is fingerprint locked) |
| Example app, 50 rounds opening and closing the Rive Widget, Rive Widget Builder, Rive Panel and Data Binding pages | 102 MB rising to 104.5 MB by round 20, then flat | 188 MB rising to 192.6 MB by round 40, then flat |
| Example app Data Binding page, 60 rounds of setting the energy, bar color and lives bindings from the sheet and firing the Continue trigger | 75 MB flat, every change visible in the widget | 256-259 MB flat after 15 min in the same process, every change visible in the widget |

The memory-trim signal is `am send-trim-memory RUNNING_CRITICAL`; neither device changed graphics memory or frame rate on it.

The last column is the example app's "Memory cleanup test" page. The churn
columns came from a standalone harness that changes the widget count, mode
and route every 400 ms; the example app has no equivalent yet. After heavy
churn, Mali frees deleted textures lazily, so GL memory can sit high for up
to a minute before settling.

## Known gaps

- BrowserStack's Galaxy S22, S23 and S24 ran at 30 Hz, so there is no 120 Hz
  data. Rows capped at 30 show only that nothing regressed.
- The oldest Android on BrowserStack is 10, and every device tested took the OpenGL ES 3 path, so the ES 2 fallback has not run on a real device. The hardware buffer path has run on Android 10 through 14 there and on 13 and 16 locally; no device below API 29 has been tested, so its SDK gate has only been exercised through `debug.rive.gl_ahb=0` on newer devices.
- BrowserStack has no adb shell: no `dumpsys meminfo`, and no way to set the
  `debug.rive.*` switches. The direct-present comparison above used a build
  with the offscreen path turned off by default.
- Vulkan memory on Xclipse and Adreno is unmeasured: BrowserStack gives frame rates only.
- 0.14.11 has no replay counters; its update rate is read from the app's
  frame rate.
