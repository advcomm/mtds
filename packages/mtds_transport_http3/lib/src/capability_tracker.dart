import 'package:mtds_core/mtds_core.dart';

/// Tracks HTTP/3 health without permanently downgrading after one failure.
class HttpCapabilityTracker {
  HttpCapabilityTracker({
    ExponentialBackoff? backoff,
  }) : _backoff = backoff ??
            ExponentialBackoff(
              config: const BackoffConfig(
                initial: Duration(seconds: 1),
                max: Duration(minutes: 5),
                multiplier: 2,
                jitterRatio: 0.2,
              ),
            );

  final ExponentialBackoff _backoff;
  int _http3Failures = 0;
  DateTime? _http3RetryAfter;
  String? lastFallbackReason;
  bool http3EverSucceeded = false;
  bool http3Active = false;

  bool get http3Supported =>
      http3EverSucceeded || (_http3Failures == 0 && _http3RetryAfter == null);

  /// Whether an HTTP/3 attempt should be made now.
  bool get shouldAttemptHttp3 {
    final until = _http3RetryAfter;
    if (until == null) return true;
    return !DateTime.now().isBefore(until);
  }

  void recordHttp3Success() {
    http3EverSucceeded = true;
    http3Active = true;
    _http3Failures = 0;
    _http3RetryAfter = null;
    lastFallbackReason = null;
  }

  void recordHttp3Failure(Object cause) {
    http3Active = false;
    _http3Failures += 1;
    lastFallbackReason = cause.toString();
    final delay = _backoff.delayForAttempt(_http3Failures - 1);
    _http3RetryAfter = DateTime.now().add(delay);
  }

  void recordHttp2Active({String? reason}) {
    http3Active = false;
    if (reason != null) lastFallbackReason = reason;
  }
}
