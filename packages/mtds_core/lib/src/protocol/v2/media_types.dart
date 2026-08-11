/// Explicit MTDS V2 media types for content negotiation.
abstract final class MtdsMediaTypes {
  static const String json = 'application/vnd.mtds.v2+json';
  static const String ndjson = 'application/vnd.mtds.v2+ndjson';

  /// Request Accept value preferring NDJSON for streaming endpoints.
  static const String acceptStreaming = '$ndjson, $json;q=0.9, application/json;q=0.8';

  /// Request Accept value for JSON document endpoints.
  static const String acceptJson = '$json, application/json;q=0.9';
}
