import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:rive_native/math.dart';
import 'package:rive_native/src/pointer_lock_native.dart'
    if (dart.library.js_interop) 'package:rive_native/src/pointer_lock_web.dart';

/// The platform's pointer lock: it hides the cursor, holds it in place and
/// reports how far the mouse goes meanwhile.
///
/// Rive provides one for macOS, Windows, Linux and the web. Set [instance] to
/// lock the pointer on another platform.
abstract class PointerLockPlatform {
  /// Null where the platform cannot lock the pointer, and every ask is
  /// refused.
  static PointerLockPlatform? instance = makePointerLockPlatform();

  /// Completes with whether the platform locked the pointer.
  Future<bool> lock();

  void unlock();

  /// How far the mouse went since the last call, in logical pixels.
  Offset takeMovement();

  /// Call when the platform takes the lock away.
  VoidCallback? onLost;
}

/// What a [PointerLockHost] serves: a state machine that may want the pointer.
abstract interface class PointerLockTarget {
  /// Says a host can lock the pointer. Until then every ask is refused.
  set canLockPointer(bool value);

  /// The pointer a drag or script wants locked, or null.
  int? get pointerLockWanted;

  /// Answers [pointerLockWanted], or says the platform took the lock away.
  void pointerLockChanged(bool locked);

  /// Moves the locked pointer by [delta] in artboard units.
  void pointerMoveRelative(Vec2D delta, {double? timeStamp, int pointerId});
}

/// Answers a state machine's wish for the pointer with the platform's lock,
/// and moves the machine by the locked pointer once a frame.
class PointerLockHost {
  PointerLockHost({required this.toArtboard, required this.onMove});

  /// Maps a move in logical pixels to artboard units.
  final Vec2D Function(Offset delta) toArtboard;

  /// Called after the locked pointer moved the state machine.
  final VoidCallback onMove;

  // The platform has one pointer to give.
  static PointerLockHost? _holder;

  PointerLockTarget? _prepared;
  PointerLockTarget? _owner;
  int _pointerId = 0;
  Ticker? _ticker;
  AppLifecycleListener? _lifecycle;

  /// The pointer id presses carry while the pointer is locked, else null.
  /// A move is not to be sent meanwhile.
  int? get lockedPointer => _ticker == null ? null : _pointerId;

  /// Call before sending [stateMachine] a pointer event.
  void prepare(PointerLockTarget stateMachine) {
    if (PointerLockPlatform.instance != null &&
        !identical(stateMachine, _prepared)) {
      _prepared = stateMachine;
      stateMachine.canLockPointer = true;
    }
  }

  /// Call after sending [stateMachine] a pointer event. Only a mouse locks.
  void sync(PointerLockTarget stateMachine, {bool fromMouse = true}) {
    final platform = PointerLockPlatform.instance;
    if (platform == null) {
      return;
    }
    final wanted = stateMachine.pointerLockWanted;
    if (_owner != null) {
      if (!identical(_owner, stateMachine)) {
        // The machine this host served was replaced and may be gone.
        _end();
      } else if (wanted == null) {
        _end();
      }
      return;
    }
    if (wanted == null) {
      return;
    }
    if (!fromMouse || _holder != null) {
      stateMachine.pointerLockChanged(false);
      return;
    }
    _holder = this;
    _owner = stateMachine;
    _pointerId = wanted;
    platform.onLost = release;
    platform.lock().then((locked) {
      if (!identical(_owner, stateMachine) || _ticker != null) {
        return;
      }
      if (!locked) {
        release();
        return;
      }
      stateMachine.pointerLockChanged(true);
      _ticker = Ticker(_tick)..start();
      _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
      HardwareKeyboard.instance.addHandler(_keyEvent);
    });
  }

  /// Gives the pointer back and tells the state machine it lost it.
  void release() => _end()?.pointerLockChanged(false);

  /// Gives the pointer back without a word to a state machine that is going
  /// away.
  void dispose() => _end();

  PointerLockTarget? _end() {
    final stateMachine = _owner;
    if (stateMachine == null) {
      return null;
    }
    _owner = null;
    _holder = null;
    if (_ticker != null) {
      _ticker!.dispose();
      _ticker = null;
      _lifecycle!.dispose();
      _lifecycle = null;
      HardwareKeyboard.instance.removeHandler(_keyEvent);
    }
    PointerLockPlatform.instance
      ?..onLost = null
      ..unlock();
    return stateMachine;
  }

  void _tick(Duration _) {
    final stateMachine = _owner!;
    try {
      final delta = PointerLockPlatform.instance?.takeMovement() ?? Offset.zero;
      if (_owner == null) {
        // The platform lost the lock and said so.
        return;
      }
      if (delta != Offset.zero) {
        stateMachine.pointerMoveRelative(
          toArtboard(delta),
          pointerId: _pointerId,
        );
        onMove();
      }
      // A script lets go whenever it likes, not only on a pointer event.
      sync(stateMachine);
    } catch (_) {
      // A state machine that throws must not keep the cursor hidden.
      dispose();
      rethrow;
    }
  }

  bool _keyEvent(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      release();
    }
    return false;
  }

  void _lifecycleChanged(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      release();
    }
  }
}
