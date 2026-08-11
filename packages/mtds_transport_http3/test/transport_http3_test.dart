import 'dart:async';
import 'dart:convert';

import 'package:mtds_core/mtds_core.dart';
import 'package:test/test.dart';
import 'package:mtds_transport_http3/mtds_transport_http3.dart';
import 'package:mtds_transport_http3/src/origin_http_client.dart';

void main() {
  group('decodeNdjsonStream', () {
    test('splits lines into maps', () async {
      final bytes = Stream<List<int>>.fromIterable([
        utf8.encode(
          '{"type":"table_advanced","table":"customers","throughVersion":1}\n'
          '{"type":"heartbeat","serverVersion":2}\n',
        ),
      ]);
      final frames = await decodeNdjsonStream(bytes).toList();
      expect(frames, hasLength(2));
      expect(frames[0]['type'], 'table_advanced');
      expect(frames[1]['type'], 'heartbeat');
    });

    test('handles chunked line boundaries', () async {
      final controller = StreamController<List<int>>();
      final future = decodeNdjsonStream(controller.stream).toList();
      controller.add(utf8.encode('{"type":"heart'));
      controller.add(utf8.encode('beat"}\n'));
      await controller.close();
      final frames = await future;
      expect(frames.single['type'], 'heartbeat');
    });
  });

  group('TransportFallbackChain preference order', () {
    test('prefers http3 then http2 then websocket', () async {
      final attempted = <String>[];
      final chain = TransportFallbackChain(
        httpTransport: _RecordingSessionTransport(
          onConnect: (opts) async {
            attempted.add(opts.preferredTransports.first);
            if (opts.preferredTransports.first == kMtdsTransportHttp3V2) {
              throw const TransportError('http3 down');
            }
            return _FakeSession(kMtdsTransportHttp2V2);
          },
        ),
        webSocketTransport: _RecordingSessionTransport(
          onConnect: (_) async {
            attempted.add(kMtdsTransportWebSocketV1);
            return _FakeSession(kMtdsTransportWebSocketV1);
          },
        ),
      );

      final session = await chain.connect(
        MtdsConnectOptions(
          url: Uri.parse('https://example.com'),
          token: 't',
          replicaId: '00112233445566778899aabbccddeeff',
          tid: 'tenant',
          discoveryEpoch: 1,
          preferredTransports: [
            kMtdsTransportHttp3V2,
            kMtdsTransportHttp2V2,
            kMtdsTransportWebSocketV1,
          ],
        ),
      );
      expect(session.transportId, kMtdsTransportHttp2V2);
      expect(attempted, [kMtdsTransportHttp3V2, kMtdsTransportHttp2V2]);
    });

    test('falls through to websocket when http fails', () async {
      final chain = TransportFallbackChain(
        httpTransport: _RecordingSessionTransport(
          onConnect: (_) async => throw const TransportError('http down'),
        ),
        webSocketTransport: _RecordingSessionTransport(
          onConnect: (_) async => _FakeSession(kMtdsTransportWebSocketV1),
        ),
      );
      final session = await chain.connect(
        MtdsConnectOptions(
          url: Uri.parse('https://example.com'),
          token: 't',
          replicaId: '00112233445566778899aabbccddeeff',
          tid: 'tenant',
          discoveryEpoch: 1,
        ),
      );
      expect(session.transportId, kMtdsTransportWebSocketV1);
    });
  });

  group('HttpCapabilityTracker', () {
    test('does not permanently downgrade after one failure', () {
      final tracker = HttpCapabilityTracker(
        backoff: ExponentialBackoff(
          config: const BackoffConfig(
            initial: Duration(hours: 1),
            max: Duration(hours: 1),
            jitterRatio: 0,
          ),
        ),
      );
      expect(tracker.shouldAttemptHttp3, isTrue);
      tracker.recordHttp3Failure('boom');
      expect(tracker.http3Active, isFalse);
      expect(tracker.shouldAttemptHttp3, isFalse);
      expect(tracker.lastFallbackReason, contains('boom'));
      // Later success clears backoff — not a permanent downgrade.
      tracker.recordHttp3Success();
      expect(tracker.shouldAttemptHttp3, isTrue);
      expect(tracker.http3Active, isTrue);
    });
  });

  group('MtdsHttp3Transport with mock clients', () {
    test('uses http2 when http3 factory fails open', () async {
      final capability = HttpCapabilityTracker();
      final transport = MtdsHttp3Transport(
        capability: capability,
        http3Factory: (_) => throw const TransportError('no quic'),
        http2Factory: (_) => _MockOriginClient(kMtdsTransportHttp2V2),
      );

      // First connect: http3 factory throws during factory call inside try.
      // Our openPreferred tries factory then events — factory that throws
      // is caught by MtdsHttp3Transport.connect.
      final session = await transport.connect(
        MtdsConnectOptions(
          url: Uri.parse('https://example.com'),
          token: 't',
          replicaId: '00112233445566778899aabbccddeeff',
          tid: 'tenant',
          discoveryEpoch: 1,
        ),
      );
      expect(session.transportId, kMtdsTransportHttp2V2);
      expect(capability.http3Active, isFalse);
      await session.close();
    });
  });
}

typedef _ConnectFn = Future<MtdsTransportSession> Function(
  MtdsConnectOptions options,
);

class _RecordingSessionTransport implements MtdsSessionTransport {
  _RecordingSessionTransport({required this.onConnect});
  final _ConnectFn onConnect;

  @override
  Future<MtdsTransportSession> connect(MtdsConnectOptions options) =>
      onConnect(options);
}

class _FakeSession implements MtdsTransportSession {
  _FakeSession(this.transportId);
  @override
  final String transportId;
  @override
  bool get isConnected => true;
  @override
  Stream<MtdsNotification> get notifications => const Stream.empty();
  @override
  Future<List<MtdsMutationResult>> submitMutations(List<MtdsMutation> m) async =>
      const [];
  @override
  Stream<MtdsRemoteChange> syncTable(MtdsSyncRequest request) =>
      const Stream.empty();
  @override
  Stream<MtdsSnapshotChunk> snapshot(MtdsSnapshotRequest request) =>
      const Stream.empty();
  @override
  Future<MtdsMutationStatus> mutationStatus(MtdsMutationIdentity m) async =>
      const MtdsMutationStatus(status: 'committed');
  @override
  Future<MtdsPullResponse> pullV3(MtdsPullRequest request) async =>
      throw UnsupportedError('fake');
  @override
  Future<Map<String, Object?>> snapshotV3({
    String subscriptionId = kMtdsDefaultSubscriptionId,
    List<String>? tables,
  }) async =>
      throw UnsupportedError('fake');
  @override
  Future<void> close() async {}
}

class _MockOriginClient implements OriginHttpClient {
  _MockOriginClient(this.transportId);
  @override
  final String transportId;
  @override
  bool get isHttp3 => transportId == kMtdsTransportHttp3V2;

  @override
  Future<OriginHttpResponse> request({
    required String method,
    required Uri url,
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    // Minimal events stream for session open.
    if (url.path.endsWith('/events')) {
      return OriginHttpResponse(
        statusCode: 200,
        headers: const {},
        body: Stream<List<int>>.fromIterable([
          utf8.encode('{"type":"heartbeat","serverVersion":1}\n'),
        ]),
      );
    }
    return OriginHttpResponse(
      statusCode: 200,
      headers: const {},
      body: Stream<List<int>>.fromIterable([utf8.encode('{"results":[]}')]),
    );
  }

  @override
  Future<void> close() async {}
}
