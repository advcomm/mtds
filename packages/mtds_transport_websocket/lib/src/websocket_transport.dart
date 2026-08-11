import 'dart:async';
import 'dart:convert';

import 'package:mtds_core/mtds_core.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Single WebSocket connection implementing [MtdsTransport].
class WebSocketMtdsTransport implements MtdsTransport {
  WebSocketMtdsTransport({
    this.channelFactory,
    ExponentialBackoff? backoff,
  }) : _backoff = backoff ?? ExponentialBackoff();

  /// Optional inject for tests.
  final WebSocketChannel Function(Uri uri)? channelFactory;
  final ExponentialBackoff _backoff;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  final _controller = StreamController<MtdsServerMessage>.broadcast();
  bool _connected = false;
  MtdsConnectionOptions? _options;

  @override
  bool get isConnected => _connected;

  @override
  Stream<MtdsServerMessage> get messages => _controller.stream;

  @override
  Future<void> connect(MtdsConnectionOptions options) async {
    await close();
    _options = options;

    final uri = _buildUri(options);
    final channel = channelFactory != null
        ? channelFactory!(uri)
        : WebSocketChannel.connect(uri);
    _channel = channel;

    final ready = channel.ready.timeout(options.connectTimeout);
    await ready;

    _sub = channel.stream.listen(
      _onData,
      onError: (Object e, StackTrace st) {
        _connected = false;
        if (!_controller.isClosed) {
          _controller.addError(TransportError('WebSocket error', cause: e));
        }
      },
      onDone: () {
        _connected = false;
      },
      cancelOnError: false,
    );

    _connected = true;

    if (options.authMode == MtdsAuthMode.helloMessage ||
        options.authMode == MtdsAuthMode.queryParam) {
      // Always send hello after connect; query-param auth is additional.
      await send(
        HelloMessage(
          replicaId: ReplicaId.fromHex(options.replicaId.replaceAll('-', '')),
          tid: options.tid,
          discoveryEpoch: options.discoveryEpoch,
          clientSdkVersion: options.clientSdkVersion,
        ),
      );
    }
  }

  @override
  Future<void> send(MtdsClientMessage message) async {
    final channel = _channel;
    if (channel == null || !_connected) {
      throw const TransportError('Transport is not connected');
    }
    channel.sink.add(jsonEncode(message.toJson()));
  }

  @override
  Future<void> close() async {
    _connected = false;
    await _sub?.cancel();
    _sub = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  /// Reconnect with backoff. Returns when connected or [maxAttempts] exhausted.
  Future<void> reconnect({int maxAttempts = 8}) async {
    final options = _options;
    if (options == null) {
      throw const TransportError('No prior connection options to reconnect');
    }
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        await connect(options);
        return;
      } catch (e) {
        lastError = e;
        await Future<void>.delayed(_backoff.delayForAttempt(attempt));
      }
    }
    throw TransportError(
      'Reconnect failed after $maxAttempts attempts',
      cause: lastError,
      serverId: options.serverId,
    );
  }

  void _onData(dynamic data) {
    try {
      final text = data is String ? data : utf8.decode(data as List<int>);
      final decoded = jsonDecode(text);
      if (decoded is! Map) return;
      final msg = MtdsServerMessage.fromJson(
        Map<String, Object?>.from(decoded),
      );
      if (!_controller.isClosed) {
        _controller.add(msg);
      }
    } catch (e) {
      if (!_controller.isClosed) {
        _controller.addError(ProtocolError('Invalid server message', cause: e));
      }
    }
  }

  Uri _buildUri(MtdsConnectionOptions options) {
    var uri = options.url;
    if (options.authMode == MtdsAuthMode.queryParam) {
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['token'] = options.token;
      uri = uri.replace(queryParameters: qp);
    }
    return uri;
  }

  /// Dispose the broadcast stream (call when manager is destroyed).
  Future<void> dispose() async {
    await close();
    await _controller.close();
  }
}
