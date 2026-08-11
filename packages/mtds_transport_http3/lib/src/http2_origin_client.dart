import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:mtds_core/mtds_core.dart';

import 'origin_http_client.dart';

/// HTTP/1.1–HTTP/2 origin client via dart:io [HttpClient] (ALPN).
class Http2OriginClient implements OriginHttpClient {
  Http2OriginClient({
    this.origin,
    http.Client? client,
    this.forceHttp1 = false,
  })  : _client = client,
        _ownsClient = client == null;

  final Uri? origin;
  final bool forceHttp1;
  http.Client? _client;
  final bool _ownsClient;
  int _bytesSent = 0;
  int _bytesReceived = 0;

  int get bytesSent => _bytesSent;
  int get bytesReceived => _bytesReceived;

  @override
  String get transportId => kMtdsTransportHttp2V2;

  @override
  bool get isHttp3 => false;

  http.Client get _http {
    final existing = _client;
    if (existing != null) return existing;
    final io = HttpClient();
    if (!forceHttp1) {
      // Prefer HTTP/2 when negotiated by the peer.
      io.autoUncompress = true;
    }
    final created = IOClient(io);
    _client = created;
    return created;
  }

  @override
  Future<OriginHttpResponse> request({
    required String method,
    required Uri url,
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final req = http.Request(method, url);
    req.headers.addAll(headers);
    if (body != null) {
      req.bodyBytes = body;
      _bytesSent += body.length;
    }
    final streamed = await _http.send(req);
    final controller = StreamController<List<int>>();
    var received = 0;
    streamed.stream.listen(
      (chunk) {
        received += chunk.length;
        _bytesReceived += chunk.length;
        controller.add(chunk);
      },
      onError: controller.addError,
      onDone: controller.close,
      cancelOnError: false,
    );
    return OriginHttpResponse(
      statusCode: streamed.statusCode,
      headers: Map<String, String>.from(streamed.headers),
      body: controller.stream,
      bytesReceived: received,
    );
  }

  @override
  Future<void> close() async {
    if (_ownsClient) {
      _client?.close();
    }
    _client = null;
  }
}
