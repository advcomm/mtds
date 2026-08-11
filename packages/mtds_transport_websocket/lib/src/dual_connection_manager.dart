import 'dart:async';

import 'package:meta/meta.dart';
import 'package:mtds_core/mtds_core.dart';

import 'websocket_transport.dart';

enum DualConnectionSlot { primary, secondary }

@immutable
class DualConnectionState {
  const DualConnectionState({
    required this.primaryServerId,
    this.secondaryServerId,
    this.primaryConnected = false,
    this.secondaryConnected = false,
    this.activeSlot = DualConnectionSlot.primary,
    this.discoveryEpoch = 0,
  });

  final String primaryServerId;
  final String? secondaryServerId;
  final bool primaryConnected;
  final bool secondaryConnected;
  final DualConnectionSlot activeSlot;
  final int discoveryEpoch;

  String get activeServerId =>
      activeSlot == DualConnectionSlot.primary
          ? primaryServerId
          : (secondaryServerId ?? primaryServerId);
}

/// Manages primary + secondary WebSocket connections.
///
/// Transport-only: failover, reconnect, discovery migration. No replication.
class DualConnectionManager {
  DualConnectionManager({
    MtdsTransportFactory? transportFactory,
    ExponentialBackoff? backoff,
  })  : _transportFactory = transportFactory ??
            (() => WebSocketMtdsTransport()),
        _backoff = backoff ?? ExponentialBackoff();

  final MtdsTransportFactory _transportFactory;
  final ExponentialBackoff _backoff;

  MtdsTransport? _primary;
  MtdsTransport? _secondary;
  StreamSubscription<MtdsServerMessage>? _primarySub;
  StreamSubscription<MtdsServerMessage>? _secondarySub;

  final _messages = StreamController<MtdsServerMessage>.broadcast();
  final _stateController = StreamController<DualConnectionState>.broadcast();

  DualConnectionState? _state;
  Future<String> Function()? _tokenProvider;
  String? _replicaId;
  String? _tid;
  int _discoveryEpoch = 0;
  String _clientSdkVersion = '0.1.0';
  MtdsAuthMode _authMode = MtdsAuthMode.queryParam;
  bool _closed = false;

  Stream<MtdsServerMessage> get messages => _messages.stream;
  Stream<DualConnectionState> get states => _stateController.stream;
  DualConnectionState? get state => _state;

  MtdsTransport? get activeTransport {
    if (_state?.activeSlot == DualConnectionSlot.secondary) {
      return _secondary ?? _primary;
    }
    return _primary ?? _secondary;
  }

  /// Establish primary (and secondary if assigned).
  Future<void> connect({
    required ServerAssignment assignment,
    required int discoveryEpoch,
    required Future<String> Function() tokenProvider,
    required String replicaId,
    required String tid,
    String clientSdkVersion = '0.1.0',
    MtdsAuthMode authMode = MtdsAuthMode.queryParam,
  }) async {
    _tokenProvider = tokenProvider;
    _replicaId = replicaId;
    _tid = tid;
    _discoveryEpoch = discoveryEpoch;
    _clientSdkVersion = clientSdkVersion;
    _authMode = authMode;
    _closed = false;

    await _replacePrimary(assignment.primary);
    if (assignment.secondary != null) {
      await _replaceSecondary(assignment.secondary!);
    } else {
      await _closeSecondary();
    }

    _emitState(
      DualConnectionState(
        primaryServerId: assignment.primary.id,
        secondaryServerId: assignment.secondary?.id,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: _secondary?.isConnected ?? false,
        activeSlot: DualConnectionSlot.primary,
        discoveryEpoch: discoveryEpoch,
      ),
    );
  }

  /// Send on the active (mutation/sync) connection.
  Future<void> send(MtdsClientMessage message) async {
    final transport = activeTransport;
    if (transport == null || !transport.isConnected) {
      throw const TransportError('No active transport connection');
    }
    await transport.send(message);
  }

  /// Promote secondary immediately when primary fails.
  Future<void> failoverToSecondary() async {
    final current = _state;
    if (current == null || current.secondaryServerId == null) {
      throw const TransportError('No secondary to promote');
    }
    if (!(_secondary?.isConnected ?? false)) {
      throw const TransportError('Secondary is not connected');
    }
    _emitState(
      DualConnectionState(
        primaryServerId: current.primaryServerId,
        secondaryServerId: current.secondaryServerId,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: true,
        activeSlot: DualConnectionSlot.secondary,
        discoveryEpoch: current.discoveryEpoch,
      ),
    );
  }

  /// Discovery migration: open new endpoints, switch, close old.
  Future<void> migrate({
    required ServerAssignment newAssignment,
    required int discoveryEpoch,
  }) async {
    _discoveryEpoch = discoveryEpoch;

    final oldPrimary = _primary;
    final oldSecondary = _secondary;
    final oldPrimarySub = _primarySub;
    final oldSecondarySub = _secondarySub;
    final oldState = _state;

    // Keep old alive while establishing new.
    final newPrimary = _transportFactory();
    await _connectTransport(newPrimary, newAssignment.primary);

    MtdsTransport? newSecondary;
    if (newAssignment.secondary != null) {
      newSecondary = _transportFactory();
      await _connectTransport(newSecondary, newAssignment.secondary!);
    }

    // Switch roles.
    _primary = newPrimary;
    _secondary = newSecondary;
    _primarySub = newPrimary.messages.listen(_forwardMessage, onError: _forwardError);
    _secondarySub =
        newSecondary?.messages.listen(_forwardMessage, onError: _forwardError);

    _emitState(
      DualConnectionState(
        primaryServerId: newAssignment.primary.id,
        secondaryServerId: newAssignment.secondary?.id,
        primaryConnected: newPrimary.isConnected,
        secondaryConnected: newSecondary?.isConnected ?? false,
        activeSlot: DualConnectionSlot.primary,
        discoveryEpoch: discoveryEpoch,
      ),
    );

    // Close old when safe.
    await oldPrimarySub?.cancel();
    await oldSecondarySub?.cancel();
    await oldPrimary?.close();
    await oldSecondary?.close();
    // Silence unused.
    assert(oldState != null || oldState == null);
  }

  /// Refresh JWT on both connections; tid must remain stable (checked by caller).
  Future<void> refreshAuth() async {
    final provider = _tokenProvider;
    if (provider == null) return;
    final token = await provider();
    final msg = AuthRefreshMessage(token: token);
    if (_primary?.isConnected ?? false) {
      await _primary!.send(msg);
    }
    if (_secondary?.isConnected ?? false) {
      await _secondary!.send(msg);
    }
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
    await _messages.close();
    await _stateController.close();
  }

  /// Background reconnect for a disconnected slot.
  Future<void> ensureReconnected() async {
    if (_closed || _state == null || _tokenProvider == null) return;

    if (!(_primary?.isConnected ?? false)) {
      final endpoint = _endpointFor(_state!.primaryServerId);
      if (endpoint != null) {
        await _reconnectWithBackoff(() async {
          await _replacePrimary(endpoint);
        });
      }
    }
    final secondaryId = _state!.secondaryServerId;
    if (secondaryId != null && !(_secondary?.isConnected ?? false)) {
      final endpoint = _endpointFor(secondaryId);
      if (endpoint != null) {
        await _reconnectWithBackoff(() async {
          await _replaceSecondary(endpoint);
        });
      }
    }
    _refreshConnectionFlags();
  }

  MtdsServerEndpoint? _cachedPrimary;
  MtdsServerEndpoint? _cachedSecondary;

  MtdsServerEndpoint? _endpointFor(String id) {
    if (_cachedPrimary?.id == id) return _cachedPrimary;
    if (_cachedSecondary?.id == id) return _cachedSecondary;
    return null;
  }

  Future<void> _replacePrimary(MtdsServerEndpoint endpoint) async {
    await _primarySub?.cancel();
    await _primary?.close();
    _cachedPrimary = endpoint;
    final transport = _transportFactory();
    await _connectTransport(transport, endpoint);
    _primary = transport;
    _primarySub =
        transport.messages.listen(_forwardMessage, onError: _forwardError);
  }

  Future<void> _replaceSecondary(MtdsServerEndpoint endpoint) async {
    await _secondarySub?.cancel();
    await _secondary?.close();
    _cachedSecondary = endpoint;
    final transport = _transportFactory();
    await _connectTransport(transport, endpoint);
    _secondary = transport;
    _secondarySub =
        transport.messages.listen(_forwardMessage, onError: _forwardError);
  }

  Future<void> _closeSecondary() async {
    await _secondarySub?.cancel();
    await _secondary?.close();
    _secondary = null;
    _cachedSecondary = null;
  }

  Future<void> _connectTransport(
    MtdsTransport transport,
    MtdsServerEndpoint endpoint,
  ) async {
    final token = await _tokenProvider!();
    await transport.connect(
      MtdsConnectionOptions(
        url: endpoint.url,
        token: token,
        replicaId: _replicaId!,
        tid: _tid!,
        discoveryEpoch: _discoveryEpoch,
        serverId: endpoint.id,
        authMode: _authMode,
        clientSdkVersion: _clientSdkVersion,
      ),
    );
  }

  Future<void> _reconnectWithBackoff(Future<void> Function() connectFn) async {
    Object? last;
    for (var i = 0; i < 10; i++) {
      if (_closed) return;
      try {
        await connectFn();
        return;
      } catch (e) {
        last = e;
        await Future<void>.delayed(_backoff.delayForAttempt(i));
      }
    }
    throw TransportError('Background reconnect failed', cause: last);
  }

  void _forwardMessage(MtdsServerMessage msg) {
    if (!_messages.isClosed) _messages.add(msg);
  }

  void _forwardError(Object error) {
    if (!_messages.isClosed) _messages.addError(error);
    // Opportunistic failover if primary errored and secondary is up.
    final st = _state;
    if (st != null &&
        st.activeSlot == DualConnectionSlot.primary &&
        (_secondary?.isConnected ?? false)) {
      unawaited(failoverToSecondary().catchError((_) {}));
    }
  }

  void _emitState(DualConnectionState state) {
    _state = state;
    if (!_stateController.isClosed) _stateController.add(state);
  }

  void _refreshConnectionFlags() {
    final st = _state;
    if (st == null) return;
    _emitState(
      DualConnectionState(
        primaryServerId: st.primaryServerId,
        secondaryServerId: st.secondaryServerId,
        primaryConnected: _primary?.isConnected ?? false,
        secondaryConnected: _secondary?.isConnected ?? false,
        activeSlot: st.activeSlot,
        discoveryEpoch: st.discoveryEpoch,
      ),
    );
  }
}
