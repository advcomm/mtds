import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_transport_websocket/mtds_transport_websocket.dart';

import 'capability_tracker.dart';
import 'http_session.dart';
import 'origin_http_client.dart';

/// Prefers HTTP/3 → HTTP/2 → WebSocket V1 session adapter.
class TransportFallbackChain implements MtdsSessionTransport {
  TransportFallbackChain({
    MtdsSessionTransport? httpTransport,
    MtdsSessionTransport? webSocketTransport,
    List<String>? preferredTransports,
    HttpCapabilityTracker? capability,
  })  : _http = httpTransport ??
            MtdsHttp3Transport(capability: capability ?? HttpCapabilityTracker()),
        _webSocket = webSocketTransport ?? WebSocketSessionTransport(),
        preferredTransports =
            preferredTransports ?? kMtdsDefaultPreferredTransports;

  final MtdsSessionTransport _http;
  final MtdsSessionTransport _webSocket;
  final List<String> preferredTransports;

  String? lastTransportId;
  String? lastFallbackReason;

  @override
  Future<MtdsTransportSession> connect(MtdsConnectOptions options) async {
    final order = options.preferredTransports.isNotEmpty
        ? options.preferredTransports
        : preferredTransports;

    Object? lastError;
    for (final id in order) {
      try {
        if (id == kMtdsTransportHttp3V2 || id == kMtdsTransportHttp2V2) {
          final session = await _http.connect(
            MtdsConnectOptions(
              url: options.url,
              token: options.token,
              replicaId: options.replicaId,
              tid: options.tid,
              discoveryEpoch: options.discoveryEpoch,
              serverId: options.serverId,
              role: options.role,
              clientSdkVersion: options.clientSdkVersion,
              connectTimeout: options.connectTimeout,
              protocolVersion: options.protocolVersion,
              preferredTransports: [id],
            ),
          );
          // If caller asked specifically for http2, ensure transport matches.
          if (id == kMtdsTransportHttp2V2 &&
              session.transportId == kMtdsTransportHttp3V2) {
            await session.close();
            continue;
          }
          if (id == kMtdsTransportHttp3V2 &&
              session.transportId != kMtdsTransportHttp3V2) {
            // HTTP transport already fell back internally — treat as success for
            // http2 slot if next preference includes http2, else continue.
            if (order.contains(kMtdsTransportHttp2V2) &&
                session.transportId == kMtdsTransportHttp2V2) {
              lastTransportId = session.transportId;
              lastFallbackReason = 'http3_to_http2';
              return session;
            }
            await session.close();
            lastError = TransportError(
              'HTTP/3 unavailable, got ${session.transportId}',
            );
            continue;
          }
          lastTransportId = session.transportId;
          return session;
        }
        if (id == kMtdsTransportWebSocketV1) {
          final session = await _webSocket.connect(options);
          lastTransportId = session.transportId;
          lastFallbackReason = lastError?.toString() ?? 'websocket_v1';
          return session;
        }
      } catch (e) {
        lastError = e;
        lastFallbackReason = e.toString();
      }
    }
    throw TransportError(
      'All transports failed',
      cause: lastError,
      serverId: options.serverId,
    );
  }
}

/// Convenience factory that prefers HTTP/3 with injectable origin clients.
MtdsSessionTransport createMtdsHttpTransport({
  OriginHttpClient Function(Uri origin)? http3Factory,
  OriginHttpClient Function(Uri origin)? http2Factory,
  MtdsSessionTransport? webSocketTransport,
  bool includeWebSocketFallback = true,
}) {
  final http = MtdsHttp3Transport(
    http3Factory: http3Factory,
    http2Factory: http2Factory,
  );
  if (!includeWebSocketFallback) return http;
  return TransportFallbackChain(
    httpTransport: http,
    webSocketTransport: webSocketTransport,
  );
}
