import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:mtds_transport_websocket/mtds_transport_websocket.dart';

/// Drift-free sync client for integration tests and simple embeddings.
///
/// Uses a single [MtdsSqlExecutor] writer and dual WebSocket connections.
class MtdsSyncClient {
  MtdsSyncClient({
    required MtdsSqlExecutor executor,
    required this.discoveryUrl,
    required this.tokenProvider,
    this.config = const MtdsConfig(),
    MtdsTransportFactory? transportFactory,
    http.Client? httpClient,
  })  : _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        _executor = executor,
        _transportFactory = transportFactory;

  final Uri discoveryUrl;
  final Future<String> Function() tokenProvider;
  final MtdsConfig config;
  final MtdsSqlExecutor _executor;
  final MtdsTransportFactory? _transportFactory;
  final http.Client _http;
  final bool _ownsHttp;

  late final MtdsSqliteStore _store = MtdsSqliteStore(_executor, config: config);
  late final DualConnectionManager _connections = DualConnectionManager(
    transportFactory: _transportFactory ?? (() => WebSocketMtdsTransport()),
  );

  final _statusController = StreamController<MtdsStatus>.broadcast();
  MtdsStatus _status = const MtdsStatus(phase: MtdsStatusPhase.stopped);

  StreamSubscription<MtdsServerMessage>? _msgSub;
  Timer? _discoveryTimer;
  Timer? _drainTimer;
  bool _started = false;
  String? _boundTid;
  final _syncingTables = <String>{};
  final _pendingChanges = <String, List<ChangeMessage>>{};
  final Map<String, String> _serverSchemaHashes = {};
  Completer<void>? _readyCompleter;

  Stream<MtdsStatus> get status => _statusController.stream;

  @visibleForTesting
  MtdsSqliteStore get store => _store;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.initializing));

    final token = await tokenProvider();
    final claims = JwtPayloadClaims.decodeUnverified(token);
    _boundTid = claims.tid;

    await _store.init(tenantId: claims.tid);
    await _refreshDiscovery(force: true);

    _readyCompleter = Completer<void>();
    _msgSub = _connections.messages.listen(_onServerMessage);
    await _connectAssigned();
    await _readyCompleter!.future.timeout(const Duration(seconds: 30));

    _discoveryTimer = Timer.periodic(const Duration(hours: 1), (_) {
      unawaited(_refreshDiscovery());
    });
    _drainTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_drainMutations());
    });

    unawaited(_drainMutations());
    unawaited(syncNow());
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.connected));
  }

  Future<void> stop() async {
    _started = false;
    _discoveryTimer?.cancel();
    _drainTimer?.cancel();
    await _msgSub?.cancel();
    await _connections.close();
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.stopped));
  }

  Future<void> dispose() async {
    await stop();
    await _connections.dispose();
    await _statusController.close();
    if (_ownsHttp) _http.close();
  }

  Future<void> syncNow() async {
    if (!_started) return;
    for (final t in await _store.cursors.allStates()) {
      await _syncTable(t['table_name'] as String);
    }
  }

  Future<void> softDelete(String table, Map<String, Object?> key) =>
      _store.softDelete(table, key);

  Future<MtdsDiagnostics> diagnostics() async {
    final replica = await _store.replicaStore.load();
    final tables = await _store.cursors.allStates();
    final conn = _connections.state;
    return MtdsDiagnostics(
      replicaId: replica?.replicaId ?? _store.replicaId,
      tenantId: replica?.tenantId ?? _boundTid ?? '',
      status: _status,
      discoveryEpoch: conn?.discoveryEpoch ?? 0,
      primaryServerId: conn?.primaryServerId,
      secondaryServerId: conn?.secondaryServerId,
      primaryConnected: conn?.primaryConnected ?? false,
      secondaryConnected: conn?.secondaryConnected ?? false,
      cdcQueueDepth: await _store.outbox.queueDepth(),
      failedMutationCount: await _store.outbox.failedCount(),
      tables: [
        for (final t in tables)
          MtdsTableDiagnostics(
            tableName: t['table_name'] as String,
            schemaHash: t['schema_hash'] as String,
            serverCursor: (t['server_cursor'] as num).toInt(),
            highestNotifiedVersion:
                (t['highest_notified_version'] as num).toInt(),
          ),
      ],
      lastDiscoveryRefresh: (await _store.discoveryCache.load())?.fetchedAt,
      nextMutationSeq: replica?.nextMutationSeq,
      lastCommittedMutationSeq: replica?.lastCommittedMutationSeq,
      lastEchoedMutationSeq: replica?.lastEchoedMutationSeq,
    );
  }

  Future<void> _refreshDiscovery({bool force = false}) async {
    final cached = await _store.discoveryCache.load();
    if (!force &&
        cached != null &&
        cached.fetchedAt != null &&
        DateTime.now().difference(cached.fetchedAt!) < config.discoveryRefresh &&
        !cached.isExpired) {
      return;
    }
    try {
      final response = await _http.get(discoveryUrl);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DiscoveryError('Discovery HTTP ${response.statusCode}');
      }
      final doc = MtdsDiscoveryDocument.parse(
        jsonDecode(response.body),
        fetchedAt: DateTime.now(),
      );
      final previous = cached;
      await _store.discoveryCache.save(doc);
      if (previous != null &&
          previous.epoch != doc.epoch &&
          _connections.state != null) {
        final assignment = selectServers(tid: _boundTid!, servers: doc.servers);
        await _connections.migrate(
          newAssignment: assignment,
          discoveryEpoch: doc.epoch,
        );
      }
    } catch (e) {
      if (cached == null) {
        throw DiscoveryError('Discovery fetch failed with no cache', cause: e);
      }
    }
  }

  Future<void> _connectAssigned() async {
    final doc = await _store.discoveryCache.load();
    if (doc == null) {
      throw const DiscoveryError('No discovery document available');
    }
    final assignment = selectServers(tid: _boundTid!, servers: doc.servers);
    await _connections.connect(
      assignment: assignment,
      discoveryEpoch: doc.epoch,
      tokenProvider: tokenProvider,
      replicaId: _store.replicaId.toHex(dashed: true),
      tid: _boundTid!,
      clientSdkVersion: config.clientSdkVersion,
    );
  }

  Future<void> _drainMutations() async {
    if (!_started) return;
    final active = _connections.activeTransport;
    if (active == null || !active.isConnected) return;

    final batch = await _store.outbox.drainBatch(
      limit: config.mutationBatchSize,
      includeSent: true,
    );
    for (final row in batch) {
      try {
        final msg = row.toMutationMessage(
          replicaId: _store.replicaId,
          schemaHash: _serverSchemaHashes[row.tableName],
        );
        await _connections.send(msg);
        if (row.state == CdcMutationState.pending) {
          await _store.outbox.markSent([row.mutationSeq]);
        }
      } catch (e) {
        await _store.outbox.markFailed(row.mutationSeq, error: e.toString());
        break;
      }
    }
  }

  Future<void> _syncTable(String table) async {
    if (_syncingTables.contains(table)) return;
    final active = _connections.activeTransport;
    if (active == null || !active.isConnected) return;

    _syncingTables.add(table);
    try {
      final cursor = await _store.cursors.serverCursor(table);
      _pendingChanges[table] = [];
      await _connections.send(
        SyncRequestMessage(
          table: table,
          cursor: cursor,
          schemaHash: _serverSchemaHashes[table],
        ),
      );
    } catch (_) {
      _syncingTables.remove(table);
      rethrow;
    }
  }

  void _onServerMessage(MtdsServerMessage message) {
    unawaited(_handle(message));
  }

  Future<void> _handle(MtdsServerMessage message) async {
    switch (message) {
      case HelloAckMessage(:final schemaHashes):
        _serverSchemaHashes
          ..clear()
          ..addAll(schemaHashes);
        final ready = _readyCompleter;
        if (ready != null && !ready.isCompleted) ready.complete();
      case MutationAckMessage(:final mutationSeq, :final status, :final serverVersion, :final errorMessage):
        if (status == 'committed' || status == 'duplicate') {
          await _store.outbox.markCommitted(
            mutationSeq,
            serverVersion: serverVersion,
          );
        } else {
          await _store.outbox.markFailed(
            mutationSeq,
            error: errorMessage ?? status,
            conflict: status == 'conflict',
          );
        }
      case TableAdvancedMessage(:final table, :final throughVersion):
        await _store.cursors.noteNotification(table, throughVersion);
        final cursor = await _store.cursors.serverCursor(table);
        if (throughVersion.value > cursor.value) {
          await _syncTable(table);
        }
      case ChangeMessage():
        _pendingChanges.putIfAbsent(message.table, () => []).add(message);
      case ChangeBatchMessage(:final table, :final changes):
        _pendingChanges.putIfAbsent(table, () => []).addAll(changes);
      case SyncCompleteMessage(:final table, :final cursor):
        final changes = _pendingChanges.remove(table) ?? const [];
        await _store.inboundApply().applyChanges(
              table: table,
              changes: changes,
              advanceCursorTo: cursor,
            );
        _syncingTables.remove(table);
      case SnapshotBatchMessage(:final table, :final rows):
        final list = _pendingChanges.putIfAbsent(table, () => []);
        for (final row in rows) {
          list.add(
            ChangeMessage(
              table: table,
              operation: MtdsOperation.upsert,
              key: {'id': row['id']},
              serverVersion: ServerVersion(
                (row['mtds_lastupdated_ts'] as num?)?.toInt() ?? 0,
              ),
              row: row,
            ),
          );
        }
      case SnapshotEndMessage(:final table, :final cursor):
        final changes = _pendingChanges.remove(table) ?? const [];
        await _store.inboundApply().applyChanges(
              table: table,
              changes: changes,
              advanceCursorTo: cursor,
            );
      default:
        break;
    }
  }

  void _setStatus(MtdsStatus status) {
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }
}
