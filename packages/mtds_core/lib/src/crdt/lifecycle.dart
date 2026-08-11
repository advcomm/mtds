import 'package:meta/meta.dart';

import '../causal/hlc.dart';

@immutable
class MtdsLifecycleState {
  const MtdsLifecycleState({
    this.deleted = false,
    this.generation = 1,
    this.lastOpId,
    this.lastHlc,
    this.staleRejected = false,
  });

  final bool deleted;
  final int generation;
  final String? lastOpId;
  final MtdsHlc? lastHlc;
  final bool staleRejected;
}

enum MtdsLifecycleKind { update, delete, restore }

MtdsLifecycleState applyLifecycle({
  required MtdsLifecycleState state,
  required String opId,
  required MtdsLifecycleKind kind,
  required int generation,
  required MtdsHlc hlc,
}) {
  if (kind == MtdsLifecycleKind.update && generation < state.generation) {
    return MtdsLifecycleState(
      deleted: state.deleted,
      generation: state.generation,
      lastOpId: state.lastOpId,
      lastHlc: state.lastHlc,
      staleRejected: true,
    );
  }
  if (kind == MtdsLifecycleKind.update &&
      state.deleted &&
      generation <= state.generation) {
    return MtdsLifecycleState(
      deleted: true,
      generation: state.generation,
      lastOpId: state.lastOpId,
      lastHlc: state.lastHlc,
      staleRejected: true,
    );
  }
  if (kind == MtdsLifecycleKind.delete) {
    if (generation < state.generation) {
      return MtdsLifecycleState(
        deleted: state.deleted,
        generation: state.generation,
        lastOpId: state.lastOpId,
        lastHlc: state.lastHlc,
        staleRejected: true,
      );
    }
    return MtdsLifecycleState(
      deleted: true,
      generation: generation,
      lastOpId: opId,
      lastHlc: hlc,
    );
  }
  if (kind == MtdsLifecycleKind.restore) {
    final gen = state.generation > generation ? state.generation : generation;
    return MtdsLifecycleState(
      deleted: false,
      generation: gen + 1,
      lastOpId: opId,
      lastHlc: hlc,
    );
  }
  if (state.deleted) {
    return MtdsLifecycleState(
      deleted: true,
      generation: state.generation,
      lastOpId: state.lastOpId,
      lastHlc: state.lastHlc,
      staleRejected: true,
    );
  }
  return MtdsLifecycleState(
    deleted: false,
    generation: state.generation,
    lastOpId: opId,
    lastHlc: hlc,
  );
}
