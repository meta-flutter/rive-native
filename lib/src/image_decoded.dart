import 'package:flutter/foundation.dart';

class _ImageDecodedNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

final _imageDecoded = _ImageDecodedNotifier();

Listenable get imageDecoded => _imageDecoded;

void notifyImageDecoded() => _imageDecoded.notify();
