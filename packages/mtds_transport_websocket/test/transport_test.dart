import 'package:mtds_core/mtds_core.dart';
import 'package:mtds_transport_websocket/mtds_transport_websocket.dart';
import 'package:test/test.dart';

void main() {
  test('DualConnectionState activeServerId follows slot', () {
    const state = DualConnectionState(
      primaryServerId: 'a',
      secondaryServerId: 'b',
      activeSlot: DualConnectionSlot.secondary,
    );
    expect(state.activeServerId, 'b');
  });

  test('ServerAssignment from discovery drives dual connect options', () {
    final doc = MtdsDiscoveryDocument.parse({
      'version': 1,
      'epoch': 1,
      'refreshAfterSeconds': 10,
      'servers': [
        {'id': 'a', 'url': 'ws://localhost:1'},
        {'id': 'b', 'url': 'ws://localhost:2'},
      ],
    });
    final assignment = selectServers(tid: 't', servers: doc.servers);
    expect(assignment.primary.id, isNot(assignment.secondary!.id));
  });
}
