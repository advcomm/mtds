/// Hybrid Logical Clock for MTDS causal metadata.
///
/// Wire form: `{ "physicalNs": "<decimal string>", "logical": <int> }`
/// physicalNs is a string because nanosecond timestamps exceed JS/Dart
/// fixed-width float precision when encoded as JSON numbers.
library;

import 'package:meta/meta.dart';

@immutable
class MtdsHlc implements Comparable<MtdsHlc> {
  const MtdsHlc({required this.physicalNs, required this.logical})
      : assert(logical >= 0);

  factory MtdsHlc.parse(Map<String, Object?> json) {
    final physical = json['physicalNs'] ?? json['physical_ns'];
    final logical = json['logical'];
    if (physical == null || logical == null) {
      throw FormatException('HLC requires physicalNs and logical');
    }
    return MtdsHlc(
      physicalNs: BigInt.parse(physical.toString()),
      logical: (logical as num).toInt(),
    );
  }

  factory MtdsHlc.zero() => MtdsHlc(physicalNs: BigInt.zero, logical: 0);

  final BigInt physicalNs;
  final int logical;

  Map<String, Object?> toJson() => {
        'physicalNs': physicalNs.toString(),
        'logical': logical,
      };

  @override
  int compareTo(MtdsHlc other) {
    final p = physicalNs.compareTo(other.physicalNs);
    if (p < 0) return -1;
    if (p > 0) return 1;
    if (logical < other.logical) return -1;
    if (logical > other.logical) return 1;
    return 0;
  }

  bool operator <(MtdsHlc other) => compareTo(other) < 0;
  bool operator >(MtdsHlc other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is MtdsHlc &&
      physicalNs == other.physicalNs &&
      logical == other.logical;

  @override
  int get hashCode => Object.hash(physicalNs, logical);

  @override
  String toString() => 'MtdsHlc($physicalNs,$logical)';
}

/// Advance local HLC using local wall-clock nanoseconds.
MtdsHlc tickHlc(MtdsHlc local, BigInt wallNs) {
  if (wallNs > local.physicalNs) {
    return MtdsHlc(physicalNs: wallNs, logical: 0);
  }
  return MtdsHlc(physicalNs: local.physicalNs, logical: local.logical + 1);
}

/// Merge remote observation into local HLC.
MtdsHlc mergeHlc(MtdsHlc local, MtdsHlc remote, BigInt wallNs) {
  var maxP = local.physicalNs;
  if (remote.physicalNs > maxP) maxP = remote.physicalNs;
  if (wallNs > maxP) maxP = wallNs;

  if (maxP > local.physicalNs && maxP > remote.physicalNs) {
    return MtdsHlc(physicalNs: maxP, logical: 0);
  }
  if (local.physicalNs == remote.physicalNs && local.physicalNs == maxP) {
    final logical = local.logical > remote.logical
        ? local.logical + 1
        : remote.logical + 1;
    return MtdsHlc(physicalNs: maxP, logical: logical);
  }
  if (local.physicalNs == maxP) {
    return MtdsHlc(physicalNs: maxP, logical: local.logical + 1);
  }
  return MtdsHlc(physicalNs: maxP, logical: remote.logical + 1);
}

class ServerHlcMergeResult {
  const ServerHlcMergeResult({required this.hlc, required this.skewCapped});
  final MtdsHlc hlc;
  final bool skewCapped;
}

/// Authoritative server merge with client clock-skew bounding.
ServerHlcMergeResult mergeServerHlc({
  required MtdsHlc server,
  required MtdsHlc client,
  required BigInt wallNs,
  required BigInt maxSkewNs,
}) {
  final cap = wallNs + maxSkewNs;
  var skewCapped = false;
  var effective = client;
  if (client.physicalNs > cap) {
    skewCapped = true;
    effective = MtdsHlc(physicalNs: cap, logical: client.logical);
  }
  return ServerHlcMergeResult(
    hlc: mergeHlc(server, effective, wallNs),
    skewCapped: skewCapped,
  );
}

/// Total-order LWW winner: HLC, then deviceId, then opId.
bool lwwWins({
  required MtdsHlc aHlc,
  required String aDeviceId,
  required String aOpId,
  required MtdsHlc bHlc,
  required String bDeviceId,
  required String bOpId,
}) {
  final c = aHlc.compareTo(bHlc);
  if (c != 0) return c > 0;
  final d = aDeviceId.compareTo(bDeviceId);
  if (d != 0) return d > 0;
  return aOpId.compareTo(bOpId) > 0;
}

BigInt wallNsFromDateTime(DateTime dt) =>
    BigInt.from(dt.microsecondsSinceEpoch) * BigInt.from(1000);
