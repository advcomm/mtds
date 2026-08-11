import 'package:meta/meta.dart';

import '../causal/hlc.dart';

@immutable
class MtdsMapPathMeta {
  const MtdsMapPathMeta({
    required this.hlc,
    required this.deviceId,
    required this.opId,
    this.tombstone = false,
  });

  final MtdsHlc hlc;
  final String deviceId;
  final String opId;
  final bool tombstone;
}

@immutable
class MtdsMapCrdt {
  const MtdsMapCrdt({
    this.value = const {},
    this.meta = const {},
  });

  final Map<String, Object?> value;
  final Map<String, MtdsMapPathMeta> meta;

  MtdsMapCrdt apply({
    required String opId,
    required String path,
    required bool remove,
    Object? fieldValue,
    required MtdsHlc hlc,
    required String deviceId,
  }) {
    final incoming = MtdsMapPathMeta(
      hlc: hlc,
      deviceId: deviceId,
      opId: opId,
      tombstone: remove,
    );
    final existing = meta[path];
    if (existing != null) {
      final wins = lwwWins(
        aHlc: incoming.hlc,
        aDeviceId: incoming.deviceId,
        aOpId: incoming.opId,
        bHlc: existing.hlc,
        bDeviceId: existing.deviceId,
        bOpId: existing.opId,
      );
      if (!wins) return this;
    }
    final nextMeta = Map<String, MtdsMapPathMeta>.from(meta)..[path] = incoming;
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    final nextValue = _deepCopy(value);
    if (remove) {
      _removeAt(nextValue, parts);
    } else {
      _setAt(nextValue, parts, fieldValue);
    }
    return MtdsMapCrdt(value: nextValue, meta: nextMeta);
  }
}

Map<String, Object?> _deepCopy(Map<String, Object?> src) {
  final out = <String, Object?>{};
  for (final e in src.entries) {
    final v = e.value;
    if (v is Map<String, Object?>) {
      out[e.key] = _deepCopy(v);
    } else if (v is Map) {
      out[e.key] = _deepCopy(Map<String, Object?>.from(v));
    } else {
      out[e.key] = v;
    }
  }
  return out;
}

void _setAt(Map<String, Object?> root, List<String> parts, Object? value) {
  var cur = root;
  for (var i = 0; i < parts.length - 1; i++) {
    final p = parts[i];
    final next = cur[p];
    if (next is! Map<String, Object?>) {
      cur[p] = <String, Object?>{};
    }
    cur = cur[p]! as Map<String, Object?>;
  }
  cur[parts.last] = value;
}

void _removeAt(Map<String, Object?> root, List<String> parts) {
  var cur = root;
  final stack = <({Map<String, Object?> obj, String key})>[];
  for (var i = 0; i < parts.length - 1; i++) {
    final p = parts[i];
    final next = cur[p];
    if (next is! Map<String, Object?>) return;
    stack.add((obj: cur, key: p));
    cur = next;
  }
  cur.remove(parts.last);
  for (var i = stack.length - 1; i >= 0; i--) {
    final frame = stack[i];
    final child = frame.obj[frame.key];
    if (child is Map && child.isEmpty) {
      frame.obj.remove(frame.key);
    } else {
      break;
    }
  }
}
