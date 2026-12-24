import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' show Offset;

import 'package:rive_native/src/pointer_lock.dart';
import 'package:web/web.dart' as web;

// Some browsers, such as Safari on a phone, have no pointer lock.
PointerLockPlatform? makePointerLockPlatform() =>
    web.document.documentElement?.has('requestPointerLock') ?? false
    ? _WebPointerLock()
    : null;

class _WebPointerLock extends PointerLockPlatform {
  bool _listening = false;
  bool _held = false;
  Completer<bool>? _pending;
  Offset _movement = Offset.zero;

  // The page's other elements lock the pointer too, and theirs is not ours.
  web.Element? _element;

  bool get _locked =>
      _element != null && web.document.pointerLockElement == _element;

  @override
  Future<bool> lock() {
    final element =
        web.document.querySelector('flutter-view') ?? web.document.body!;
    final holder = web.document.pointerLockElement;
    if (holder != null && holder != element) {
      // Asking would take the lock from the element that holds it.
      return Future.value(false);
    }
    if (!_listening) {
      _listening = true;
      web.document
        ..addEventListener('pointerlockchange', _lockChanged.toJS)
        ..addEventListener('pointerlockerror', _lockRefused.toJS)
        ..addEventListener('pointermove', _pointerMoved.toJS);
    }
    _held = true;
    _movement = Offset.zero;
    final pending = _pending = Completer<bool>();
    // The events answer: Safari returns no promise to wait on.
    _requestPointerLock(_element = element);
    return pending.future;
  }

  @override
  void unlock() {
    _held = false;
    _answer(false);
    if (_locked) {
      web.document.exitPointerLock();
    }
  }

  @override
  Offset takeMovement() {
    final movement = _movement;
    _movement = Offset.zero;
    return movement;
  }

  void _answer(bool locked) {
    _pending?.complete(locked);
    _pending = null;
  }

  void _lockChanged(web.Event _) {
    if (!_held) {
      // A lock granted after the host gave up on it.
      if (_locked) {
        web.document.exitPointerLock();
      }
    } else if (_locked) {
      _answer(true);
    } else if (_pending != null) {
      _answer(false);
    } else {
      onLost?.call();
    }
  }

  void _lockRefused(web.Event _) => _answer(false);

  // Flutter cancels pointerdown, which silences mousemove through a drag.
  void _pointerMoved(web.PointerEvent event) {
    // A finger on the page is not the locked mouse.
    if (_held && _locked && event.pointerType == 'mouse') {
      _movement += Offset(event.movementX, event.movementY);
    }
  }
}

extension type _Lockable(JSObject _) implements JSObject {
  external JSAny? requestPointerLock();
}

void _requestPointerLock(web.Element element) {
  final answer = _Lockable(element).requestPointerLock();
  if (answer.isA<JSPromise>()) {
    // A refusal arrives as a pointerlockerror event too.
    (answer as JSPromise).toDart.ignore();
  }
}
