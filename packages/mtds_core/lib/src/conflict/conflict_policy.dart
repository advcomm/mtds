import 'package:meta/meta.dart';

/// Conflict resolution policy identifier for a table.
enum ConflictPolicyKind {
  /// Last-writer-wins by server version (V1 default, remove-wins for deletes).
  lastWriterWins,

  /// Placeholder for future CRDT policies.
  crdt,
}

/// Abstraction for future conflict resolution (LWW today, CRDTs later).
@immutable
abstract interface class ConflictPolicy {
  ConflictPolicyKind get kind;
  String get name;
}

/// Server-version LWW with remove-wins deletes.
@immutable
class LastWriterWinsPolicy implements ConflictPolicy {
  const LastWriterWinsPolicy({this.removeWins = true});

  final bool removeWins;

  @override
  ConflictPolicyKind get kind => ConflictPolicyKind.lastWriterWins;

  @override
  String get name => removeWins ? 'lww-remove-wins' : 'lww';
}

/// Marker interface for future CRDT merge policies.
@immutable
abstract interface class CrdtConflictPolicy implements ConflictPolicy {
  @override
  ConflictPolicyKind get kind => ConflictPolicyKind.crdt;
}

/// Per-table conflict configuration placeholder.
@immutable
class TableConflictConfig {
  const TableConflictConfig({
    this.policy = const LastWriterWinsPolicy(),
  });

  final ConflictPolicy policy;
}
