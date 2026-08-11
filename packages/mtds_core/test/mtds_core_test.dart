import 'package:mtds_core/mtds_core.dart';
import 'package:test/test.dart';

void main() {
  group('selectServerIndices', () {
    test('N=1 has primary only', () {
      final r = selectServerIndices(tid: 'tenant-a', n: 1);
      expect(r.primaryIndex, 0);
      expect(r.secondaryIndex, isNull);
    });

    test('N=2 secondary differs from primary', () {
      for (final tid in ['a', 'b', 'tenant-1', 'tid-xyz', '42']) {
        final r = selectServerIndices(tid: tid, n: 2);
        expect(r.primaryIndex, inInclusiveRange(0, 1));
        expect(r.secondaryIndex, isNotNull);
        expect(r.secondaryIndex, isNot(r.primaryIndex));
        expect(r.secondaryIndex, inInclusiveRange(0, 1));
      }
    });

    test('N=5 secondary never equals primary and stays in range', () {
      for (var i = 0; i < 50; i++) {
        final r = selectServerIndices(tid: 'tenant-$i', n: 5);
        expect(r.primaryIndex, inInclusiveRange(0, 4));
        expect(r.secondaryIndex, isNotNull);
        expect(r.secondaryIndex, isNot(r.primaryIndex));
        expect(r.secondaryIndex, inInclusiveRange(0, 4));
      }
    });

    test('mapping matches documented formula', () {
      final h = hashTidToBigInt('stable-tid');
      const n = 5;
      final expectedPrimary = (h % BigInt.from(n)).toInt();
      final candidate = (h % BigInt.from(n - 1)).toInt();
      final expectedSecondary =
          candidate >= expectedPrimary ? candidate + 1 : candidate;

      final r = selectServerIndices(tid: 'stable-tid', n: n);
      expect(r.primaryIndex, expectedPrimary);
      expect(r.secondaryIndex, expectedSecondary);
    });

    test('selectServers preserves order and endpoints', () {
      final doc = MtdsDiscoveryDocument.parse({
        'version': 1,
        'epoch': 1,
        'refreshAfterSeconds': 86400,
        'servers': [
          {'id': 'a', 'url': 'wss://a.example.com'},
          {'id': 'b', 'url': 'wss://b.example.com'},
          {'id': 'c', 'url': 'wss://c.example.com'},
        ],
      });
      final assignment =
          selectServers(tid: 't1', servers: doc.servers);
      expect(assignment.primary, same(doc.servers[assignment.primaryIndex]));
      expect(
        assignment.secondary,
        same(doc.servers[assignment.secondaryIndex!]),
      );
    });
  });

  group('MtdsDiscoveryDocument', () {
    test('parses valid document', () {
      final doc = MtdsDiscoveryDocument.parse({
        'version': 1,
        'epoch': 42,
        'refreshAfterSeconds': 3600,
        'servers': [
          {'id': 'mtds-a', 'url': 'wss://a.example.com'},
        ],
      });
      expect(doc.epoch, 42);
      expect(doc.servers.single.id, 'mtds-a');
    });

    test('rejects empty servers', () {
      expect(
        () => MtdsDiscoveryDocument.parse({
          'version': 1,
          'epoch': 1,
          'refreshAfterSeconds': 10,
          'servers': [],
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects wrong version', () {
      expect(
        () => MtdsDiscoveryDocument.parse({
          'version': 2,
          'epoch': 1,
          'refreshAfterSeconds': 10,
          'servers': [
            {'id': 'a', 'url': 'wss://a.example.com'},
          ],
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects duplicate server ids', () {
      expect(
        () => MtdsDiscoveryDocument.parse({
          'version': 1,
          'epoch': 1,
          'refreshAfterSeconds': 10,
          'servers': [
            {'id': 'a', 'url': 'wss://a.example.com'},
            {'id': 'a', 'url': 'wss://b.example.com'},
          ],
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('does not sort servers', () {
      final doc = MtdsDiscoveryDocument.parse({
        'version': 1,
        'epoch': 1,
        'refreshAfterSeconds': 10,
        'servers': [
          {'id': 'z', 'url': 'wss://z.example.com'},
          {'id': 'a', 'url': 'wss://a.example.com'},
        ],
      });
      expect(doc.servers.map((s) => s.id).toList(), ['z', 'a']);
    });
  });

  group('ExponentialBackoff', () {
    test('grows until max without jitter', () {
      final backoff = ExponentialBackoff(
        config: const BackoffConfig(
          initial: Duration(milliseconds: 100),
          max: Duration(milliseconds: 800),
          multiplier: 2,
          jitterRatio: 0,
        ),
      );
      expect(backoff.delayWithoutJitter(0), const Duration(milliseconds: 100));
      expect(backoff.delayWithoutJitter(1), const Duration(milliseconds: 200));
      expect(backoff.delayWithoutJitter(2), const Duration(milliseconds: 400));
      expect(backoff.delayWithoutJitter(3), const Duration(milliseconds: 800));
      expect(backoff.delayWithoutJitter(10), const Duration(milliseconds: 800));
    });

    test('jitter stays within max', () {
      final backoff = ExponentialBackoff(
        config: const BackoffConfig(
          initial: Duration(milliseconds: 100),
          max: Duration(seconds: 1),
          multiplier: 2,
          jitterRatio: 1,
        ),
      );
      for (var i = 0; i < 20; i++) {
        final d = backoff.delayForAttempt(i);
        expect(d.inMicroseconds, lessThanOrEqualTo(1000000));
        expect(d.inMicroseconds, greaterThanOrEqualTo(0));
      }
    });
  });

  group('JwtPayloadClaims', () {
    test('decodes tid from payload', () {
      // {"tid":"tenant-1","sub":"u1"}
      const payload =
          'eyJ0aWQiOiJ0ZW5hbnQtMSIsInN1YiI6InUxIn0';
      final jwt = 'header.$payload.sig';
      final claims = JwtPayloadClaims.decodeUnverified(jwt);
      expect(claims.tid, 'tenant-1');
      expect(claims.sub, 'u1');
    });

    test('rejects missing tid', () {
      // {"sub":"u1"}
      const payload = 'eyJzdWIiOiJ1MSJ9';
      expect(
        () => JwtPayloadClaims.decodeUnverified('h.$payload.s'),
        throwsA(isA<TokenError>()),
      );
    });
  });

  group('CdcMutationState', () {
    test('monotonic transitions', () {
      expect(
        CdcMutationState.pending.canTransitionTo(CdcMutationState.sent),
        isTrue,
      );
      expect(
        CdcMutationState.sent.canTransitionTo(CdcMutationState.committed),
        isTrue,
      );
      expect(
        CdcMutationState.committed.canTransitionTo(CdcMutationState.replicated),
        isTrue,
      );
      expect(
        CdcMutationState.replicated.canTransitionTo(CdcMutationState.pending),
        isFalse,
      );
    });
  });

  group('protocol messages', () {
    test('round-trip mutation', () {
      final msg = MutationMessage(
        replicaId: ReplicaId.fromHex('00112233445566778899aabbccddeeff'),
        mutationSeq: const MutationSeq(71),
        table: 'customers',
        operation: MtdsOperation.upsert,
        key: const {'id': 'abc'},
        baseVersion: const ServerVersion(500),
        payload: const {'id': 'abc', 'name': 'Alicia'},
      );
      final parsed = MtdsClientMessage.fromJson(msg.toJson()) as MutationMessage;
      expect(parsed.mutationSeq, 71);
      expect(parsed.table, 'customers');
      expect(parsed.payload!['name'], 'Alicia');
    });
  });
}
