import 'dart:async';

import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';

enum DualSessionSlot { primary, secondary }

@immutable
class DualSessionState {
  const DualSessionState({
    required this.primaryServerId,
    this.secondaryServerId,
    this.primaryConnected = false,
    this.secondaryConnected = false,
    this.activeSlot = DualSessionSlot.primary,
    this.discoveryEpoch = 0,
    this.primaryTransportId,
    this.secondaryTransportId,
    this.failoverCount = 0,
  });

  final String primaryServerId;
  final String? secondaryServerId;
  final bool primaryConnected;
  final bool secondaryConnected;
  final DualSessionSlot activeSlot;
  final int discoveryEpoch;
  final String? primaryTransportId;
  final String? secondaryTransportId;
  final int failoverCount;

  String get activeServerId => activeSlot == DualSessionSlot.primary
      ? primaryServerId
      : (secondaryServerId ?? primaryServerId);

  MtdsTransportSession? activeOf(
    MtdsTransportSession? primary,
    MtdsTransportSession? secondary,
  ) {
    if (activeSlot == DualSessionSlot.secondary) {
      return secondary ?? primary;
    }
    return primary ?? secondary;
  }
}

/// Primary + secondary [MtdsTransportSession] with hot-standby failover.
///
/// Both sessions open `/events`; mutations/sync use the active slot.
class DualSessionManager {
  DualSessionManager({
    required MtdsSessionTransport sessionTransport,
    ExponentialBackoff? backoff,
  })  : _transport = sessionTransport,
        _backoff = backoff ?? ExponentialBackoff();

  final MtdsSessionTransport _transport;
  final ExponentialBackoff _backoff;

  MtdsTransportSession? _primary;
  MtdsTransportSession? _secondary;
  StreamSubscription<MtdsNotification>? _primarySub;
  StreamSubscription<MtdsNotification>? _secondarySub;

  final _notifications = StreamController<MtdsNotification>.broadcast();
  final _stateController = StreamController<DualSessionState>.broadcast();

  DualSessionState? _state;
  Future<String> Function()? _tokenProvider;
  String? _replicaId;
  String? _tid;
  int _discoveryEpoch = 0;
  String _clientSdkVersion = '0.1.0';
  List<String> _preferredTransports = kMtdsDefaultPreferredTransports;
  bool _closed = false;
  int _failoverCount = 0;

  Stream<MtdsNotification> get notifications => _notifications.stream;
  Stream<DualSessionState> get states => _stateController.stream;
  DualSessionState? get state => _state;

  MtdsTransportSession? get activeSession =>
      _state?.activeOf(_primary, _secondary);

  Future<void> connect({
    required ServerAssignment assignment,
    required int discoveryEpoch,
    required Future<String> Function() tokenProvider,
    required String replicaId,
    required String tid,
    String clientSdkVersion = '0.1.0',
    List<String> preferredTransports = kMtdsDefaultPreferredTransports,
  }) async {
    _tokenProvider = tokenProvider;
    _replicaId = replicaId;
    _tid = tid;
    _discoveryEpoch = discoveryEpoch;
    _clientSdkVersion = clientSdkVersion;
    _preferredTransports = preferredTransports;
    _closed = false;

    await _replacePrimary(assignment.primary);
    if (assignment.secondary != null) {
      await _replaceSecondary(assignment.secondary!);
    } else {
      await _closeSecondary();
    }

    _emitState(
      DualSessionState(
        primaryServerId: assignment.primary.id,
        secondaryServerId: assignment.secondary?.id,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: _secondary?.isConnected ?? false,
        activeSlot: DualSessionSlot.primary,
        discoveryEpoch: discoveryEpoch,
        primaryTransportId: _primary?.transportId,
        secondaryTransportId: _secondary?.transportId,
        failoverCount: _failoverCount,
      ),
    );
  }

  Future<List<MtdsMutationResult>> submitMutations(
    List<MtdsMutation> mutations,
  ) async {
    final session = activeSession;
    if (session == null || !session.isConnected) {
      throw const TransportError('No active session');
    }
    try {
      return await session.submitMutations(mutations);
    } catch (e) {
      await _maybeFailover(e);
      final retry = activeSession;
      if (retry == null || !retry.isConnected) rethrow;
      return retry.submitMutations(mutations);
    }
  }

  Stream<MtdsRemoteChange> syncTable(MtdsSyncRequest request) {
    final session = activeSession;
    if (session == null || !session.isConnected) {
      return Stream.error(const TransportError('No active session'));
    }
    return session.syncTable(request);
  }

  Stream<MtdsSnapshotChunk> snapshot(MtdsSnapshotRequest request) {
    final session = activeSession;
    if (session == null || !session.isConnected) {
      return Stream.error(const TransportError('No active session'));
    }
    return session.snapshot(request);
  }

  Future<MtdsPullResponse> pullV3(MtdsPullRequest request) async {
    final session = activeSession;
    if (session == null || !session.isConnected) {
      throw const TransportError('No active session');
    }
    try {
      return await session.pullV3(request);
    } catch (e) {
      if (e is MtdsSyncError) rethrow;
      await _maybeFailover(e);
      final retry = activeSession;
      if (retry == null || !retry.isConnected) rethrow;
      return retry.pullV3(request);
    }
  }

  Future<Map<String, Object?>> snapshotV3({
    String subscriptionId = kMtdsDefaultSubscriptionId,
    List<String>? tables,
  }) async {
    final session = activeSession;
    if (session == null || !session.isConnected) {
      throw const TransportError('No active session');
    }
    try {
      return await session.snapshotV3(
        subscriptionId: subscriptionId,
        tables: tables,
      );
    } catch (e) {
      if (e is MtdsSyncError) rethrow;
      await _maybeFailover(e);
      final retry = activeSession;
      if (retry == null || !retry.isConnected) rethrow;
      return retry.snapshotV3(subscriptionId: subscriptionId, tables: tables);
    }
  }

  Future<void> failoverToSecondary() async {
    final current = _state;
    if (current == null || current.secondaryServerId == null) {
      throw const TransportError('No secondary to promote');
    }
    if (!(_secondary?.isConnected ?? false)) {
      throw const TransportError('Secondary is not connected');
    }
    _failoverCount += 1;
    _emitState(
      DualSessionState(
        primaryServerId: current.primaryServerId,
        secondaryServerId: current.secondaryServerId,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: true,
        activeSlot: DualSessionSlot.secondary,
        discoveryEpoch: current.discoveryEpoch,
        primaryTransportId: _primary?.transportId,
        secondaryTransportId: _secondary?.transportId,
        failoverCount: _failoverCount,
      ),
    );
  }

  Future<void> migrate({
    required ServerAssignment newAssignment,
    required int discoveryEpoch,
  }) async {
    _discoveryEpoch = discoveryEpoch;
    final oldPrimary = _primary;
    final oldSecondary = _secondary;
    final oldPrimarySub = _primarySub;
    final oldSecondarySub = _secondarySub;

    final newPrimary = await _openSession(newAssignment.primary);
    MtdsTransportSession? newSecondary;
    if (newAssignment.secondary != null) {
      newSecondary = await _openSession(newAssignment.secondary!);
    }

    _primary = newPrimary;
    _secondary = newSecondary;
    _primarySub =
        newPrimary.notifications.listen(_forward, onError: _forwardError);
    _secondarySub =
        newSecondary?.notifications.listen(_forward, onError: _forwardError);

    _emitState(
      DualSessionState(
        primaryServerId: newAssignment.primary.id,
        secondaryServerId: newAssignment.secondary?.id,
        primaryConnected: newPrimary.isConnected,
        secondaryConnected: newSecondary?.isConnected ?? false,
        activeSlot: DualSessionSlot.primary,
        discoveryEpoch: discoveryEpoch,
        primaryTransportId: newPrimary.transportId,
        secondaryTransportId: newSecondary?.transportId,
        failoverCount: _failoverCount,
      ),
    );

    await oldPrimarySub?.cancel();
    await oldSecondarySub?.cancel();
    await oldPrimary?.close();
    await oldSecondary?.close();
  }

  Future<void> close() async {
    _closed = true;
    await _primarySub?.cancel();
    await _secondarySub?.cancel();
    await _primary?.close();
    await _secondary?.close();
    _primary = null;
    _secondary = null;
  }

  Future<void> dispose() async {
    await close();
    await _notifications.close();
    await _stateController.close();
  }

  MtdsServerEndpoint? _cachedPrimary;

  Future<void> _replacePrimary(MtdsServerEndpoint endpoint) async {
    await _primarySub?.cancel();
    await _primary?.close();
    _cachedPrimary = endpoint;
    final session = await _openSession(endpoint);
    _primary = session;
    _primarySub =
        session.notifications.listen(_forward, onError: _forwardError);
  }

  Future<void> _replaceSecondary(MtdsServerEndpoint endpoint) async {
    await _secondarySub?.cancel();
    await _secondary?.close();
    final session = await _openSession(endpoint);
    _secondary = session;
    _secondarySub =
        session.notifications.listen(_forward, onError: _forwardError);
  }

  Future<void> _closeSecondary() async {
    await _secondarySub?.cancel();
    await _secondary?.close();
    _secondary = null;
  }

  Future<MtdsTransportSession> _openSession(MtdsServerEndpoint endpoint) async {
    final token = await _tokenProvider!();
    return _transport.connect(
      MtdsConnectOptions(
        url: endpoint.url,
        token: token,
        replicaId: _replicaId!,
        tid: _tid!,
        discoveryEpoch: _discoveryEpoch,
        serverId: endpoint.id,
        clientSdkVersion: _clientSdkVersion,
        preferredTransports: _preferredTransports,
      ),
    );
  }

  Future<void> _maybeFailover(Object error) async {
    final st = _state;
    if (st == null) return;
    if (st.activeSlot == DualSessionSlot.primary &&
        (_secondary?.isConnected ?? false)) {
      await failoverToSecondary();
      // Background reconnect primary.
      final endpoint = _cachedPrimary;
      if (endpoint != null) {
        unawaited(_reconnectPrimary(endpoint));
      }
    }
  }

  Future<void> _reconnectPrimary(MtdsServerEndpoint endpoint) async {
    for (var i = 0; i < 10; i++) {
      if (_closed) return;
      try {
        await _replacePrimary(endpoint);
        _refreshFlags();
        return;
      } catch (_) {
        await Future<void>.delayed(_backoff.delayForAttempt(i));
      }
    }
  }

  void _forward(MtdsNotification n) {
    if (!_notifications.isClosed) _notifications.add(n);
  }

  void _forwardError(Object error) {
    if (!_notifications.isClosed) _notifications.addError(error);
    unawaited(_maybeFailover(error).catchError((_) {}));
  }

  void _emitState(DualSessionState state) {
    _state = state;
    if (!_stateController.isClosed) _stateController.add(state);
  }

  void _refreshFlags() {
    final st = _state;
    if (st == null) return;
    _emitState(
      DualSessionState(
        primaryServerId: st.primaryServerId,
        secondaryServerId: st.secondaryServerId,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: _secondary?.isConnected ?? false,
        activeSlot: st.activeSlot,
        discoveryEpoch: st.discoveryEpoch,
        primaryTransportId: _primary?.transportId,
        secondaryTransportId: _secondary?.transportId,
        failoverCount: _failoverCount,
      ),
    );
  }
}
