import 'dart:async';

import 'package:baka/core/app_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('capacity never evicts an in-flight request', () async {
    final cache = RequestCache<int, int>(limit: 2, ttl: Duration.zero);
    final gates = List.generate(3, (_) => Completer<int>());
    var loads = 0;
    final calls = [
      for (var repeat = 0; repeat < 5; repeat++)
        for (var key = 0; key < 3; key++)
          cache.get(key, () {
            loads++;
            return gates[key].future;
          }),
    ];
    expect(loads, 3);
    for (var i = 0; i < 3; i++) {
      gates[i].complete(i);
    }
    expect(await Future.wait(calls), [
      for (var i = 0; i < 5; i++) ...[0, 1, 2],
    ]);
    expect(await cache.get(0, () async => 99), 99);
  });

  test(
    'removing or clearing a key during refresh preserves its replacement',
    () async {
      final cache = RequestCache<int, int>(limit: 1);
      for (final invalidate in [() => cache.remove(1), cache.clear]) {
        cache.put(1, 0);
        final stale = Completer<int>();
        final first = cache.get(1, () => stale.future, refresh: true);
        invalidate();
        expect(await cache.get(1, () async => 2), 2);
        stale.complete(1);
        expect(await first, 1);
        expect(cache.peek(1), 2);
      }
    },
  );

  test('failed and rejected values are not retained', () async {
    var requests = 0;
    final cache = RequestCache<String, int?>(
      limit: 2,
      shouldCache: (value) => value != null,
    );

    Future<int?> loadNull() async {
      requests++;
      return null;
    }

    await cache.get('null', loadNull);
    await cache.get('null', loadNull);
    expect(requests, 2);

    Future<int?> fail() async {
      requests++;
      throw StateError('failed');
    }

    await expectLater(cache.get('failure', fail), throwsStateError);
    await expectLater(cache.get('failure', fail), throwsStateError);
    expect(requests, 4);
  });
}
