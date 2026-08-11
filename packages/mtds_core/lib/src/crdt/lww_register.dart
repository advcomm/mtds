import 'package:meta/meta.dart';

import '../causal/hlc.dart';

@immutable
class MtdsMutationOrigin {
  const MtdsMutationOrigin({
    required this.opId,
    required this.deviceId,
    required this.deviceSeq,
    required this.hlc,
    this.observed = const [],
  });

  final String opId;
  final String deviceId;
  final int deviceSeq;
  final MtdsHlc hlc;
  final List<String> observed;
}

@immutable
class MtdsLwwRegister {
  const MtdsLwwRegister({required this.value, required this.origin});

  final Object? value;
  final MtdsMutationOrigin origin;

  static MtdsLwwRegister? apply(
    MtdsLwwRegister? state,
    MtdsMutationOrigin origin,
    Object? value, {
    List<String> happensAfter = const [],
  }) {
    final incoming = MtdsLwwRegister(value: value, origin: origin);
    if (state == null) return incoming;

    final incomingObservesCurrent =
        happensAfter.contains(state.origin.opId) ||
            origin.observed.contains(state.origin.opId);
    final currentObservesIncoming =
        state.origin.observed.contains(origin.opId);

    if (incomingObservesCurrent && !currentObservesIncoming) {
      return incoming;
    }
    if (currentObservesIncoming && !incomingObservesCurrent) {
      return state;
    }

    final wins = lwwWins(
      aHlc: origin.hlc,
      aDeviceId: origin.deviceId,
      aOpId: origin.opId,
      bHlc: state.origin.hlc,
      bDeviceId: state.origin.deviceId,
      bOpId: state.origin.opId,
    );
    return wins ? incoming : state;
  }
}
