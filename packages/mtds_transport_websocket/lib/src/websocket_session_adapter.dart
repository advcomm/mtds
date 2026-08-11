import 'dart:async';

import 'package:mtds_core/mtds_core.dart';

import 'websocket_transport.dart';

/// Bridges V1 [MtdsTransport] / WebSocket message protocol to [MtdsTransportSession].
class WebSocketSessionAdapter implements MtdsTransportSession {
  WebSocketSessionAdapter(this._transport, {this.serverId});

  final MtdsTransport _transport;
  final String? serverId;

  final _notifications = StreamController<MtdsNotification>.broadcast();
  StreamSubscription<MtdsServerMessage>? _sub;
  final _syncWaiters = <String, _SyncWaiter>{};
  final _snapshotWaiters = <String, _SnapshotWaiter>{};
  final _mutationWaiters = <int, Completer<MtdsMutationResult>>{};
  bool _connected = false;
  MtdsConnectOptions? _options;

  @override
  String get transportId => kMtdsTransportWebSocketV1;

  @override
  bool get isConnected => _connected && _transport.isConnected;

  @override
  Stream<MtdsNotification> get notifications => _notifications.stream;

  Future<void> attach(MtdsConnectOptions options) async {
    _options = options;
    await _transport.connect(options.toConnectionOptions());
    _sub = _transport.messages.listen(_onMessage, onError: _onError);
    _connected = true;
  }

  @override
  Future<List<MtdsMutationResult>> submitMutations(
    List<MtdsMutation> mutations,
  ) async {
    final opts = _options;
    if (opts == null || !isConnected) {
      throw const TransportError('WebSocket session is not connected');
    }
    final replicaId = ReplicaId.fromHex(opts.replicaId.replaceAll('-', ''));
    final results = <MtdsMutationResult>[];
    for (final m in mutations) {
      final completer = Completer<MtdsMutationResult>();
      _mutationWaiters[m.mutationSeq.value] = completer;
      await _transport.send(
        MutationMessage(
          replicaId: replicaId,
          mutationSeq: m.mutationSeq,
          table: m.table,
          operation: m.operation,
          key: m.key,
          baseVersion: m.baseVersion,
          payload: m.payload,
          transactionId: m.transactionId,
          schemaHash: m.schemaHash,
        ),
      );
      results.add(await completer.future.timeout(const Duration(seconds: 30)));
    }
    return results;
  }

  @override
  Stream<MtdsRemoteChange> syncTable(MtdsSyncRequest request) {
    final controller = StreamController<MtdsRemoteChange>();
    final waiter = _SyncWaiter(controller);
    _syncWaiters[request.table] = waiter;
    () async {
      try {
        await _transport.send(
          SyncRequestMessage(
            table: request.table,
            cursor: request.cursor,
            limit: request.limit,
            schemaHash: request.schemaHash,
          ),
        );
      } catch (e, st) {
        controller.addError(e, st);
        await controller.close();
        _syncWaiters.remove(request.table);
      }
    }();
    controller.onCancel = () {
      _syncWaiters.remove(request.table);
    };
    return controller.stream;
  }

  @override
  Stream<MtdsSnapshotChunk> snapshot(MtdsSnapshotRequest request) {
    final controller = StreamController<MtdsSnapshotChunk>();
    final waiter = _SnapshotWaiter(controller);
    _snapshotWaiters[request.table] = waiter;
    () async {
      try {
        await _transport.send(
          SnapshotRequestMessage(
            table: request.table,
            schemaHash: request.schemaHash,
          ),
        );
      } catch (e, st) {
        controller.addError(e, st);
        await controller.close();
        _snapshotWaiters.remove(request.table);
      }
    }();
    controller.onCancel = () {
      _snapshotWaiters.remove(request.table);
    };
    return controller.stream;
  }

  @override
  Future<MtdsMutationStatus> mutationStatus(
    MtdsMutationIdentity mutation,
  ) async {
    // V1 has no dedicated status endpoint; infer from local ack wait fails.
    throw const ProtocolError(
      'mutationStatus is not available on WebSocket V1 transport',
    );
  }

  @override
  Future<MtdsPullResponse> pullV3(MtdsPullRequest request) {
    throw UnsupportedError(
      'v3 pull is not available on WebSocket V1 transport; use HTTP session',
    );
  }

  @override
  Future<Map<String, Object?>> snapshotV3({
    String subscriptionId = kMtdsDefaultSubscriptionId,
    List<String>? tables,
  }) {
    throw UnsupportedError(
      'v3 snapshot is not available on WebSocket V1 transport; use HTTP session',
    );
  }

  @override
  Future<void> close() async {
    _connected = false;
    await _sub?.cancel();
    _sub = null;
    await _transport.close();
    await _notifications.close();
  }

  void _onMessage(MtdsServerMessage message) {
    switch (message) {
      case TableAdvancedMessage(:final table, :final throughVersion):
        _notifications.add(
          MtdsTableAdvancedNotification(
            table: table,
            throughVersion: throughVersion,
          ),
        );
      case ErrorMessage(:final code, :final message, :final fatal, :final details):
        _notifications.add(
          MtdsErrorNotification(
            code: code,
            message: message,
            fatal: fatal,
            details: details,
          ),
        );
      case MutationAckMessage(
          :final mutationSeq,
          :final status,
          :final serverVersion,
          :final errorCode,
          :final errorMessage,
          :final resultPayload,
        ):
        final waiter = _mutationWaiters.remove(mutationSeq.value);
        waiter?.complete(
          MtdsMutationResult(
            mutationSeq: mutationSeq,
            status: status,
            serverVersion: serverVersion,
            errorCode: errorCode,
            errorMessage: errorMessage,
            resultPayload: resultPayload,
          ),
        );
      case ChangeMessage():
        final waiter = _syncWaiters[message.table];
        waiter?.controller.add(
          MtdsRemoteChangeRecord(
            table: message.table,
            operation: message.operation,
            key: message.key,
            serverVersion: message.serverVersion,
            originReplicaId: message.originReplicaId,
            originMutationSeq: message.originMutationSeq,
            row: message.row,
            transactionId: message.transactionId,
          ),
        );
      case ChangeBatchMessage(:final table, :final changes):
        final waiter = _syncWaiters[table];
        if (waiter == null) return;
        for (final c in changes) {
          waiter.controller.add(
            MtdsRemoteChangeRecord(
              table: c.table,
              operation: c.operation,
              key: c.key,
              serverVersion: c.serverVersion,
              originReplicaId: c.originReplicaId,
              originMutationSeq: c.originMutationSeq,
              row: c.row,
              transactionId: c.transactionId,
            ),
          );
        }
      case SyncCompleteMessage(:final table, :final cursor):
        final waiter = _syncWaiters.remove(table);
        if (waiter != null) {
          waiter.controller.add(MtdsSyncComplete(table: table, cursor: cursor));
          waiter.controller.close();
        }
      case SnapshotBeginMessage(:final table, :final throughVersion):
        _snapshotWaiters[table]?.controller.add(
              MtdsSnapshotBegin(table: table, throughVersion: throughVersion),
            );
      case SnapshotBatchMessage(:final table, :final rows):
        _snapshotWaiters[table]?.controller.add(
              MtdsSnapshotBatch(table: table, rows: rows),
            );
      case SnapshotEndMessage(:final table, :final cursor):
        final waiter = _snapshotWaiters.remove(table);
        if (waiter != null) {
          waiter.controller.add(MtdsSnapshotEnd(table: table, cursor: cursor));
          waiter.controller.close();
        }
      case PingMessage():
      case PongMessage():
      case HelloAckMessage():
        break;
    }
  }

  void _onError(Object error) {
    _connected = false;
    if (!_notifications.isClosed) {
      _notifications.addError(error);
    }
  }
}

class _SyncWaiter {
  _SyncWaiter(this.controller);
  final StreamController<MtdsRemoteChange> controller;
}

class _SnapshotWaiter {
  _SnapshotWaiter(this.controller);
  final StreamController<MtdsSnapshotChunk> controller;
}

/// [MtdsSessionTransport] that opens [WebSocketSessionAdapter] sessions.
class WebSocketSessionTransport implements MtdsSessionTransport {
  WebSocketSessionTransport({MtdsTransportFactory? transportFactory})
      : _factory = transportFactory ?? (() => WebSocketMtdsTransport());

  final MtdsTransportFactory _factory;

  @override
  Future<MtdsTransportSession> connect(MtdsConnectOptions options) async {
    final transport = _factory();
    final session = WebSocketSessionAdapter(
      transport,
      serverId: options.serverId,
    );
    await session.attach(options);
    return session;
  }
}
