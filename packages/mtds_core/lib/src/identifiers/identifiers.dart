import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// 16-byte stable replica identity.
@immutable
class ReplicaId {
  const ReplicaId(this.bytes);

  factory ReplicaId.fromHex(String hex) {
    final cleaned = hex.replaceAll('-', '').toLowerCase();
    if (cleaned.length != 32) {
      throw FormatException('ReplicaId hex must be 32 chars, got ${cleaned.length}');
    }
    final out = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      out[i] = int.parse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return ReplicaId(out);
  }

  factory ReplicaId.fromJson(Object? json) {
    if (json is String) {
      return ReplicaId.fromHex(json);
    }
    if (json is List) {
      return ReplicaId(Uint8List.fromList(json.cast<int>()));
    }
    throw FormatException('Invalid ReplicaId json: $json');
  }

  final Uint8List bytes;

  String toHex({bool dashed = false}) {
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    if (!dashed) return hex;
    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// Wire format is dashed UUID (RFC 4122) for protocol/PostgreSQL compatibility.
  Object toJson() => toHex(dashed: true);

  @override
  bool operator ==(Object other) =>
      other is ReplicaId &&
      other.bytes.length == bytes.length &&
      _bytesEqual(other.bytes, bytes);

  @override
  int get hashCode => Object.hashAll(bytes);

  @override
  String toString() => 'ReplicaId(${toHex(dashed: true)})';

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Monotonic per-replica mutation sequence.
@immutable
extension type const MutationSeq(int value) implements int {
  MutationSeq next() => MutationSeq(value + 1);

  factory MutationSeq.fromJson(Object? json) {
    if (json is int) return MutationSeq(json);
    if (json is num) return MutationSeq(json.toInt());
    throw FormatException('Invalid MutationSeq: $json');
  }

  Object toJson() => value;
}

/// Server-authoritative row version stamp (maps to `mtds_lastupdated_ts`).
///
/// Used for LWW / remove-wins and debugging. **Not** an opaque replication
/// cursor — see [MtdsCursor] / v3 pull for continuation.
@immutable
extension type const ServerVersion(int value) implements int {
  bool operator <(ServerVersion other) => value < other.value;
  bool operator <=(ServerVersion other) => value <= other.value;
  bool operator >(ServerVersion other) => value > other.value;
  bool operator >=(ServerVersion other) => value >= other.value;

  factory ServerVersion.fromJson(Object? json) {
    if (json is int) return ServerVersion(json);
    if (json is num) return ServerVersion(json.toInt());
    throw FormatException('Invalid ServerVersion: $json');
  }

  Object toJson() => value;
}

/// Deterministic JSON encoding for row keys / payloads (canonical key order).
String encodeCanonicalJson(Object? value) {
  return jsonEncode(_canonicalize(value));
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in keys) k: _canonicalize(value[k])};
  }
  if (value is List) {
    return value.map(_canonicalize).toList();
  }
  return value;
}

/// Encode a row key map as UTF-8 canonical JSON bytes for CDC storage.
Uint8List encodeRowKey(Map<String, Object?> key) {
  return Uint8List.fromList(utf8.encode(encodeCanonicalJson(key)));
}

Map<String, Object?> decodeRowKey(List<int> bytes) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map) {
    throw FormatException('Row key must be a JSON object');
  }
  return Map<String, Object?>.from(decoded);
}
