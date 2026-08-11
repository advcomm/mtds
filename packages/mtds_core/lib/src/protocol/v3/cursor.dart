import 'package:meta/meta.dart';

/// Opaque server-issued replication cursor.
///
/// Clients may receive, persist, and send this value back. They MUST NOT
/// parse fields, perform arithmetic, derive ordering, or construct cursors.
@immutable
final class MtdsCursor {
  const MtdsCursor._(this.value);

  /// Wrap a server-issued opaque token. Prefer [MtdsCursor.tryParse] for input.
  factory MtdsCursor.fromTrustedValue(String value) {
    if (value.isEmpty) {
      throw ArgumentError.value(value, 'value', 'cursor must be non-empty');
    }
    return MtdsCursor._(value);
  }

  /// Accept a wire/token string when non-empty; otherwise null (bootstrap).
  static MtdsCursor? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return MtdsCursor._(raw);
  }

  /// Opaque token exactly as issued by the MTDS server.
  final String value;

  /// Exact equality only — no ordering semantics.
  @override
  bool operator ==(Object other) => other is MtdsCursor && other.value == value;

  @override
  int get hashCode => value.hashCode;

  Object toJson() => value;

  @override
  String toString() => 'MtdsCursor(<opaque len=${value.length}>)';
}

/// Default subscription covering all replicated tenant data for a client.
const String kMtdsDefaultSubscriptionId = 'default';
