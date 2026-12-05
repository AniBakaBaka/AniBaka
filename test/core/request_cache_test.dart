import 'dart:async';

import 'package:baka/core/app_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a loader can share or replace its entry before its first await',
    () async {
      final cache = RequestCache<int, int>(limit: 1);
      late Future<int> joined;
      final first = cache.get(1, () {
        joined = cache.get(1, () => throw StateError('duplicate load'));
        cache.put(1, 2);
        return SynchronousFuture(1);
      });
      expect(await Future.wait([first, joined]), [1, 1]);
      expect(await cache.get(1, () async => 3), 2);
      expect(cache.peek(1), 2);
    },
  );

  test(
    'refresh bypasses completed values but shares a running refresh',
    () async {
      final cache = RequestCache<String, int>(limit: 1);
      expect(await cache.get('a', () async => 1), 1);
      final gate = Completer<int>();
      final first = cache.get('a', () => gate.future, refresh: true);
      final second = cache.get('a', () async => 3, refresh: true);
      gate.complete(2);
      expect(await Future.wait([first, second]), [2, 2]);
      expect(await cache.get('a', () async => 4), 2);
    },
  );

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

  test('synchronous results and failures release pending loads', () async {
    for (final limit in [0, 2]) {
      final cache = RequestCache<int, int>(limit: limit);
      expect(await cache.get(1, () => SynchronousFuture(1)), 1);
      expect(
        await cache.get(1, () => SynchronousFuture(2)),
        limit == 0 ? 2 : 1,
      );
      await expectLater(
        cache.get(2, () => throw StateError('sync')),
        throwsStateError,
      );
      expect(await cache.get(2, () async => 3), 3);
    }
  });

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

  test(
    'zero capacity shares pending requests without retaining data',
    () async {
      final requests = RequestCache<String, int>(limit: 0);
      var loads = 0;

      Future<int> load() async {
        loads++;
        await Future<void>.value();
        return loads;
      }

      final first = await Future.wait([
        for (var i = 0; i < 20; i++) requests.get('collection:1', load),
      ]);
      expect(loads, 1);
      expect(first, everyElement(1));

      expect(await requests.get('collection:1', load), 2);
      expect(loads, 2);
      expect(requests.peek('collection:1'), isNull);
      requests.put('collection:1', 99);
      expect(requests.peek('collection:1'), isNull);
    },
  );

  test(
    'invalidated zero-capacity work cannot release its replacement',
    () async {
      final requests = RequestCache<int, int>(limit: 0);
      final old = Completer<int>();
      final next = Completer<int>();
      final first = requests.get(1, () => old.future);
      requests.clear();
      final second = requests.get(1, () => next.future);
      old.complete(1);
      expect(await first, 1);
      final joined = requests.get(1, () async => 3);
      next.complete(2);
      expect(await Future.wait([second, joined]), [2, 2]);
      expect(requests.peek(1), isNull);
    },
  );
}
