import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_sqlite/mtds_sqlite.dart';
import 'package:mtds_transport_http3/mtds_transport_http3.dart';
import 'package:mtds_transport_websocket/mtds_transport_websocket.dart';

import 'drift_executor.dart';

/// Public Drift-backed MTDS client.
///
/// Uses ONLY the supplied Drift database write connection.
///
/// By default uses V1 [DualConnectionManager] + WebSocket messages.
/// Pass [sessionTransport] (or set [useHttpTransport]) for V2 session APIs.
class MtdsClient {
  MtdsClient({
    required GeneratedDatabase database,
    required this.discoveryUrl,
    required this.tokenProvider,
    this.config = const MtdsConfig(),
    MtdsTransportFactory? transportFactory,
    MtdsSessionTransport? sessionTransport,
    this.useHttpTransport = false,
    http.Client? httpClient,
    MtdsSqlExecutor? executor,
  })  : _database = database,
        _transportFactory = transportFactory,
        _sessionTransport = sessionTransport,
        _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        _executor = executor ?? DriftMtdsSqlExecutor(database);

  final GeneratedDatabase _database;
  final Uri discoveryUrl;
  final Future<String> Function() tokenProvider;
  final MtdsConfig config;
  final MtdsTransportFactory? _transportFactory;
  final MtdsSessionTransport? _sessionTransport;
  final bool useHttpTransport;
  final http.Client _http;
  final bool _ownsHttp;
  final MtdsSqlExecutor _executor;

  late final MtdsSqliteStore _store = MtdsSqliteStore(_executor, config: config);
  late final DualConnectionManager _connections = DualConnectionManager(
    transportFactory: _transportFactory ?? (() => WebSocketMtdsTransport()),
  );
  DualSessionManager? _sessions;
  MtdsReplicationEngine? _replicationEngine;
  MtdsSyncStatus? _syncStatus;

  final _statusController = StreamController<MtdsStatus>.broadcast();
  MtdsStatus _status = const MtdsStatus(phase: MtdsStatusPhase.stopped);
  MtdsClientState _clientState = const MtdsClientState();

  StreamSubscription<MtdsServerMessage>? _msgSub;
  StreamSubscription<DualConnectionState>? _connSub;
  StreamSubscription<MtdsNotification>? _notificationSub;
  StreamSubscription<DualSessionState>? _sessionStateSub;
  Timer? _discoveryTimer;
  Timer? _drainTimer;
  bool _started = false;
  bool _syncing = false;
  String? _boundTid;
  final _syncingTables = <String>{};
  final _pendingChanges = <String, List<ChangeMessage>>{};
  /// Authoritative schema hashes from hello_ack / schema endpoint (server allowlist).
  final Map<String, String> _serverSchemaHashes = {};
  Completer<void>? _readyCompleter;
  int _failoverCount = 0;

  bool get _useSessions =>
      useHttpTransport || _sessionTransport != null;

  bool get _useV3Replication =>
      _useSessions && config.preferV3Replication;

  Stream<MtdsStatus> get status => _statusController.stream;

  MtdsClientState get clientState => _clientState;

  /// Latest opaque-cursor sync status (session/v3 path).
  MtdsSyncStatus? get syncStatus => _syncStatus;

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

      if (_useSessions) {
        await _startSessionPath();
      } else {
        await _startMessagePath();
      }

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

  Future<void> _startMessagePath() async {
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
  }

  Future<void> _startSessionPath() async {
    final transport = _sessionTransport ??
        TransportFallbackChain(
          preferredTransports: config.preferredTransports,
        );
    _sessions = DualSessionManager(sessionTransport: transport);
    _notificationSub = _sessions!.notifications.listen(
      _onNotification,
      onError: (Object e) {
        _setStatus(
          MtdsStatus(
            phase: MtdsStatusPhase.degradedOneServer,
            message: e.toString(),
          ),
        );
      },
    );
    _sessionStateSub = _sessions!.states.listen((s) {
      _failoverCount = s.failoverCount;
      _updateClientStateFromSession(s);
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
    await _connectAssignedSessions();
    if (_useV3Replication) {
      _ensureReplicationEngine();
    }
    // Session transports do not send hello_ack; mark ready when connected.
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.complete();
    }
  }

  void _ensureReplicationEngine() {
    final sessions = _sessions;
    if (sessions == null) return;
    _replicationEngine = MtdsReplicationEngine(
      pullClient: SessionPullClient(sessions.pullV3),
      stateStore: SqliteReplicationStatePort(
        executor: _executor,
        localReplicaId: _store.replicaId,
      ),
    );
  }

  void _updateClientStateFromSession(DualSessionState s) {
    final ids = [
      s.primaryTransportId,
      s.secondaryTransportId,
    ].whereType<String>();
    _clientState = _clientState.copyWith(
      connectedHttp3: ids.contains(kMtdsTransportHttp3V2),
      connectedHttp2: ids.contains(kMtdsTransportHttp2V2),
      fallbackWebSocket: ids.contains(kMtdsTransportWebSocketV1),
      degradedOneServer: s.secondaryServerId != null &&
          s.primaryConnected != s.secondaryConnected,
      offline: !s.primaryConnected && !s.secondaryConnected,
      syncing: _syncing,
    );
  }

  Future<void> stop() async {
    _started = false;
    _discoveryTimer?.cancel();
    _drainTimer?.cancel();
    await _msgSub?.cancel();
    await _connSub?.cancel();
    await _notificationSub?.cancel();
    await _sessionStateSub?.cancel();
    await _connections.close();
    await _sessions?.close();
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.stopped));
  }

  Future<void> dispose() async {
    await stop();
    await _connections.dispose();
    await _sessions?.dispose();
    await _statusController.close();
    if (_ownsHttp) _http.close();
  }

  Future<MtdsDiagnostics> diagnostics() async {
    final replica = await _store.replicaStore.load();
    final tables = await _store.cursors.allStates();
    final conn = _connections.state;
    final sess = _sessions?.state;
    return MtdsDiagnostics(
      replicaId: replica?.replicaId ?? _store.replicaId,
      tenantId: replica?.tenantId ?? _boundTid ?? '',
      status: _status,
      discoveryEpoch: sess?.discoveryEpoch ?? conn?.discoveryEpoch ?? 0,
      primaryServerId: sess?.primaryServerId ?? conn?.primaryServerId,
      secondaryServerId: sess?.secondaryServerId ?? conn?.secondaryServerId,
      primaryConnected:
          sess?.primaryConnected ?? conn?.primaryConnected ?? false,
      secondaryConnected:
          sess?.secondaryConnected ?? conn?.secondaryConnected ?? false,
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
      clientState: _clientState,
      http3Supported: _clientState.connectedHttp3 ||
          config.preferredTransports.contains(kMtdsTransportHttp3V2),
      http3Active: _clientState.connectedHttp3,
      httpFallbackReason: null,
      failoverCount: _failoverCount,
      activeSyncStreams: _syncingTables.length,
      transportByServer: {
        if (sess?.primaryServerId != null && sess?.primaryTransportId != null)
          sess!.primaryServerId: sess.primaryTransportId!,
        if (sess?.secondaryServerId != null &&
            sess?.secondaryTransportId != null)
          sess!.secondaryServerId!: sess.secondaryTransportId!,
      },
      primarySession: sess == null
          ? null
          : MtdsSessionDiagnostics(
              serverId: sess.primaryServerId,
              transportId: sess.primaryTransportId,
              connected: sess.primaryConnected,
            ),
      secondarySession: sess?.secondaryServerId == null
          ? null
          : MtdsSessionDiagnostics(
              serverId: sess!.secondaryServerId!,
              transportId: sess.secondaryTransportId,
              connected: sess.secondaryConnected,
            ),
    );
  }

  Future<void> syncNow() async {
    if (!_started) return;

    if (_useV3Replication) {
      await _syncViaV3();
      return;
    }

    final states = await _store.cursors.allStates();
    for (final t in states) {
      final table = t['table_name'] as String;
      await _syncTable(table);
    }
  }

  Future<void> _syncViaV3() async {
    _ensureReplicationEngine();
    final engine = _replicationEngine;
    final sessions = _sessions;
    if (engine == null || sessions == null) return;

    _syncing = true;
    _clientState = _clientState.copyWith(syncing: true);
    _setStatus(_status.copyWith(phase: MtdsStatusPhase.syncing));
    try {
      _syncStatus = await engine.sync();
      if (_syncStatus?.phase == MtdsSyncPhase.resnapshotRequired) {
        await _resnapshotViaV3();
        _syncStatus = await engine.sync();
      }
    } finally {
      _syncing = false;
      _clientState = _clientState.copyWith(syncing: false);
      final sess = _sessions?.state;
      _setStatus(
        MtdsStatus(
          phase: MtdsStatusPhase.connected,
          primaryConnected: sess?.primaryConnected ?? false,
          secondaryConnected: sess?.secondaryConnected ?? false,
          activeServerId: sess?.activeServerId,
        ),
      );
    }
  }

  Future<void> _resnapshotViaV3() async {
    final sessions = _sessions;
    final engine = _replicationEngine;
    if (sessions == null || engine == null) return;

    engine.snapshots.beginDownload();
    final snap = await sessions.snapshotV3();
    final cursorRaw = snap['cursor'] as String?;
    if (cursorRaw == null || cursorRaw.isEmpty) {
      throw const ProtocolError('v3 snapshot missing cursor');
    }
    final cursor = MtdsCursor.fromTrustedValue(cursorRaw);
    final generation = (snap['generation'] as num?)?.toInt();
    final tables = (snap['tables'] as List<dynamic>? ?? const [])
        .map((e) => Map<String, Object?>.from(e as Map))
        .toList();

    final transactions = <MtdsPullTransaction>[];
    for (final tableBatch in tables) {
      final table = tableBatch['table'] as String;
      final rows = (tableBatch['rows'] as List<dynamic>? ?? const [])
          .map((r) => Map<String, Object?>.from(r as Map))
          .toList();
      if (rows.isEmpty) continue;
      transactions.add(
        MtdsPullTransaction(
          txId: 'snapshot:$table',
          commitSeq: (snap['commitSeq'] as num?)?.toInt() ?? 0,
          commitTs: snap['commitTs']?.toString() ?? '0',
          operations: [
            for (final row in rows)
              MtdsPullOperation(
                table: table,
                operation: 'upsert',
                primaryKey: {
                  'id': row['id'],
                },
                row: row,
                mtdsLastModifiedTs:
                    (row[kMtdsLastUpdatedTs] as num?)?.toInt() ?? 0,
                origin: const MtdsPullOrigin(),
              ),
          ],
        ),
      );
    }

    await SqliteReplicationStatePort(
      executor: _executor,
      localReplicaId: _store.replicaId,
    ).persistAppliedBatch(
      transactions: transactions,
      nextCursor: cursor,
      subscriptionId: kMtdsDefaultSubscriptionId,
      generation: generation,
    );
    engine.snapshots.complete(cursor);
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
    if (!_useSessions) {
      await _connections.refreshAuth();
    }
    // HTTP sessions use Bearer token per request via tokenProvider on reconnect.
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
      final previous = cached;
      await _store.discoveryCache.save(doc);

      if (previous != null && previous.epoch != doc.epoch) {
        final assignment = selectServers(
          tid: _boundTid!,
          servers: doc.servers,
        );
        if (_useSessions && _sessions?.state != null) {
          await _sessions!.migrate(
            newAssignment: assignment,
            discoveryEpoch: doc.epoch,
          );
        } else if (!_useSessions && _connections.state != null) {
          await _connections.migrate(
            newAssignment: assignment,
            discoveryEpoch: doc.epoch,
          );
        }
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
      tokenProvider: _secureToken,
      replicaId: _store.replicaId.toHex(dashed: true),
      tid: _boundTid!,
      clientSdkVersion: config.clientSdkVersion,
    );
  }

  Future<void> _connectAssignedSessions() async {
    _setStatus(const MtdsStatus(phase: MtdsStatusPhase.connecting));
    final doc = await _store.discoveryCache.load();
    if (doc == null) {
      throw const DiscoveryError('No discovery document available');
    }
    final assignment = selectServers(tid: _boundTid!, servers: doc.servers);
    await _sessions!.connect(
      assignment: assignment,
      discoveryEpoch: doc.epoch,
      tokenProvider: _secureToken,
      replicaId: _store.replicaId.toHex(dashed: true),
      tid: _boundTid!,
      clientSdkVersion: config.clientSdkVersion,
      preferredTransports: config.preferredTransports,
    );
  }

  Future<String> _secureToken() async {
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
  }

  Future<void> _drainMutations() async {
    if (!_started) return;

    if (_useSessions) {
      await _drainMutationsViaSession();
      return;
    }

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
        break;
      }
    }
  }

  Future<void> _drainMutationsViaSession() async {
    final sessions = _sessions;
    final active = sessions?.activeSession;
    if (sessions == null || active == null || !active.isConnected) return;

    if (config.enableCdcCompaction) {
      await _store.compactor.compactPendingUpserts();
    }

    final batch = await _store.outbox.drainBatch(
      limit: config.mutationBatchSize,
      includeSent: true,
    );
    if (batch.isEmpty) return;

    final mutations = <MtdsMutation>[];
    for (final row in batch) {
      final msg = row.toMutationMessage(
        replicaId: _store.replicaId,
        schemaHash: _serverSchemaHashes[row.tableName],
      );
      mutations.add(
        MtdsMutation(
          mutationSeq: msg.mutationSeq,
          table: msg.table,
          operation: msg.operation,
          key: msg.key,
          baseVersion: msg.baseVersion,
          payload: msg.payload,
          transactionId: msg.transactionId,
          schemaHash: msg.schemaHash,
        ),
      );
    }

    try {
      final pending = batch
          .where((r) => r.state == CdcMutationState.pending)
          .map((r) => r.mutationSeq)
          .toList();
      if (pending.isNotEmpty) {
        await _store.outbox.markSent(pending);
      }
      final results = await sessions.submitMutations(mutations);
      for (final result in results) {
        await _applyMutationResult(result);
      }
    } catch (e) {
      if (batch.isNotEmpty) {
        await _store.outbox.markFailed(
          batch.first.mutationSeq,
          error: e.toString(),
        );
      }
    }
  }

  Future<void> _applyMutationResult(MtdsMutationResult result) async {
    if (result.status == 'committed' || result.status == 'duplicate') {
      await _store.outbox.markCommitted(
        result.mutationSeq,
        serverVersion: result.serverVersion,
      );
    } else if (result.status == 'conflict') {
      await _store.outbox.markFailed(
        result.mutationSeq,
        error: result.errorMessage ?? 'conflict',
        conflict: true,
      );
    } else {
      await _store.outbox.markFailed(
        result.mutationSeq,
        error: result.errorMessage ?? result.status,
      );
    }
  }

  Future<void> _syncTable(String table) async {
    if (_syncingTables.contains(table)) return;

    if (_useSessions) {
      await _syncTableViaSession(table);
      return;
    }

    final active = _connections.activeTransport;
    if (active == null || !active.isConnected) return;

    _syncingTables.add(table);
    _syncing = true;
    _setStatus(_status.copyWith(phase: MtdsStatusPhase.syncing));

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
    } finally {
      // Table removed from syncing set on sync_complete.
    }
  }

  Future<void> _syncTableViaSession(String table) async {
    final sessions = _sessions;
    if (sessions == null || sessions.activeSession?.isConnected != true) {
      return;
    }
    if (_syncingTables.length >= config.maxConcurrentSyncStreams) return;

    _syncingTables.add(table);
    _syncing = true;
    _clientState = _clientState.copyWith(syncing: true);
    _setStatus(_status.copyWith(phase: MtdsStatusPhase.syncing));

    try {
      final cursor = await _store.cursors.serverCursor(table);
      final changes = <ChangeMessage>[];
      ServerVersion? completeCursor;
      await for (final frame in sessions.syncTable(
        MtdsSyncRequest(
          table: table,
          cursor: cursor,
          limit: config.syncBatchSize,
          schemaHash: _serverSchemaHashes[table],
        ),
      )) {
        switch (frame) {
          case MtdsRemoteChangeRecord():
            changes.add(
              ChangeMessage(
                table: frame.table,
                operation: frame.operation,
                key: frame.key,
                serverVersion: frame.serverVersion,
                originReplicaId: frame.originReplicaId,
                originMutationSeq: frame.originMutationSeq,
                row: frame.row,
                transactionId: frame.transactionId,
              ),
            );
          case MtdsSyncComplete(:final cursor):
            completeCursor = cursor;
        }
      }
      if (completeCursor != null) {
        await _store.inboundApply().applyChanges(
              table: table,
              changes: changes,
              advanceCursorTo: completeCursor,
            );
      }
    } finally {
      _syncingTables.remove(table);
      if (_syncingTables.isEmpty) {
        _syncing = false;
        _clientState = _clientState.copyWith(syncing: false);
        final sess = _sessions?.state;
        _setStatus(
          MtdsStatus(
            phase: MtdsStatusPhase.connected,
            primaryConnected: sess?.primaryConnected ?? false,
            secondaryConnected: sess?.secondaryConnected ?? false,
            activeServerId: sess?.activeServerId,
          ),
        );
      }
    }
  }

  void _onNotification(MtdsNotification notification) {
    unawaited(_handleNotification(notification));
  }

  Future<void> _handleNotification(MtdsNotification notification) async {
    if (_useV3Replication) {
      await _handleNotificationV3(notification);
      return;
    }

    switch (notification) {
      case MtdsTableAdvancedNotification(:final table, :final throughVersion):
        await _store.cursors.noteNotification(table, throughVersion);
        final cursor = await _store.cursors.serverCursor(table);
        if (throughVersion.value > cursor.value) {
          await _syncTable(table);
        }
      case MtdsErrorNotification(:final code, :final message, :final fatal):
        if (code == MtdsV2ErrorCodes.schemaMismatch) {
          _clientState = _clientState.copyWith(schemaMismatch: true);
          _setStatus(
            MtdsStatus(
              phase: MtdsStatusPhase.error,
              message: message,
              errorCode: code,
            ),
          );
        }
        if (code == MtdsV2ErrorCodes.authRequired) {
          _clientState = _clientState.copyWith(authRequired: true);
        }
        if (fatal) {
          await stop();
          throw ProtocolError(message);
        }
      case MtdsHeartbeatNotification():
      case MtdsDatabaseAdvancedNotification():
      case MtdsTokenExpiringNotification():
      case MtdsServerDrainingNotification():
      case MtdsDiscoveryStaleNotification():
        break;
    }
  }

  Future<void> _handleNotificationV3(MtdsNotification notification) async {
    _ensureReplicationEngine();
    final engine = _replicationEngine;
    if (engine == null) return;

    switch (notification) {
      case MtdsTableAdvancedNotification():
      case MtdsDatabaseAdvancedNotification():
        engine.onNotification();
        await engine.handlePendingWakeups();
        _syncStatus = engine.status;
        if (_syncStatus?.phase == MtdsSyncPhase.resnapshotRequired) {
          await _resnapshotViaV3();
          _syncStatus = await engine.sync();
        }
      case MtdsErrorNotification(:final code, :final message, :final fatal):
        if (code == MtdsV2ErrorCodes.schemaMismatch) {
          _clientState = _clientState.copyWith(schemaMismatch: true);
          _setStatus(
            MtdsStatus(
              phase: MtdsStatusPhase.error,
              message: message,
              errorCode: code,
            ),
          );
        }
        if (code == MtdsV2ErrorCodes.authRequired) {
          _clientState = _clientState.copyWith(authRequired: true);
        }
        if (fatal) {
          await stop();
          throw ProtocolError(message);
        }
      case MtdsHeartbeatNotification():
      case MtdsTokenExpiringNotification():
      case MtdsServerDrainingNotification():
      case MtdsDiscoveryStaleNotification():
        break;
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
      case MutationAckMessage(
          :final mutationSeq,
          :final status,
          :final serverVersion,
          :final errorMessage
        ):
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
