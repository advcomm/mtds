import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';

import 'capability_tracker.dart';
import 'http2_origin_client.dart';
import 'http3_origin_client.dart';
import 'ndjson.dart';
import 'origin_http_client.dart';

/// Live HTTP V2 session against a single MTDS origin.
class MtdsHttpTransportSession implements MtdsTransportSession {
  MtdsHttpTransportSession._({
    required this.options,
    required OriginHttpClient client,
    required this.capability,
  })  : _client = client,
        _transportId = client.transportId;

  final MtdsConnectOptions options;
  final OriginHttpClient _client;
  final HttpCapabilityTracker capability;
  final String _transportId;

  final _notifications = StreamController<MtdsNotification>.broadcast();
  StreamSubscription<Map<String, Object?>>? _eventsSub;
  bool _connected = false;
  int bytesSent = 0;
  int bytesReceived = 0;
  DateTime? lastHeartbeat;
  int activeSyncStreams = 0;

  @override
  String get transportId => _transportId;

  @override
  bool get isConnected => _connected;

  @override
  Stream<MtdsNotification> get notifications => _notifications.stream;

  /// Open session and start `/mtds/v2/events` stream.
  static Future<MtdsHttpTransportSession> open({
    required MtdsConnectOptions options,
    required OriginHttpClient client,
    required HttpCapabilityTracker capability,
  }) async {
    final session = MtdsHttpTransportSession._(
      options: options,
      client: client,
      capability: capability,
    );
    await session._startEvents();
    session._connected = true;
    return session;
  }

  Future<void> _startEvents() async {
    final url = _base.resolve('/mtds/v2/events');
    final response = await _request(
      method: 'GET',
      url: url,
      headers: _headers(accept: MtdsMediaTypes.acceptStreaming),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TransportError(
        'events stream HTTP ${response.statusCode}',
        serverId: options.serverId,
      );
    }
    _eventsSub = decodeNdjsonStream(response.body).listen(
      (frame) {
        try {
          final notification = MtdsNotification.fromJson(frame);
          if (notification is MtdsHeartbeatNotification) {
            lastHeartbeat = DateTime.now();
          }
          if (!_notifications.isClosed) {
            _notifications.add(notification);
          }
        } catch (e, st) {
          if (!_notifications.isClosed) {
            _notifications.addError(e, st);
          }
        }
      },
      onError: (Object e, StackTrace st) {
        _connected = false;
        if (!_notifications.isClosed) {
          _notifications.addError(e, st);
        }
      },
      onDone: () {
        _connected = false;
      },
      cancelOnError: false,
    );
  }

  @override
  Future<List<MtdsMutationResult>> submitMutations(
    List<MtdsMutation> mutations,
  ) async {
    if (mutations.isEmpty) return const [];
    final batch = MtdsMutationBatch(
      replicaId: ReplicaId.fromHex(options.replicaId.replaceAll('-', '')),
      fromMutationSeq: mutations.first.mutationSeq,
      mutations: mutations,
    );
    final body = utf8.encode(jsonEncode(batch.toJson()));
    final response = await _request(
      method: 'POST',
      url: _base.resolve('/mtds/v2/mutations'),
      headers: {
        ..._headers(accept: MtdsMediaTypes.acceptJson),
        'content-type': MtdsMediaTypes.json,
      },
      body: body,
    );
    final text = await utf8.decoder.bind(response.body).join();
    bytesReceived += text.length;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TransportError(
        'mutations HTTP ${response.statusCode}: $text',
        serverId: options.serverId,
      );
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const ProtocolError('mutations response must be an object');
    }
    final raw = (decoded['results'] as List?) ?? const [];
    return raw
        .map(
          (e) => MtdsMutationResult.fromJson(Map<String, Object?>.from(e as Map)),
        )
        .toList();
  }

  @override
  Stream<MtdsRemoteChange> syncTable(MtdsSyncRequest request) async* {
    activeSyncStreams += 1;
    try {
      final qp = <String, String>{
        'after': request.cursor.value.toString(),
        if (request.limit != null) 'limit': request.limit!.toString(),
        if (request.schemaHash != null) 'schemaHash': request.schemaHash!,
      };
      final url = _base
          .resolve('/mtds/v2/sync/${Uri.encodeComponent(request.table)}')
          .replace(queryParameters: qp);
      final response = await _request(
        method: 'GET',
        url: url,
        headers: _headers(accept: MtdsMediaTypes.acceptStreaming),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw TransportError(
          'sync HTTP ${response.statusCode}',
          serverId: options.serverId,
        );
      }
      await for (final frame in decodeNdjsonStream(response.body)) {
        yield MtdsRemoteChange.fromJson(frame);
      }
    } finally {
      activeSyncStreams = (activeSyncStreams - 1).clamp(0, 1 << 30);
    }
  }

  @override
  Stream<MtdsSnapshotChunk> snapshot(MtdsSnapshotRequest request) async* {
    final qp = <String, String>{
      if (request.schemaHash != null) 'schemaHash': request.schemaHash!,
    };
    final url = _base
        .resolve('/mtds/v2/snapshot/${Uri.encodeComponent(request.table)}')
        .replace(queryParameters: qp.isEmpty ? null : qp);
    final response = await _request(
      method: 'GET',
      url: url,
      headers: _headers(accept: MtdsMediaTypes.acceptStreaming),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TransportError(
        'snapshot HTTP ${response.statusCode}',
        serverId: options.serverId,
      );
    }
    await for (final frame in decodeNdjsonStream(response.body)) {
      yield MtdsSnapshotChunk.fromJson(frame);
    }
  }

  @override
  Future<MtdsMutationStatus> mutationStatus(
    MtdsMutationIdentity mutation,
  ) async {
    final id = mutation.replicaId.toHex(dashed: true);
    final url = _base.resolve(
      '/mtds/v2/mutations/$id/${mutation.mutationSeq.value}',
    );
    final response = await _request(
      method: 'GET',
      url: url,
      headers: _headers(accept: MtdsMediaTypes.acceptJson),
    );
    final text = await utf8.decoder.bind(response.body).join();
    bytesReceived += text.length;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TransportError(
        'mutationStatus HTTP ${response.statusCode}: $text',
        serverId: options.serverId,
      );
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const ProtocolError('mutationStatus response must be an object');
    }
    return MtdsMutationStatus.fromJson(Map<String, Object?>.from(decoded));
  }

  @override
  Future<MtdsPullResponse> pullV3(MtdsPullRequest request) async {
    final body = utf8.encode(jsonEncode(request.toJson()));
    final response = await _request(
      method: 'POST',
      url: _base.resolve('/mtds/v3/replicate/pull'),
      headers: {
        ..._headers(
          accept: kMtdsV3Json,
          protocolVersion: kMtdsProtocolVersionV3,
        ),
        'content-type': kMtdsV3Json,
      },
      body: body,
    );
    final text = await utf8.decoder.bind(response.body).join();
    bytesReceived += text.length;
    final decoded = text.isEmpty ? null : jsonDecode(text);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map && decoded['error'] is Map) {
        throw MtdsSyncError.fromJson(
          Map<String, Object?>.from(decoded['error'] as Map),
        );
      }
      throw TransportError(
        'pullV3 HTTP ${response.statusCode}: $text',
        serverId: options.serverId,
      );
    }
    if (decoded is! Map) {
      throw const ProtocolError('pullV3 response must be an object');
    }
    return MtdsPullResponse.fromJson(Map<String, Object?>.from(decoded));
  }

  @override
  Future<Map<String, Object?>> snapshotV3({
    String subscriptionId = kMtdsDefaultSubscriptionId,
    List<String>? tables,
  }) async {
    final payload = <String, Object?>{
      'subscriptionId': subscriptionId,
      if (tables != null) 'tables': tables,
    };
    final body = utf8.encode(jsonEncode(payload));
    final response = await _request(
      method: 'POST',
      url: _base.resolve('/mtds/v3/replicate/snapshot'),
      headers: {
        ..._headers(
          accept: kMtdsV3Json,
          protocolVersion: kMtdsProtocolVersionV3,
        ),
        'content-type': kMtdsV3Json,
      },
      body: body,
    );
    final text = await utf8.decoder.bind(response.body).join();
    bytesReceived += text.length;
    final decoded = text.isEmpty ? null : jsonDecode(text);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (decoded is Map && decoded['error'] is Map) {
        throw MtdsSyncError.fromJson(
          Map<String, Object?>.from(decoded['error'] as Map),
        );
      }
      throw TransportError(
        'snapshotV3 HTTP ${response.statusCode}: $text',
        serverId: options.serverId,
      );
    }
    if (decoded is! Map) {
      throw const ProtocolError('snapshotV3 response must be an object');
    }
    return Map<String, Object?>.from(decoded);
  }

  @override
  Future<void> close() async {
    _connected = false;
    await _eventsSub?.cancel();
    _eventsSub = null;
    await _client.close();
    await _notifications.close();
  }

  Uri get _base {
    final url = options.url;
    // Prefer https origin for HTTP transports when given ws(s).
    if (url.scheme == 'wss') {
      return url.replace(scheme: 'https');
    }
    if (url.scheme == 'ws') {
      return url.replace(scheme: 'http');
    }
    return url;
  }

  Map<String, String> _headers({
    required String accept,
    int? protocolVersion,
  }) {
    return {
      'authorization': 'Bearer ${options.token}',
      'x-mtds-protocol': '${protocolVersion ?? options.protocolVersion}',
      'x-mtds-replica-id': options.replicaId,
      'x-mtds-request-id': _requestId(),
      'accept': accept,
    };
  }

  String _requestId() {
    final bytes = utf8.encode(
      '${DateTime.now().microsecondsSinceEpoch}-${options.replicaId}',
    );
    return sha256.convert(bytes).toString().substring(0, 32);
  }

  Future<OriginHttpResponse> _request({
    required String method,
    required Uri url,
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    try {
      if (body != null) bytesSent += body.length;
      final response = await _client.request(
        method: method,
        url: url,
        headers: headers,
        body: body,
      );
      if (_client.isHttp3) {
        capability.recordHttp3Success();
      }
      return response;
    } catch (e) {
      if (_client.isHttp3) {
        capability.recordHttp3Failure(e);
      }
      _connected = false;
      rethrow;
    }
  }
}

/// Session transport that prefers HTTP/3 then falls back to HTTP/2.
class MtdsHttp3Transport implements MtdsSessionTransport {
  MtdsHttp3Transport({
    OriginHttpClient Function(Uri origin)? http3Factory,
    OriginHttpClient Function(Uri origin)? http2Factory,
    HttpCapabilityTracker? capability,
    this.preferHttp3 = true,
  })  : _http3Factory = http3Factory ?? ((o) => Http3OriginClient(origin: o)),
        _http2Factory = http2Factory ?? ((o) => Http2OriginClient(origin: o)),
        capability = capability ?? HttpCapabilityTracker();

  final OriginHttpClient Function(Uri origin) _http3Factory;
  final OriginHttpClient Function(Uri origin) _http2Factory;
  final HttpCapabilityTracker capability;
  final bool preferHttp3;

  /// Shared clients per origin string.
  final Map<String, OriginHttpClient> _clients = {};

  @visibleForTesting
  HttpCapabilityTracker get capabilityForTest => capability;

  @override
  Future<MtdsTransportSession> connect(MtdsConnectOptions options) async {
    final origin = _normalizeOrigin(options.url);
    final key = origin.toString();

    OriginHttpClient? client;
    Object? http3Error;

    if (preferHttp3 &&
        options.preferredTransports.contains(kMtdsTransportHttp3V2) &&
        capability.shouldAttemptHttp3) {
      try {
        client = _clients[key];
        if (client == null || !client.isHttp3) {
          await client?.close();
          client = _http3Factory(origin);
          _clients[key] = client;
        }
        final session = await MtdsHttpTransportSession.open(
          options: options,
          client: client,
          capability: capability,
        );
        capability.recordHttp3Success();
        return session;
      } catch (e) {
        http3Error = e;
        capability.recordHttp3Failure(e);
        await _clients.remove(key)?.close();
      }
    }

    // HTTP/2 fallback.
    capability.recordHttp2Active(
      reason: http3Error?.toString() ??
          capability.lastFallbackReason ??
          'http2_preferred',
    );
    final http2 = _http2Factory(origin);
    _clients[key] = http2;
    return MtdsHttpTransportSession.open(
      options: options,
      client: http2,
      capability: capability,
    );
  }

  Future<void> closeAll() async {
    for (final c in _clients.values) {
      await c.close();
    }
    _clients.clear();
  }

  Uri _normalizeOrigin(Uri url) {
    var scheme = url.scheme;
    if (scheme == 'wss') scheme = 'https';
    if (scheme == 'ws') scheme = 'http';
    return Uri(
      scheme: scheme,
      host: url.host,
      port: url.hasPort ? url.port : null,
    );
  }
}
