import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:mtds_core/mtds_core.dart';
// quic_lib is wrapped here — never re-exported.
import 'package:quic_lib/http3.dart' as q3;
import 'package:quic_lib/quic.dart' as quic;

import 'origin_http_client.dart';

/// HTTP/3 origin client wrapping quic_lib behind [OriginHttpClient].
///
/// Failures are reported as [TransportError] so callers can fall back to
/// HTTP/2 without permanently downgrading capability state.
class Http3OriginClient implements OriginHttpClient {
  Http3OriginClient({
    required this.origin,
    this.connectTimeout = const Duration(seconds: 5),
    this.responseTimeout = const Duration(seconds: 15),
  });

  final Uri origin;
  final Duration connectTimeout;
  final Duration responseTimeout;

  quic.QuicEndpoint? _endpoint;
  quic.QuicConnection? _connection;
  q3.Http3Connection? _http3;
  bool _closed = false;
  int _bytesSent = 0;
  int _bytesReceived = 0;

  int get bytesSent => _bytesSent;
  int get bytesReceived => _bytesReceived;

  @override
  String get transportId => kMtdsTransportHttp3V2;

  @override
  bool get isHttp3 => true;

  Future<void> _ensureConnected() async {
    if (_closed) {
      throw const TransportError('HTTP/3 origin client is closed');
    }
    if (_http3 != null && _connection != null) return;

    try {
      final host = origin.host;
      final port = origin.hasPort ? origin.port : 443;
      final addresses = await InternetAddress.lookup(host);
      if (addresses.isEmpty) {
        throw TransportError('DNS lookup failed for $host');
      }

      final endpoint = await quic.QuicEndpoint.bind(
        InternetAddress.anyIPv4,
        0,
      ).timeout(connectTimeout);
      _endpoint = endpoint;

      final connection = await endpoint
          .connect(addresses.first, port)
          .timeout(connectTimeout);
      _connection = connection;

      // Wait briefly for handshake if the API exposes it.
      final deadline = DateTime.now().add(connectTimeout);
      while (DateTime.now().isBefore(deadline)) {
        try {
          final established =
              (connection as dynamic).isEstablished as bool? ?? true;
          if (established) break;
        } catch (_) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      final http3 = q3.Http3Connection(quicConnection: connection);
      http3.sendSettings();
      _http3 = http3;
    } catch (e) {
      await close();
      throw TransportError(
        'HTTP/3 connect failed for $origin',
        cause: e,
      );
    }
  }

  @override
  Future<OriginHttpResponse> request({
    required String method,
    required Uri url,
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    await _ensureConnected();
    final http3 = _http3!;
    final path = url.hasQuery ? '${url.path}?${url.query}' : url.path;
    final bodyBytes =
        body == null ? null : Uint8List.fromList(body);
    if (bodyBytes != null) _bytesSent += bodyBytes.length;

    final reqHeaders = <String, String>{
      'host': url.host,
      ...headers,
    };

    final streamId = await http3.sendRequest(
      q3.Http3Request(
        method: method,
        path: path.isEmpty ? '/' : path,
        headers: reqHeaders,
        body: bodyBytes,
      ),
    );

    final deadline = DateTime.now().add(responseTimeout);
    q3.Http3Response? response;
    while (DateTime.now().isBefore(deadline)) {
      response = http3.getResponse(streamId);
      if (response != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    if (response == null) {
      throw TransportError(
        'HTTP/3 response timeout for $method $url',
        serverId: origin.host,
      );
    }

    final bodyData = http3.getBody(streamId) ??
        response.body ??
        Uint8List(0);
    _bytesReceived += bodyData.length;

    final headerMap = <String, String>{};
    try {
      final dynamicHeaders = (response as dynamic).headers;
      if (dynamicHeaders is Map) {
        for (final e in dynamicHeaders.entries) {
          headerMap[e.key.toString()] = e.value.toString();
        }
      }
    } catch (_) {}

    return OriginHttpResponse(
      statusCode: response.statusCode,
      headers: headerMap,
      body: Stream<List<int>>.value(bodyData),
      bytesReceived: bodyData.length,
    );
  }

  @override
  Future<void> close() async {
    _closed = true;
    try {
      _http3?.close();
    } catch (_) {}
    _http3 = null;
    _connection = null;
    try {
      _endpoint?.close();
    } catch (_) {}
    _endpoint = null;
  }
}
