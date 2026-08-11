import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:mtds_transport_websocket/mtds_transport_websocket.dart';

import 'drift_executor.dart';

/// Public Drift-backed MTDS client.
///
/// Uses ONLY the supplied Drift database write connection.
class MtdsClient {
  MtdsClient({
    required GeneratedDatabase database,
    required this.discoveryUrl,
    required this.tokenProvider,
    this.config = const MtdsConfig(),
    MtdsTransportFactory? transportFactory,
    http.Client? httpClient,
    MtdsSqlExecutor? executor,
  })  : _database = database,
        _transportFactory = transportFactory,
        _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        _executor = executor ?? DriftMtdsSqlExecutor(database);

  final GeneratedDatabase _database;
  final Uri discoveryUrl;
  final Future<String> Function() tokenProvider;
  final MtdsConfig config;
  final MtdsTransportFactory? _transportFactory;
  final http.Client _http;
  final bool _ownsHttp;
  final MtdsSqlExecutor _executor;

  late final MtdsSqliteStore _store = MtdsSqliteStore(_executor, config: config);
  late final DualConnectionManager _connections = DualConnectionManager(
    transportFactory: _transportFactory ?? (() => WebSocketMtdsTransport()),
  );

  final _statusController = StreamController<MtdsStatus>.broadcast();
  MtdsStatus _status = const MtdsStatus(phase: MtdsStatusPhase.stopped);

  StreamSubscription<MtdsServerMessage>? _msgSub;
  StreamSubscription<DualConnectionState>? _connSub;
  Timer? _discoveryTimer;
  Timer? _drainTimer;
  bool _started = false;
  bool _syncing = false;
  String? _boundTid;
  final _syncingTables = <String>{};
  final _pendingChanges = <String, List<ChangeMessage>>{};
  /// Authoritative schema hashes from hello_ack (server allowlist).
  final Map<String, String> _serverSchemaHashes = {};
  Completer<void>? _readyCompleter;

  Stream<MtdsStatus> get status => _statusController.stream;

  @visibleForTesting
  MtdsSqliteStore get store => _store;

  @visibleForTesting
  MtdsSqlExecutor get executor => _executor;

  GeneratedDatabase get database => _database;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.initializing));

    try {
      final token = await tokenProvider();
      final claims = JwtPayloadClaims.decodeUnverified(token);
      _boundTid = claims.tid;

      await _store.init(tenantId: claims.tid);

      await _refreshDiscovery(force: true);

      _readyCompleter = Completer<void>();
      _msgSub = _connections.messages.listen(
        _onServerMessage,
        onError: (Object e) {
          _setStatus(
            MtdsStatus(
              phase: MtdsStatusPhase.degradedOneServer,
              message: e.toString(),
            ),
          );
        },
      );
      _connSub = _connections.states.listen((s) {
        final phase = !s.primaryConnected && !s.secondaryConnected
            ? MtdsStatusPhase.offline
            : (s.primaryConnected &&
                    (s.secondaryServerId == null || s.secondaryConnected))
                ? (_syncing
                    ? MtdsStatusPhase.syncing
                    : MtdsStatusPhase.connected)
                : MtdsStatusPhase.degradedOneServer;
        _setStatus(
          MtdsStatus(
            phase: phase,
            primaryConnected: s.primaryConnected,
            secondaryConnected: s.secondaryConnected,
            activeServerId: s.activeServerId,
          ),
        );
      });

      await _connectAssigned();
      await _readyCompleter!.future.timeout(const Duration(seconds: 30));

      _discoveryTimer = Timer.periodic(const Duration(hours: 1), (_) {
        unawaited(_refreshDiscovery());
      });
      _drainTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(_drainMutations());
      });

      unawaited(_drainMutations());
      unawaited(syncNow());
    } catch (e) {
      _setStatus(
        MtdsStatus(
          phase: MtdsStatusPhase.error,
          message: e.toString(),
          errorCode: e.runtimeType.toString(),
        ),
      );
      rethrow;
    }
  }

  Future<void> stop() async {
    _started = false;
    _discoveryTimer?.cancel();
    _drainTimer?.cancel();
    await _msgSub?.cancel();
    await _connSub?.cancel();
    await _connections.close();
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.stopped));
  }

  Future<void> dispose() async {
    await stop();
    await _connections.dispose();
    await _statusController.close();
    if (_ownsHttp) _http.close();
  }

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
            lastSyncAt: t['last_sync_at'] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    (t['last_sync_at'] as num).toInt(),
                  ),
          ),
      ],
      lastDiscoveryRefresh: (await _store.discoveryCache.load())?.fetchedAt,
      nextMutationSeq: replica?.nextMutationSeq,
      lastCommittedMutationSeq: replica?.lastCommittedMutationSeq,
      lastEchoedMutationSeq: replica?.lastEchoedMutationSeq,
    );
  }

  Future<void> syncNow() async {
    if (!_started) return;
    final states = await _store.cursors.allStates();
    for (final t in states) {
      final table = t['table_name'] as String;
      await _syncTable(table);
    }
  }

  Future<void> retryFailedMutations() async {
    await _store.outbox.retryFailed();
    await _drainMutations();
  }

  /// Soft-delete helper for apps (preferred over DELETE SQL).
  Future<void> softDelete(String table, Map<String, Object?> key) =>
      _store.softDelete(table, key);

  /// Token refresh hook — call after tokenProvider would return a new JWT.
  Future<void> notifyTokenRefresh() async {
    final token = await tokenProvider();
    final claims = JwtPayloadClaims.decodeUnverified(token);
    if (_boundTid != null && claims.tid != _boundTid) {
      await stop();
      throw TenantBindingError(
        'Token tid changed from $_boundTid to ${claims.tid}',
        boundTenantId: _boundTid,
        tokenTenantId: claims.tid,
      );
    }
    await _connections.refreshAuth();
  }

  Future<void> _refreshDiscovery({bool force = false}) async {
    final cached = await _store.discoveryCache.load();
    final refreshEvery = config.discoveryRefresh;

    if (!force &&
        cached != null &&
        cached.fetchedAt != null &&
        DateTime.now().difference(cached.fetchedAt!) < refreshEvery &&
        !cached.isExpired) {
      return;
    }

    try {
      final response = await _http.get(discoveryUrl);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DiscoveryError(
          'Discovery HTTP ${response.statusCode}',
        );
      }
      final doc = MtdsDiscoveryDocument.parse(
        jsonDecode(response.body),
        fetchedAt: DateTime.now(),
      );
      // Prefer document refreshAfterSeconds when shorter than config.
      final effective = Duration(seconds: doc.refreshAfterSeconds);
      if (effective < refreshEvery) {
        // still persist; timer uses config.hourly check + isExpired.
      }
      final previous = cached;
      await _store.discoveryCache.save(doc);

      if (previous != null &&
          previous.epoch != doc.epoch &&
          _connections.state != null) {
        final assignment = selectServers(
          tid: _boundTid!,
          servers: doc.servers,
        );
        await _connections.migrate(
          newAssignment: assignment,
          discoveryEpoch: doc.epoch,
        );
      }
    } catch (e) {
      if (cached == null) {
        throw DiscoveryError('Discovery fetch failed with no cache', cause: e);
      }
      // Retain last known good configuration.
    }
  }

  Future<void> _connectAssigned() async {
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.connecting));
    final doc = await _store.discoveryCache.load();
    if (doc == null) {
      throw const DiscoveryError('No discovery document available');
    }
    final assignment = selectServers(tid: _boundTid!, servers: doc.servers);
    await _connections.connect(
      assignment: assignment,
      discoveryEpoch: doc.epoch,
      tokenProvider: () async {
        final token = await tokenProvider();
        final claims = JwtPayloadClaims.decodeUnverified(token);
        if (claims.tid != _boundTid) {
          await stop();
          throw TenantBindingError(
            'Token tid changed from $_boundTid to ${claims.tid}',
            boundTenantId: _boundTid,
            tokenTenantId: claims.tid,
          );
        }
        return token;
      },
      replicaId: _store.replicaId.toHex(dashed: true),
      tid: _boundTid!,
      clientSdkVersion: config.clientSdkVersion,
    );
  }

  Future<void> _drainMutations() async {
    if (!_started) return;
    final active = _connections.activeTransport;
    if (active == null || !active.isConnected) return;

    if (config.enableCdcCompaction) {
      await _store.compactor.compactPendingUpserts();
    }

    final batch = await _store.outbox.drainBatch(
      limit: config.mutationBatchSize,
      includeSent: true,
    );
    if (batch.isEmpty) return;

    for (final row in batch) {
      try {
        final msg = row.toMutationMessage(
          replicaId: _store.replicaId,
          // Prefer server-negotiated hashes; omit if unknown (allowlist still applies).
          schemaHash: _serverSchemaHashes[row.tableName],
        );
        await _connections.send(msg);
        if (row.state == CdcMutationState.pending) {
          await _store.outbox.markSent([row.mutationSeq]);
        }
      } catch (e) {
        await _store.outbox.markFailed(
          row.mutationSeq,
          error: e.toString(),
        );
        break; // preserve ordered mutation stream
      }
    }
  }

  Future<void> _syncTable(String table) async {
    if (_syncingTables.contains(table)) return;
    final active = _connections.activeTransport;
    if (active == null || !active.isConnected) return;

    _syncingTables.add(table);
    _syncing = true;
    _setStatus(
      _status.copyWith(phase: MtdsStatusPhase.syncing),
    );

    try {
      final cursor = await _store.cursors.serverCursor(table);

      _pendingChanges[table] = [];
      await _connections.send(
        SyncRequestMessage(
          table: table,
          cursor: cursor,
          limit: config.syncBatchLimit,
          schemaHash: _serverSchemaHashes[table],
        ),
      );
      // Changes arrive asynchronously via _onServerMessage.
    } finally {
      // Table removed from syncing set on sync_complete.
    }
  }

  void _onServerMessage(MtdsServerMessage message) {
    unawaited(_handleServerMessage(message));
  }

  Future<void> _handleServerMessage(MtdsServerMessage message) async {
    switch (message) {
      case HelloAckMessage(:final schemaHashes):
        _serverSchemaHashes
          ..clear()
          ..addAll(schemaHashes);
        final ready = _readyCompleter;
        if (ready != null && !ready.isCompleted) {
          ready.complete();
        }
      case MutationAckMessage(:final mutationSeq, :final status, :final serverVersion, :final errorMessage):
        if (status == 'committed' || status == 'duplicate') {
          await _store.outbox.markCommitted(
            mutationSeq,
            serverVersion: serverVersion,
          );
        } else if (status == 'conflict') {
          await _store.outbox.markFailed(
            mutationSeq,
            error: errorMessage ?? 'conflict',
            conflict: true,
          );
        } else {
          await _store.outbox.markFailed(
            mutationSeq,
            error: errorMessage ?? status,
          );
        }
      case TableAdvancedMessage(:final table, :final throughVersion):
        await _store.cursors.noteNotification(table, throughVersion);
        final cursor = await _store.cursors.serverCursor(table);
        if (throughVersion.value > cursor.value) {
          await _syncTable(table);
        }
      case ChangeMessage():
        final list = _pendingChanges.putIfAbsent(message.table, () => []);
        list.add(message);
      case ChangeBatchMessage(:final table, :final changes):
        final list = _pendingChanges.putIfAbsent(table, () => []);
        list.addAll(changes);
      case SyncCompleteMessage(:final table, :final cursor):
        final changes = _pendingChanges.remove(table) ?? const [];
        await _store.inboundApply().applyChanges(
              table: table,
              changes: changes,
              advanceCursorTo: cursor,
            );
        _syncingTables.remove(table);
        if (_syncingTables.isEmpty) {
          _syncing = false;
          final conn = _connections.state;
          _setStatus(
            MtdsStatus(
              phase: MtdsStatusPhase.connected,
              primaryConnected: conn?.primaryConnected ?? false,
              secondaryConnected: conn?.secondaryConnected ?? false,
              activeServerId: conn?.activeServerId,
            ),
          );
        }
      case ErrorMessage(:final code, :final message, :final fatal):
        if (code == 'schema_mismatch') {
          _setStatus(
            MtdsStatus(
              phase: MtdsStatusPhase.error,
              message: message,
              errorCode: code,
            ),
          );
        }
        if (fatal) {
          await stop();
          throw ProtocolError(message);
        }
      case SnapshotBeginMessage():
        break;
      case SnapshotBatchMessage(:final table, :final rows):
        final list = _pendingChanges.putIfAbsent(table, () => []);
        for (final row in rows) {
          list.add(
            ChangeMessage(
              table: table,
              operation: MtdsOperation.upsert,
              key: Map<String, Object?>.from(row),
              serverVersion: ServerVersion(
                (row[kMtdsLastUpdatedTs] as num?)?.toInt() ?? 0,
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
      case PingMessage():
        break;
      case PongMessage():
        break;
    }
  }

  void _setStatus(MtdsStatus status) {
    _status = status;
    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }
}
