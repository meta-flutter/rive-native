import 'dart:math' as math;
import 'dart:ui';

class WheelMomentumDetector {
  double _lastTime = double.negativeInfinity;
  Offset _lastDelta = Offset.zero;
  double _base = 0;
  double _peak = 0;
  int _falls = 0;
  int _rises = 0;
  double _heldSince = 0;
  bool _momentum = false;

  void reset() {
    _lastTime = double.negativeInfinity;
    _momentum = false;
  }

  bool isMomentum(Offset delta, double time) {
    // Each axis rounds on its own, so use the larger one as in rive.js.
    final size = math.max(delta.dx.abs(), delta.dy.abs());
    final newGesture =
        time - _lastTime > 100 ||
        delta.dx * _lastDelta.dx + delta.dy * _lastDelta.dy < 0;
    _lastTime = time;
    _lastDelta = delta;
    if (newGesture) {
      _restart(size, time);
      return false;
    }
    if (size > _base + 1) {
      // One rise can be two merged events, so require two to mean fingers.
      if (++_rises >= 2) {
        _restart(size, time);
      }
      return _momentum;
    }
    _rises = 0;
    final longestHold = 2500 / size;
    if (size < _base) {
      _falls++;
      _base = size;
      _heldSince = time;
    } else if (time - _heldSince > math.max(50, longestHold)) {
      _restart(size, time);
    }
    if (_falls >= 3 && size <= _peak - math.max(2, 0.15 * _peak)) {
      _momentum = true;
    }
    return _momentum;
  }

  void _restart(double size, double time) {
    _base = _peak = size;
    _falls = _rises = 0;
    _heldSince = time;
    _momentum = false;
  }
}
