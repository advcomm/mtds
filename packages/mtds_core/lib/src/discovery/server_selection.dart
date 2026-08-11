import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import 'document.dart';

/// Result of tenant→server hashing assignment.
@immutable
class ServerAssignment {
  const ServerAssignment({
    required this.primaryIndex,
    required this.secondaryIndex,
    required this.primary,
    this.secondary,
  });

  final int primaryIndex;
  final int? secondaryIndex;
  final MtdsServerEndpoint primary;
  final MtdsServerEndpoint? secondary;
}

/// SHA256(UTF-8 tid) as an unsigned big-endian integer, modulo N.
BigInt hashTidToBigInt(String tid) {
  final digest = sha256.convert(utf8.encode(tid));
  return _bigIntFromUnsignedBytes(digest.bytes);
}

/// Select primary (and secondary when N>=2) using unbiased exclusion mapping.
ServerAssignment selectServers({
  required String tid,
  required List<MtdsServerEndpoint> servers,
}) {
  final n = servers.length;
  if (n == 0) {
    throw ArgumentError('servers must not be empty');
  }

  final h = hashTidToBigInt(tid);
  final primaryIndex = (h % BigInt.from(n)).toInt();

  if (n == 1) {
    return ServerAssignment(
      primaryIndex: primaryIndex,
      secondaryIndex: null,
      primary: servers[primaryIndex],
      secondary: null,
    );
  }

  final secondaryCandidate = (h % BigInt.from(n - 1)).toInt();
  final secondaryIndex = secondaryCandidate >= primaryIndex
      ? secondaryCandidate + 1
      : secondaryCandidate;

  return ServerAssignment(
    primaryIndex: primaryIndex,
    secondaryIndex: secondaryIndex,
    primary: servers[primaryIndex],
    secondary: servers[secondaryIndex],
  );
}

/// Expose indices alone for unit testing without constructing endpoints.
@immutable
class ServerSelectionIndices {
  const ServerSelectionIndices({
    required this.primaryIndex,
    this.secondaryIndex,
  });

  final int primaryIndex;
  final int? secondaryIndex;
}

ServerSelectionIndices selectServerIndices({
  required String tid,
  required int n,
}) {
  if (n < 1) {
    throw ArgumentError.value(n, 'n', 'must be >= 1');
  }
  final h = hashTidToBigInt(tid);
  final primaryIndex = (h % BigInt.from(n)).toInt();
  if (n == 1) {
    return ServerSelectionIndices(primaryIndex: primaryIndex);
  }
  final secondaryCandidate = (h % BigInt.from(n - 1)).toInt();
  final secondaryIndex = secondaryCandidate >= primaryIndex
      ? secondaryCandidate + 1
      : secondaryCandidate;
  return ServerSelectionIndices(
    primaryIndex: primaryIndex,
    secondaryIndex: secondaryIndex,
  );
}

BigInt _bigIntFromUnsignedBytes(List<int> bytes) {
  // Treat digest as unsigned big-endian bigint.
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b);
  }
  return result;
}

/// Debug helper: hex digest for tests.
String tidSha256Hex(String tid) {
  return sha256.convert(utf8.encode(tid)).toString();
}

Uint8List tidSha256Bytes(String tid) {
  return Uint8List.fromList(sha256.convert(utf8.encode(tid)).bytes);
}
