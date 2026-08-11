/// Internal HTTP response used by origin clients. Never exported.
class OriginHttpResponse {
  OriginHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
    this.bytesReceived = 0,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> body;
  final int bytesReceived;
}

/// Origin-scoped reusable HTTP client (one logical session per origin).
///
/// Implementations wrap http2 / quic_lib — types from those packages must not
/// leak outside [mtds_transport_http3].
abstract class OriginHttpClient {
  /// e.g. `mtds-http3-v2` or `mtds-http2-v2`.
  String get transportId;

  bool get isHttp3;

  Future<OriginHttpResponse> request({
    required String method,
    required Uri url,
    Map<String, String> headers = const {},
    List<int>? body,
  });

  Future<void> close();
}

typedef OriginHttpClientFactory = OriginHttpClient Function(Uri origin);
