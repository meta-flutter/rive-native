// ignore_for_file: invalid_export_of_internal_element

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' hide Key;
import 'package:flutter/widgets.dart' as flutter show Key;
import 'package:meta/meta.dart' show useResult;
import 'package:rive_native/platform.dart' as rive_platform;
import 'package:rive_native/rive_native.dart';

import 'src/image_decoded.dart' as image_decoded;
import 'src/rive_native_ffi.dart'
    if (dart.library.js_interop) 'src/rive_native_web.dart';

export 'src/draw_optimization.dart';
export 'src/render_resolution.dart';
export 'src/rive.dart' hide RiveProfiler;
export 'src/rive_renderer.dart';
export 'package:rive_native/math.dart';
export 'package:rive_native/scroll.dart';
export 'src/rive_artboard_layout.dart';
export 'src/rive_ticker_aware_painter.dart';
export 'src/rive_widget.dart';
export 'src/rive_focus_widget.dart';
export 'src/rive_hit_test.dart';
export 'src/pointer_lock.dart';
export 'src/rive_semantics.dart';
export 'src/defaults.dart';
export 'src/scripting_flavor.dart';
export 'rive_audio.dart' show AudioSource;
export 'rive_text.dart' show Font, TextLanguages;

/// Base class for a Rive painter.
///
/// This is used to notify listeners when the painter changes.
///
/// Optional pointer event handling can be enabled with the
/// [PainterPointerEventMixin].
abstract base class RivePainter extends ChangeNotifier {
  RivePainter();

  /// Whether the animation ticker is currently active.
  ///
  /// This method can be overridden by subclasses to provide custom ticker state
  /// logic. By default, returns false as the base implementation doesn't have
  /// direct access to the ticker.
  ///
  /// Subclasses that need ticker state should override this method and maintain
  /// a reference to their associated render box or ticker.
  bool get isTickerActive => false;

  /// Creates a new [SingleAnimationPainter] instance.
  ///
  /// - [animationName] is the name of the animation to play.
  /// - [fit] determines how the artboard is scaled to fit its container.
  /// - [alignment] determines how the artboard is positioned within its container.
  static SingleAnimationPainter animation(
    String animationName, {
    Fit fit = RiveDefaults.fit,
    Alignment alignment = RiveDefaults.alignment,
  }) =>
      SingleAnimationPainter(
        animationName,
        fit: fit,
        alignment: alignment,
      );

  /// Creates a new [StateMachinePainter] instance.
  ///
  /// - [stateMachineName] is the name of the state machine to use. If null, the
  /// default state machine will be used.
  /// - [fit] determines how the artboard is scaled to fit its container.
  /// - [alignment] determines how the artboard is positioned within its
  /// container.
  /// - [withStateMachine] is an optional callback that will be called with the.
  /// - [hitTestBehavior] determines how the state machine handles pointer events.
  /// - [cursor] determines the cursor to display when the pointer is over the
  /// state machine.
  static StateMachinePainter stateMachine({
    String? stateMachineName,
    Fit fit = RiveDefaults.fit,
    Alignment alignment = RiveDefaults.alignment,
    void Function(StateMachine)? withStateMachine,
    RiveHitTestBehavior hitTestBehavior = RiveDefaults.hitTestBehaviour,
    MouseCursor cursor = RiveDefaults.mouseCursor,
  }) =>
      StateMachinePainter(
        stateMachineName: stateMachineName,
        withStateMachine: withStateMachine,
        fit: fit,
        alignment: alignment,
        hitTestBehavior: hitTestBehavior,
        cursor: cursor,
      );
}

/// A painting context passed to a Rive RenderTexture widget which will invoke
/// the paint method as necessary to paint into the texture with a Rive
/// renderer.
///
/// The `paint` method will be invoked to paint the texture.
///
/// Override the `background` property to set the desired background color.
///
/// Override the `clear` property to `false` to skip clearing the texture before
/// painting.
///
/// Optionally override `paintCanvas` to use Flutter's native renderer
/// to draw into the widget's RenderBox on top of Rive's texture.
///
/// The `textureChanged` method will be invoked when the texture is created.
abstract base class RenderTexturePainter extends RivePainter {
  bool get clear => true;
  Color get background;

  /// The factory the painted content was made with, so the texture can
  /// attach its recording session - a sessionless texture draws nothing on
  /// native. Defaults to [Factory.rive], which is correct for content
  /// decoded and created on it. Override with the decoded file's
  /// [File.riveFactory] when content records elsewhere - on web that opts
  /// the texture into the per-file session worker path (single-file
  /// content only; sessionless web textures render through the immediate
  /// fallback) - or with null when the session is managed manually.
  Factory? get riveFactory => Factory.rive;

  /// Advances the content by [elapsedSeconds] and returns whether it wants
  /// another frame. The render object calls this once per frame, before it
  /// decides whether to [paint].
  bool advance(double elapsedSeconds);

  /// Whether the last [advance] changed what [paint] draws. While false, the
  /// render object may skip the draw and keep showing the last frame.
  bool get needsPaint => true;

  /// Draws the current state into [texture]. Does not advance.
  void paint(RenderTexture texture, double devicePixelRatio, Size size);

  bool get paintsCanvas => false;
  bool get needsClip => false;
  void paintCanvas(Canvas canvas, Offset offset, Size size) {}
  void textureChanged() {}

}

abstract base class RenderTexture {
  int get textureId;
  dynamic get nativeTexture;
  Widget widget({
    RenderTexturePainter? painter,
    RenderResolution resolution = RenderResolution.defaultValue,
    flutter.Key? key,
  });
  void dispose();

  bool clear(Color color, [bool write = true]);
  bool flush(double devicePixelRatio);

  /// Attach a recording session. Pass null to detach; a detached texture
  /// draws nothing, deferred is the only mode.
  void useDeferredSession(Factory? session) {}

  /// Whether frames flushed from now on render with inkbleed (shrinkbleed):
  /// depthStencil with analytic antialiasing, paths inset so they keep their
  /// size, and each paint free to bleed back out by its
  /// [RenderPaint.inkbleed]. Canvas content drawn in those frames matches.
  /// Does nothing unless [canInkbleed].
  bool get inkbleed => false;
  set inkbleed(bool value) {}

  /// Whether this texture can render with [inkbleed]. The Apple, Windows and
  /// Linux textures always can; on web, only one made with
  /// `RiveNative.makeRenderTexture(canInkbleed: true)`. Even then a browser
  /// whose canvas lacks the depth and stencil quietly renders without it.
  bool get canInkbleed => false;

  /// Set while paused so the driver skips recording, since the session
  /// stream would otherwise grow unboundedly with nothing draining.
  bool get deferredPaused => false;

  /// Whether the replay worker can take another frame. The driver skips
  /// recording when false, pacing the producer without blocking.
  bool get canAcceptDeferredFrame => true;

  /// Whether the attached session's replay still needs frames: WebGL shader
  /// builds, a held frame's redraw, or GL cleanup.
  bool get needsFrames => false;

  /// Whether the texture's backing is on screen with a real size. A frame
  /// recorded before then replays with no screen to present to.
  bool get hasVisibleBacking => true;

  int get actualWidth;
  int get actualHeight;

  /// The per-axis scale from a logical [size] to this texture's actual pixel
  /// size, so painters fill the real texture even while it lags the widget size
  /// mid-resize. Falls back to [fallbackX]/[fallbackY] when there's no size yet.
  (double, double) actualScale(
    Size size, {
    required double fallbackX,
    required double fallbackY,
  }) {
    final texW = actualWidth.toDouble();
    final texH = actualHeight.toDouble();
    final sx = (texW > 0 && size.width > 0) ? texW / size.width : fallbackX;
    final sy = (texH > 0 && size.height > 0) ? texH / size.height : fallbackY;
    return (sx, sy);
  }

  bool needsResize(int width, int height);
  Future<void> makeRenderTexture(int width, int height);

  bool get isReady;
  bool get isDisposed;
  Renderer get renderer;

  Future<ui.Image> toImage();

  /// Fires when a browser image decode lands, so a painter showing a still
  /// frame drawn without the image redraws. Never fires on native.
  static Listenable get imageDecoded => image_decoded.imageDecoded;

  void Function()? _textureChangedCallback;

  @Deprecated(
    'Use addTextureChangedListener / removeTextureChangedListener instead. '
    'A single setter cannot support multiple painters sharing one texture.',
  )
  set onTextureChanged(void Function()? callback) {
    _textureChangedCallback = callback;
  }

  final _textureChangedListeners = <void Function()>[];

  /// Adds a listener called when the underlying texture is (re)created, so
  /// multiple painters sharing one texture can each redraw into it. Remove with
  /// [removeTextureChangedListener].
  void addTextureChangedListener(void Function() callback) {
    _textureChangedListeners.add(callback);
  }

  /// Removes a listener previously added with [addTextureChangedListener].
  void removeTextureChangedListener(void Function() callback) {
    _textureChangedListeners.remove(callback);
  }

  /// Removes every texture-changed listener, including the deprecated
  /// [onTextureChanged] callback. Call from [dispose].
  void removeAllTextureChangedListeners() {
    _textureChangedListeners.clear();
    _textureChangedCallback = null;
  }

  /// Notifies every registered listener (and the deprecated single callback)
  /// that the underlying texture changed.
  void textureChanged() {
    // Iterate a copy so a listener can safely add/remove during the callback.
    for (final listener in _textureChangedListeners.toList()) {
      listener();
    }
    _textureChangedCallback?.call();
  }
}

final class UnimplementedRenderTexture extends RenderTexture {
  @override
  bool clear(Color color, [bool write = true]) {
    return true;
  }

  @override
  void dispose() {
    throw UnimplementedError();
  }

  @override
  bool flush(double devicePixelRatio) {
    throw UnimplementedError();
  }

  @override
  bool get isDisposed => throw UnimplementedError();

  @override
  bool get isReady => throw UnimplementedError();

  @override
  get nativeTexture => throw UnimplementedError();

  @override
  Renderer get renderer => throw UnimplementedError();

  @override
  Future<ui.Image> toImage() {
    throw UnimplementedError();
  }

  @override
  Widget widget({
    RenderTexturePainter? painter,
    RenderResolution resolution = RenderResolution.defaultValue,
    flutter.Key? key,
  }) {
    throw UnimplementedError();
  }

  @override
  int get actualHeight => throw UnimplementedError();

  @override
  int get actualWidth => throw UnimplementedError();

  @override
  Future<void> makeRenderTexture(int width, int height) {
    throw UnimplementedError();
  }

  @override
  bool needsResize(int width, int height) {
    throw UnimplementedError();
  }

  @override
  int get textureId => throw UnimplementedError();
}

/// What was known when a render texture's GPU context was lost, passed to
/// [RiveNative.onRenderContextLost].
final class RenderContextLoss {
  /// Whether the context belonged to the replay worker rather than the page.
  final bool onWorker;

  /// The state of the page when the loss was found, for telling the causes
  /// apart: how many contexts were live and how many of them were lost, how
  /// many were older than this one, its age and size, whether the page was
  /// visible and when it last was not, and the GPU. Keys are stable; values
  /// are for logs and telemetry.
  final Map<String, String> details;

  const RenderContextLoss({required this.onWorker, required this.details});

  @override
  String toString() =>
      'RenderContextLoss(${onWorker ? 'worker' : 'main'}, $details)';
}

/// The outcome of [RiveNative.init].
sealed class RiveNativeInit {
  const RiveNativeInit();
}

/// Rive is ready, with both [Factory.rive] and [Factory.flutter].
final class RiveNativeReady extends RiveNativeInit {
  const RiveNativeReady();
}

/// Rive is ready, but this device has no Rive renderer: [Factory.rive] decodes
/// nothing and [Factory.flutter] must be used instead.
final class RiveRendererUnavailable extends RiveNativeInit {
  /// Why the renderer is unavailable, for logs and telemetry.
  final String reason;
  const RiveRendererUnavailable(this.reason);

  @override
  String toString() => 'RiveRendererUnavailable($reason)';
}

/// Rive could not start. Nothing that decodes or draws works, and the next
/// [RiveNative.init] call tries again.
final class RiveNativeInitFailed extends RiveNativeInit {
  /// The cause and how to fix it.
  final String message;

  /// The error that stopped initialization.
  final Object error;

  /// Where [error] was thrown.
  final StackTrace stackTrace;

  const RiveNativeInitFailed(this.message, this.error, this.stackTrace);

  @override
  String toString() => 'RiveNativeInitFailed($message)';
}

/// GPU backend the Rive renderer uses on Android. Ignored elsewhere.
enum RiveAndroidRenderBackend {
  /// OpenGL ES, the default.
  opengl,

  /// Vulkan, on Android 10 and later. Falls back to OpenGL ES where Vulkan or
  /// its hardware buffer support is unavailable.
  ///
  /// Experimental. The fallback covers a driver that reports a failure, not one
  /// that crashes, and a GPU device lost while running stops Rive from drawing
  /// until the app restarts. Test on the devices you support.
  vulkan,
}

abstract class RiveNative {
  static late RiveNative instance;
  static Future<RiveNativeInit>? _init;
  static bool _isInitialized = false;

  /// Whether a call to [init] has completed with [RiveNativeReady] or
  /// [RiveRendererUnavailable].
  static bool get isInitialized => _isInitialized;

  /// Whether the app asked for Android textures to be handed to Flutter as
  /// hardware buffers, as decided by the first [init] call. It is the
  /// request, not the outcome: a device below API 29 or one whose GL
  /// context cannot import hardware buffers takes the Surface path with this
  /// still true, and it is meaningless off Android.
  static bool get androidHardwareBuffers => _androidHardwareBuffers ?? false;
  static bool? _androidHardwareBuffers;

  /// The Android backend the app asked for, as decided by the first [init]
  /// call. It is the request, not the outcome; see
  /// `RiveNative.instance.androidRenderBackend` for what runs.
  static RiveAndroidRenderBackend get androidBackend =>
      _androidBackend ?? RiveAndroidRenderBackend.opengl;
  static RiveAndroidRenderBackend? _androidBackend;

  /// Creates the platform implementation. Tests replace it to make
  /// initialization fail.
  @visibleForTesting
  static Future<RiveNative> Function() debugMakeRiveNative = makeRiveNative;

  /// Starts Rive. Completes once Rive is ready or has failed, and never throws.
  /// Handle each [RiveNativeInit] case: on [RiveRendererUnavailable] use
  /// [Factory.flutter]; on [RiveNativeInitFailed] Rive cannot be used, and a
  /// later call tries again. Once ready, later calls return the same result.
  ///
  /// [androidHardwareBuffers] opts Android in to rendering each texture
  /// straight into hardware buffers that Flutter samples directly, instead
  /// of through a Surface. Available on API 29 and up; devices that cannot
  /// take the path keep the Surface one. Off by default: opt in per app,
  /// and opt out again by not setting it, with no other code change.
  /// [androidBackend] picks the GPU backend; Vulkan always presents through
  /// hardware buffers, whatever [androidHardwareBuffers] says. The first
  /// call decides both; the runtime calls [init] again internally without
  /// arguments, and those calls do not change them.
  // Async so each caller awaits in its own zone: a future from another
  // test's fake-async zone never completes in this one.
  @useResult
  static Future<RiveNativeInit> init({
    bool androidHardwareBuffers = false,
    RiveAndroidRenderBackend androidBackend = RiveAndroidRenderBackend.opengl,
  }) async {
    _androidHardwareBuffers ??= androidHardwareBuffers;
    _androidBackend ??= androidBackend;
    return _init ??= _initialize().then((result) {
      // A failure is not kept: the next call tries again.
      if (result is RiveNativeInitFailed) {
        _init = null;
      }
      return result;
    });
  }

  static Future<RiveNativeInit> _initialize() async {
    try {
      final riveNative = await debugMakeRiveNative();
      instance = riveNative;
      Font.initialize();
      // Text without a language of its own shapes with the device's.
      TextLanguages.followPlatformLocales();
      _isInitialized = true;
      final reason = riveNative.riveRendererUnavailableReason;
      if (reason == null) {
        return const RiveNativeReady();
      }
      // Published libraries have no headless renderer, so every app test run
      // lands here; the result still carries the reason.
      if (!rive_platform.Platform.instance.isTesting) {
        debugPrint('Rive renderer unavailable: $reason. '
            'Factory.rive will not decode files; use Factory.flutter instead.');
      }
      return RiveRendererUnavailable(reason);
    } catch (error, stackTrace) {
      final message = 'Rive could not initialize: $error\n'
          '${initFailureHint()}\n'
          'See https://rive.app/docs/runtimes/flutter/rive-native#troubleshooting';
      debugPrint(message);
      return RiveNativeInitFailed(message, error, stackTrace);
    }
  }

  /// Why [Factory.rive] cannot be used on this device, or null when it can.
  @protected
  String? get riveRendererUnavailableReason => null;

  /// Set [deferred] when the caller already knows the texture will be driven
  /// by a recording session. On web that lets it reuse a canvas the replay
  /// worker already holds, instead of stranding one worker WebGL context per
  /// widget lifecycle. Ignored elsewhere.
  ///
  /// Set [canInkbleed] when the texture may render with
  /// [RenderTexture.inkbleed]. Only web needs to know up front: a WebGL
  /// canvas can't change how it was made, and inkbleed needs one that is
  /// single sampled with its own depth and stencil, where MSAA would
  /// otherwise be used. Its frames without inkbleed then pay for MSAA in an
  /// offscreen buffer, so only ask for it where inkbleed is likely. Ignored
  /// elsewhere, whose textures can always inkbleed.
  RenderTexture makeRenderTexture({
    bool deferred = false,
    bool canInkbleed = false,
  });

  /// The Android backend in use after [init]: the one asked for, or OpenGL ES
  /// where Vulkan was unavailable. Null off Android, and when the Rive
  /// renderer could not be initialized.
  RiveAndroidRenderBackend? get androidRenderBackend => null;

  /// A texture that renders immediately through the headless context and
  /// reads pixels straight off the GPU, for baking rive content to images.
  /// Content must decode with [headlessRiveFactory]. Null where the build
  /// has no headless support (web, flutter runtime libraries).
  RenderTexture? makeHeadlessRenderTexture() => null;

  /// The factory content must decode with to draw into headless textures;
  /// null whenever [makeHeadlessRenderTexture] is.
  Factory? get headlessRiveFactory => null;

  /// Releases cached rendering resources retained for reuse. Safe to call
  /// when no Rive content is on screen; resources are recreated on demand.
  /// May be a no-op on platforms that cache nothing.
  void releaseRenderResources() {}

  /// Display pixel ratio for meshed Component rasters. Process-wide.
  void setRasterDisplayScale(double scale) {}

  /// When true, logs render-texture lifecycle events — create, pool reuse,
  /// release and why — to the console, with live WebGL context counts.
  /// Debug aid; web only.
  static bool debugRenderTextureLogging = false;

  /// Called once for each render texture whose GPU context is lost while it
  /// is in use, so an app can report it. The texture stops being
  /// [RenderTexture.isReady] and draws nothing from then on; dispose it and
  /// make another to draw again. Web only: a browser takes WebGL contexts
  /// away when a page holds too many, when the GPU resets, and from
  /// background tabs.
  static void Function(RenderContextLoss loss)? onRenderContextLost;

  /// How many parts a script's parallel call gets on a web page that runs
  /// the build with threads: the page's thread and one worker thread for
  /// each other part. 1 turns parallel calls off, and null leaves the
  /// default of one part per core, up to 8. Set it before the first file
  /// loads. Web only; native platforms size calls to their fast cores.
  static int? parallelParts;
}
