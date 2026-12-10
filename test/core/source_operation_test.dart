import 'dart:async';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/webview_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('WebView and HTTP accept the same cookie pairs', () {
    final cookies = WebViewAdapter.parseCookies(
      'token=A==; bad name=x; missing; empty=; language=zh',
    );
    expect(cookies.map((c) => (c.name, c.value)), [
      ('token', 'A=='),
      ('empty', ''),
      ('language', 'zh'),
    ]);
  });

  test('completed child work detaches from its owner and caller', () async {
    final owner = SourceOperation();
    final caller = SourceOperation();
    final child = await caller.run(
      () => owner.runChild(() async => SourceOperation.current!),
    );
    caller.cancel();
    owner.cancel();
    expect(child.isCancelled, isFalse);
  });

  test(
    'cancellation stops delay and leaves sibling operations alive',
    () async {
      final first = SourceOperation();
      final sibling = SourceOperation();
      var continued = false;
      final work = first.run(() async {
        await SourceOperation.delay(const Duration(seconds: 30));
        continued = true;
      });
      final failure = expectLater(
        work,
        throwsA(isA<RequestCancelledException>()),
      );
      first.cancel();
      await failure;
      expect(continued, isFalse);
      expect(await sibling.run(() async => 42), 42);
      first.close();
      sibling.close();
    },
  );

  test(
    'WebView reset has its own deadline and cannot block next task',
    () async {
      final queue = WebViewTaskQueue();
      final reset = Completer<void>();
      var discarded = 0;
      final first = queue.run<int>(
        timeout: const Duration(seconds: 1),
        action: () async => 1,
        cleanup: () => reset.future,
        cleanupTimeout: const Duration(milliseconds: 20),
        discard: () => discarded++,
      );
      final second = queue.run<int>(
        timeout: const Duration(seconds: 1),
        action: () async => 2,
        cleanup: () async {},
        discard: () {},
      );
      expect(await first, 1);
      expect(await second, 2);
      expect(discarded, 1);
      reset.complete();
    },
  );
}
