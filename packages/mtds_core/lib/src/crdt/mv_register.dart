import 'package:meta/meta.dart';

import '../causal/hlc.dart';

@immutable
class MtdsMvValue {
  const MtdsMvValue({
    required this.value,
    required this.opId,
    required this.deviceId,
    required this.deviceSeq,
    required this.hlc,
  });

  final Object? value;
  final String opId;
  final String deviceId;
  final int deviceSeq;
  final MtdsHlc hlc;
}

/// Multi-value register exposing conflict visibility to applications.
@immutable
class MtdsMultiValue<T> {
  const MtdsMultiValue(this.entries);

  final List<MtdsMvValue> entries;

  List<T> get values => entries.map((e) => e.value as T).toList()
    ..sort((a, b) => '$a'.compareTo('$b'));

  bool get hasConflict => entries.length > 1;

  List<String> get opIds => entries.map((e) => e.opId).toList();
}

@immutable
class MtdsMvRegister {
  const MtdsMvRegister({this.values = const []});

  final List<MtdsMvValue> values;

  MtdsMvRegister assign({
    required String opId,
    required String deviceId,
    required int deviceSeq,
    required MtdsHlc hlc,
    required Object? value,
    List<String> observed = const [],
  }) {
    final survivors =
        values.where((v) => !observed.contains(v.opId) && v.opId != opId);
    return MtdsMvRegister(
      values: [
        ...survivors,
        MtdsMvValue(
          value: value,
          opId: opId,
          deviceId: deviceId,
          deviceSeq: deviceSeq,
          hlc: hlc,
        ),
      ],
    );
  }

  MtdsMultiValue<T> asMultiValue<T>() => MtdsMultiValue<T>(values);
}
