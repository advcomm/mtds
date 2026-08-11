import 'dart:convert';

import 'package:meta/meta.dart';

import '../errors/errors.dart';

/// Decoded JWT payload claims used locally for tenant binding.
///
/// Only the payload segment is base64-decoded — signature verification is
/// performed by the server. The raw JWT must never be persisted.
@immutable
class JwtPayloadClaims {
  const JwtPayloadClaims({
    required this.tid,
    this.sub,
    this.iss,
    this.aud,
    this.exp,
    this.iat,
    this.rawClaims = const {},
  });

  final String tid;
  final String? sub;
  final String? iss;
  final Object? aud;
  final int? exp;
  final int? iat;
  final Map<String, Object?> rawClaims;

  /// Decode JWT payload (middle segment) without verifying the signature.
  static JwtPayloadClaims decodeUnverified(String jwt) {
    final parts = jwt.split('.');
    if (parts.length < 2) {
      throw const TokenError('JWT must have at least header.payload');
    }
    try {
      final payloadJson = utf8.decode(_base64UrlDecode(parts[1]));
      final decoded = jsonDecode(payloadJson);
      if (decoded is! Map) {
        throw const TokenError('JWT payload must be a JSON object');
      }
      final map = Map<String, Object?>.from(decoded);
      final tid = map['tid'];
      if (tid is! String || tid.isEmpty) {
        throw const TokenError('JWT payload missing required tid claim');
      }
      return JwtPayloadClaims(
        tid: tid,
        sub: map['sub'] as String?,
        iss: map['iss'] as String?,
        aud: map['aud'],
        exp: (map['exp'] as num?)?.toInt(),
        iat: (map['iat'] as num?)?.toInt(),
        rawClaims: map,
      );
    } on TokenError {
      rethrow;
    } catch (e) {
      throw TokenError('Failed to decode JWT payload', cause: e);
    }
  }

  static List<int> _base64UrlDecode(String input) {
    var output = input.replaceAll('-', '+').replaceAll('_', '/');
    switch (output.length % 4) {
      case 0:
        break;
      case 2:
        output += '==';
      case 3:
        output += '=';
      default:
        throw const TokenError('Invalid base64url in JWT payload');
    }
    return base64Decode(output);
  }
}
