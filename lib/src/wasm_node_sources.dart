import 'dart:typed_data';

import 'package:rive_native/rive_native.dart';
import 'package:rive_native/rive_wasm_scripting.dart';

/// The node sources the native node callbacks reach. A source's key rides in
/// the high bits of every id handed to native, so a source can stay lent for
/// as long as a host while others come and go per call, through one set of
/// callbacks. The ids of [nodeRefs] carry [WasmNodeSource.nodeRefBit]
/// instead, above every key, and pass through as they are.
abstract final class WasmNodeSources {
  static const int _idBits = 16;
  static const int _idMask = (1 << _idBits) - 1;
  // Keys stop short of bit 31 so an id stays a positive 32 bit integer on
  // every platform, the web's bitwise operators included.
  static const int _maxKey = (1 << (31 - _idBits)) - 1;

  static final Map<int, WasmNodeSource> _sources = {};
  static int _nextKey = 1;

  /// The stage's NodeRef targets, set by [WasmNodeSource.nodeRefs].
  static WasmNodeSource? nodeRefs;

  /// Lends [source] to native under a new key, 0 when every key is in use.
  static int register(WasmNodeSource source) {
    for (var tries = 0; tries < _maxKey; tries++) {
      final key = _nextKey;
      _nextKey = _nextKey == _maxKey ? 1 : _nextKey + 1;
      if (!_sources.containsKey(key)) {
        _sources[key] = source;
        return key;
      }
    }
    return 0;
  }

  /// Ids under [key] read as none from here on.
  static void unregister(int key) => _sources.remove(key);

  /// The native id of [source]'s [id], 0 for none or one too big to carry.
  static int encode(int key, int id) =>
      key == 0 || id <= 0 || id > _idMask ? 0 : (key << _idBits) | id;

  static bool _isRef(int node) => (node & WasmNodeSource.nodeRefBit) != 0;

  static WasmNodeSource? _sourceOf(int node) =>
      _isRef(node) ? nodeRefs : _sources[node >> _idBits];

  static int _local(int node) => _isRef(node) ? node : node & _idMask;

  // The native id of [id], one [node]'s source handed back.
  static int _sibling(int node, int id) =>
      _isRef(node) ? id : encode(node >> _idBits, id);

  static int resolveRef(int ref) {
    final source = _sourceOf(ref);
    return source == null ? 0 : _sibling(ref, source.resolveRef(_local(ref)));
  }

  static const List<double> _identity = [0, 0, 0, 1, 1];

  static void transform(int node, Float32List out) {
    final source = _sourceOf(node);
    if (source == null) {
      out.setAll(0, _identity);
      return;
    }
    source.transform(_local(node), out);
  }

  static void worldTransform(int node, Float32List out) {
    final source = _sourceOf(node);
    if (source == null) {
      out.setAll(0, Mat2D.identity.values);
      return;
    }
    source.worldTransform(_local(node), out);
  }

  static void set(int node, int field, double v0, double v1) =>
      _sourceOf(node)?.set(_local(node), field, v0, v1);

  static void setWorldTransform(int node, Float32List values) =>
      _sourceOf(node)?.setWorldTransform(_local(node), values);

  static void decompose(int node, Float32List world) =>
      _sourceOf(node)?.decompose(_local(node), world);

  static RenderPath? path(int node) => _sourceOf(node)?.path(_local(node));

  static int parent(int node) {
    final source = _sourceOf(node);
    return source == null ? 0 : _sibling(node, source.parent(_local(node)));
  }

  static List<int> children(int node) {
    final source = _sourceOf(node);
    if (source == null) {
      return const [];
    }
    return [
      for (final child in source.children(_local(node)))
        if (_sibling(node, child) case final id when id != 0) id,
    ];
  }

  static String name(int node) => _sourceOf(node)?.name(_local(node)) ?? '';

  static int find(int node, String name) {
    final source = _sourceOf(node);
    return source == null ? 0 : _sibling(node, source.find(_local(node), name));
  }

  static void artboardMetrics(int node, Float32List out) {
    final source = _sourceOf(node);
    if (source == null) {
      out.fillRange(0, 6, 0);
      return;
    }
    source.artboardMetrics(_local(node), out);
  }

  static void bounds(int node, Float32List out) {
    final source = _sourceOf(node);
    if (source == null) {
      out.fillRange(0, 4, 0);
      return;
    }
    source.bounds(_local(node), out);
  }
}
