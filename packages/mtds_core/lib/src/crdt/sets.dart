import 'package:meta/meta.dart';

import '../causal/hlc.dart';

@immutable
class MtdsOrSet {
  const MtdsOrSet({
    this.elements = const {},
    this.appliedOps = const {},
  });

  /// element → active add tags
  final Map<String, Set<String>> elements;
  final Set<String> appliedOps;

  List<String> get materialized =>
      (elements.keys.where((k) => elements[k]!.isNotEmpty).toList()..sort());

  MtdsOrSet add({
    required String opId,
    required String element,
    required String tag,
  }) {
    if (appliedOps.contains(opId)) return this;
    final next = {
      for (final e in elements.entries) e.key: {...e.value},
    };
    next.putIfAbsent(element, () => <String>{});
    next[element] = {...next[element]!, tag};
    return MtdsOrSet(
      elements: next,
      appliedOps: {...appliedOps, opId},
    );
  }

  MtdsOrSet remove({
    required String opId,
    required String element,
    required List<String> observedTags,
  }) {
    if (appliedOps.contains(opId)) return this;
    final next = {
      for (final e in elements.entries) e.key: {...e.value},
    };
    final tags = next[element];
    if (tags != null) {
      tags.removeAll(observedTags);
      if (tags.isEmpty) {
        next.remove(element);
      }
    }
    return MtdsOrSet(
      elements: next,
      appliedOps: {...appliedOps, opId},
    );
  }
}

@immutable
class MtdsRemoveWinsSet {
  const MtdsRemoveWinsSet({
    this.elements = const {},
    this.removes = const {},
    this.appliedOps = const {},
  });

  final Map<String, Set<String>> elements;
  final Map<String, List<({String opId, MtdsHlc hlc})>> removes;
  final Set<String> appliedOps;

  List<String> get materialized =>
      (elements.keys.where((k) => elements[k]!.isNotEmpty).toList()..sort());

  MtdsRemoveWinsSet add({
    required String opId,
    required String element,
    required String tag,
    MtdsHlc? hlc,
    List<String> observedRemoves = const [],
  }) {
    if (appliedOps.contains(opId)) return this;
    final nextEl = {
      for (final e in elements.entries) e.key: {...e.value},
    };
    final nextRem = {
      for (final e in removes.entries) e.key: [...e.value],
    };
    final outstanding = (nextRem[element] ?? [])
        .where((r) => !observedRemoves.contains(r.opId))
        .toList();
    if (outstanding.isNotEmpty) {
      return MtdsRemoveWinsSet(
        elements: nextEl,
        removes: nextRem,
        appliedOps: {...appliedOps, opId},
      );
    }
    nextRem.remove(element);
    nextEl.putIfAbsent(element, () => <String>{});
    nextEl[element] = {...nextEl[element]!, tag};
    return MtdsRemoveWinsSet(
      elements: nextEl,
      removes: nextRem,
      appliedOps: {...appliedOps, opId},
    );
  }

  MtdsRemoveWinsSet remove({
    required String opId,
    required String element,
    required MtdsHlc hlc,
  }) {
    if (appliedOps.contains(opId)) return this;
    final nextEl = {
      for (final e in elements.entries) e.key: {...e.value},
    };
    final nextRem = {
      for (final e in removes.entries) e.key: [...e.value],
    };
    nextEl.remove(element);
    nextRem[element] = [...(nextRem[element] ?? []), (opId: opId, hlc: hlc)];
    return MtdsRemoveWinsSet(
      elements: nextEl,
      removes: nextRem,
      appliedOps: {...appliedOps, opId},
    );
  }
}
