/// Protocol version for MTDS HTTP V2 session transport.
const int kMtdsProtocolVersionV2 = 2;

/// Well-known transport identifiers advertised in discovery / diagnostics.
const String kMtdsTransportHttp3V2 = 'mtds-http3-v2';
const String kMtdsTransportHttp2V2 = 'mtds-http2-v2';
const String kMtdsTransportWebSocketV1 = 'mtds-websocket-v1';

/// Default preferred transport order for V2 clients.
const List<String> kMtdsDefaultPreferredTransports = [
  kMtdsTransportHttp3V2,
  kMtdsTransportHttp2V2,
  kMtdsTransportWebSocketV1,
];
