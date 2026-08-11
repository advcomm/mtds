import 'package:meta/meta.dart';

/// Extensible causal context (observed op ids / future DVV dots).
@immutable
class MtdsCausalContext {
  const MtdsCausalContext({
    this.observed = const [],
    this.dots = const {},
    this.extensions = const {},
  });

  factory MtdsCausalContext.fromJson(Map<String, Object?>? json) {
    if (json == null) return const MtdsCausalContext();
    return MtdsCausalContext(
      observed: (json['observed'] as List?)?.map((e) => '$e').toList() ??
          const [],
      dots: (json['dots'] as Map?)?.map(
            (k, v) => MapEntry('$k', (v as num).toInt()),
          ) ??
          const {},
      extensions: Map<String, Object?>.from(
        (json['extensions'] as Map?) ?? const {},
      ),
    );
  }

  final List<String> observed;
  final Map<String, int> dots;
  final Map<String, Object?> extensions;

  Map<String, Object?> toJson() => {
        if (observed.isNotEmpty) 'observed': observed,
        if (dots.isNotEmpty) 'dots': dots,
        if (extensions.isNotEmpty) 'extensions': extensions,
      };

  bool observes(String opId) => observed.contains(opId);
}
