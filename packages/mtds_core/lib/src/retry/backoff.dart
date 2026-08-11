import 'dart:math';

import 'package:meta/meta.dart';

/// Exponential backoff with full jitter.
@immutable
class BackoffConfig {
  const BackoffConfig({
    this.initial = const Duration(milliseconds: 200),
    this.max = const Duration(seconds: 30),
    this.multiplier = 2.0,
    this.jitterRatio = 1.0,
  });

  final Duration initial;
  final Duration max;
  final double multiplier;

  /// 0 = no jitter, 1 = full jitter in [0, delay].
  final double jitterRatio;
}

/// Computes retry delays for attempt index (0-based).
class ExponentialBackoff {
  ExponentialBackoff({
    this.config = const BackoffConfig(),
    Random? random,
  }) : _random = random ?? Random();

  final BackoffConfig config;
  final Random _random;

  /// Delay before the next attempt after [attempt] failures (0-based).
  Duration delayForAttempt(int attempt) {
    if (attempt < 0) attempt = 0;
    final exp = config.initial.inMicroseconds *
        pow(config.multiplier, attempt).toDouble();
    final capped = min(exp, config.max.inMicroseconds.toDouble());
    final jitter = config.jitterRatio.clamp(0.0, 1.0);
    if (jitter <= 0) {
      return Duration(microseconds: capped.round());
    }
    // Full jitter: random in [0, capped] scaled by jitterRatio around
    // (1 - jitter) * capped + random * jitter * capped
    final base = capped * (1.0 - jitter);
    final span = capped * jitter;
    final picked = base + _random.nextDouble() * span;
    return Duration(microseconds: picked.round());
  }

  /// Deterministic (no jitter) delay for tests / documentation.
  Duration delayWithoutJitter(int attempt) {
    final exp = config.initial.inMicroseconds *
        pow(config.multiplier, attempt).toDouble();
    final capped = min(exp, config.max.inMicroseconds.toDouble());
    return Duration(microseconds: capped.round());
  }
}
