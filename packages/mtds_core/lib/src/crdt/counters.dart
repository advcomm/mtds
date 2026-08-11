import 'package:meta/meta.dart';

@immutable
class MtdsGCounter {
  const MtdsGCounter({
    this.contributions = const {},
    this.appliedOps = const {},
    this.value = 0,
  });

  final Map<String, int> contributions;
  final Set<String> appliedOps;
  final int value;

  MtdsGCounter increment({
    required String opId,
    required String deviceId,
    required int delta,
  }) {
    if (delta < 0) {
      throw ArgumentError('g_counter delta must be non-negative');
    }
    if (appliedOps.contains(opId)) return this;
    final next = Map<String, int>.from(contributions);
    next[deviceId] = (next[deviceId] ?? 0) + delta;
    return MtdsGCounter(
      contributions: next,
      appliedOps: {...appliedOps, opId},
      value: value + delta,
    );
  }
}

@immutable
class MtdsPnCounter {
  const MtdsPnCounter({
    this.positive = 0,
    this.negative = 0,
    this.appliedOps = const {},
  });

  final int positive;
  final int negative;
  final Set<String> appliedOps;

  int get value => positive - negative;

  MtdsPnCounter apply({
    required String opId,
    required bool increment,
    required int delta,
  }) {
    if (delta <= 0) {
      throw ArgumentError('pn_counter delta must be positive');
    }
    if (appliedOps.contains(opId)) return this;
    return MtdsPnCounter(
      positive: positive + (increment ? delta : 0),
      negative: negative + (increment ? 0 : delta),
      appliedOps: {...appliedOps, opId},
    );
  }
}
