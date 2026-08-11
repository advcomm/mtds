import 'package:meta/meta.dart';

/// Structured V2 protocol / HTTP error body.
@immutable
class MtdsV2ErrorBody {
  const MtdsV2ErrorBody({
    required this.code,
    required this.message,
    this.fatal = false,
    this.details,
  });

  factory MtdsV2ErrorBody.fromJson(Map<String, Object?> json) {
    return MtdsV2ErrorBody(
      code: json['code'] as String,
      message: json['message'] as String,
      fatal: json['fatal'] as bool? ?? false,
      details: json['details'] == null
          ? null
          : Map<String, Object?>.from(json['details'] as Map),
    );
  }

  final String code;
  final String message;
  final bool fatal;
  final Map<String, Object?>? details;

  Map<String, Object?> toJson() => {
        'code': code,
        'message': message,
        'fatal': fatal,
        if (details != null) 'details': details,
      };
}

/// Common V2 error code strings.
abstract final class MtdsV2ErrorCodes {
  static const String authRequired = 'auth_required';
  static const String schemaMismatch = 'schema_mismatch';
  static const String protocolMismatch = 'protocol_mismatch';
  static const String payloadTooLarge = 'payload_too_large';
  static const String rateLimited = 'rate_limited';
  static const String unavailable = 'unavailable';
}
