import 'dart:convert';
import 'dart:io';

import 'package:mtds_core/mtds_core.dart';
import 'package:test/test.dart';

Directory _fixturesDir() {
  // packages/mtds_core/test/crdt -> ../../../../protocol/fixtures/v3/crdt
  final here = Directory.current.path;
  // melos / dart test cwd is usually the package root
  final candidates = [
    Directory('$here/../../protocol/fixtures/v3/crdt'),
    Directory('$here/../../../protocol/fixtures/v3/crdt'),
  ];
  for (final d in candidates) {
    if (d.existsSync()) return d;
  }
  throw StateError('CRDT fixtures not found from $here');
}

Map<String, Object?> _load(String name) {
  final file = File('${_fixturesDir().path}/$name');
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

List<List<T>> _perms<T>(List<T> items) {
  if (items.length <= 1) return [items];
  final out = <List<T>>[];
  for (var i = 0; i < items.length; i++) {
    final rest = [...items.sublist(0, i), ...items.sublist(i + 1)];
    for (final p in _perms(rest)) {
      out.add([items[i], ...p]);
    }
  }
  return out;
}

MtdsHlc _hlc(Object? raw) {
  return MtdsHlc.parse(Map<String, Object?>.from(raw as Map));
}

void main() {
  group('shared HLC vectors', () {
    final fixture = _load('hlc.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final op = c['op'];
        if (op == 'compare') {
          expect(
            _hlc(c['a']).compareTo(_hlc(c['b'])),
            c['expected'],
          );
        } else if (op == 'tick') {
          expect(
            tickHlc(_hlc(c['local']), BigInt.parse('${c['wallNs']}')).toJson(),
            c['expected'],
          );
        } else if (op == 'merge') {
          expect(
            mergeHlc(
              _hlc(c['local']),
              _hlc(c['remote']),
              BigInt.parse('${c['wallNs']}'),
            ).toJson(),
            c['expected'],
          );
        } else if (op == 'serverMerge') {
          final result = mergeServerHlc(
            server: _hlc(c['server']),
            client: _hlc(c['client']),
            wallNs: BigInt.parse('${c['wallNs']}'),
            maxSkewNs: BigInt.parse('${c['maxSkewNs']}'),
          );
          expect(result.hlc.toJson(), c['expected']);
          expect(result.skewCapped, c['skewCapped']);
        }
      });
    }
  });

  group('shared LWW vectors', () {
    final fixture = _load('lww_register.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          MtdsLwwRegister? state;
          for (final op in order) {
            state = MtdsLwwRegister.apply(
              state,
              MtdsMutationOrigin(
                opId: op['opId']! as String,
                deviceId: op['deviceId']! as String,
                deviceSeq: (op['deviceSeq'] as num).toInt(),
                hlc: _hlc(op['hlc']),
                observed: ((op['happensAfter'] ?? op['observed'] ?? []) as List)
                    .map((e) => '$e')
                    .toList(),
              ),
              op['value'],
              happensAfter: ((op['happensAfter'] ?? []) as List)
                  .map((e) => '$e')
                  .toList(),
            );
          }
          expect(state?.value, c['expectedValue']);
        }
      });
    }
  });

  group('shared MV vectors', () {
    final fixture = _load('mv_register.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsMvRegister();
          for (final op in order) {
            state = state.assign(
              opId: op['opId']! as String,
              deviceId: op['deviceId']! as String,
              deviceSeq: (op['deviceSeq'] as num).toInt(),
              hlc: _hlc(op['hlc']),
              value: op['value'],
              observed: ((op['observed'] ?? []) as List)
                  .map((e) => '$e')
                  .toList(),
            );
          }
          final mv = state.asMultiValue<String>();
          expect(mv.values, c['expectedValues']);
          expect(mv.hasConflict, c['hasConflict']);
        }
      });
    }
  });

  group('shared G-counter vectors', () {
    final fixture = _load('g_counter.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsGCounter();
          for (final op in order) {
            state = state.increment(
              opId: op['opId']! as String,
              deviceId: op['deviceId']! as String,
              delta: (op['delta'] as num).toInt(),
            );
          }
          for (final dup in (c['duplicates'] as List? ?? const [])) {
            final original =
                order.firstWhere((o) => o['opId'] == dup);
            state = state.increment(
              opId: original['opId']! as String,
              deviceId: original['deviceId']! as String,
              delta: (original['delta'] as num).toInt(),
            );
          }
          expect(state.value, c['expectedValue']);
        }
      });
    }
  });

  group('shared PN-counter vectors', () {
    final fixture = _load('pn_counter.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsPnCounter();
          for (final op in order) {
            state = state.apply(
              opId: op['opId']! as String,
              increment: op['kind'] == 'increment',
              delta: (op['delta'] as num).toInt(),
            );
          }
          for (final dup in (c['duplicates'] as List? ?? const [])) {
            final original =
                order.firstWhere((o) => o['opId'] == dup);
            state = state.apply(
              opId: original['opId']! as String,
              increment: original['kind'] == 'increment',
              delta: (original['delta'] as num).toInt(),
            );
          }
          expect(state.value, c['expectedValue']);
        }
      });
    }
  });

  group('shared OR-set vectors', () {
    final fixture = _load('or_set.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsOrSet();
          for (final op in order) {
            if (op['kind'] == 'add') {
              state = state.add(
                opId: op['opId']! as String,
                element: op['element']! as String,
                tag: op['tag']! as String,
              );
            } else {
              state = state.remove(
                opId: op['opId']! as String,
                element: op['element']! as String,
                observedTags: ((op['observedTags'] ?? []) as List)
                    .map((e) => '$e')
                    .toList(),
              );
            }
          }
          expect(state.materialized, c['expectedElements']);
        }
      });
    }
  });

  group('shared remove-wins set vectors', () {
    final fixture = _load('remove_wins_set.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsRemoveWinsSet();
          for (final op in order) {
            if (op['kind'] == 'add') {
              state = state.add(
                opId: op['opId']! as String,
                element: op['element']! as String,
                tag: op['tag']! as String,
                hlc: op['hlc'] == null ? null : _hlc(op['hlc']),
                observedRemoves: ((op['observedRemoves'] ?? []) as List)
                    .map((e) => '$e')
                    .toList(),
              );
            } else {
              state = state.remove(
                opId: op['opId']! as String,
                element: op['element']! as String,
                hlc: _hlc(op['hlc'] ?? {'physicalNs': '0', 'logical': 0}),
              );
            }
          }
          expect(state.materialized, c['expectedElements']);
        }
      });
    }
  });

  group('shared lifecycle vectors', () {
    final fixture = _load('lifecycle.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        final expected = c['expected']! as Map<String, Object?>;
        for (final order in orders) {
          var state = const MtdsLifecycleState();
          for (final op in order) {
            final kind = switch (op['kind']) {
              'delete' => MtdsLifecycleKind.delete,
              'restore' => MtdsLifecycleKind.restore,
              _ => MtdsLifecycleKind.update,
            };
            state = applyLifecycle(
              state: state,
              opId: op['opId']! as String,
              kind: kind,
              generation: (op['generation'] as num).toInt(),
              hlc: _hlc(op['hlc']),
            );
          }
          expect(state.deleted, expected['deleted']);
          expect(state.generation, expected['generation']);
          if (expected.containsKey('staleRejected')) {
            expect(state.staleRejected, expected['staleRejected']);
          }
        }
      });
    }
  });

  group('shared map CRDT vectors', () {
    final fixture = _load('map_crdt.json');
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();
    for (final c in cases) {
      test('${c['id']}', () {
        final ops = (c['ops'] as List).cast<Map<String, Object?>>();
        final orders =
            c['permutations'] == true ? _perms(ops) : [ops];
        for (final order in orders) {
          var state = const MtdsMapCrdt();
          for (final op in order) {
            state = state.apply(
              opId: op['opId']! as String,
              path: op['path']! as String,
              remove: op['kind'] == 'remove',
              fieldValue: op['value'],
              hlc: _hlc(op['hlc']),
              deviceId: op['deviceId']! as String,
            );
          }
          expect(state.value, c['expectedObject']);
        }
      });
    }
  });
}
