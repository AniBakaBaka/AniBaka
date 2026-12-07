import 'dart:async';

import 'package:baka/instance.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/theme.dart';
import 'package:baka/widgets/danmaku/view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ProbeDanmakuListener implements DanmakuListener {
  VoidCallback? onSync;
  Duration? lastPosition;
  final List<String> events = [];

  @override
  void onDanmakuTimeSync(Duration position) {
    lastPosition = position;
    events.add('sync:${position.inMilliseconds}');
    onSync?.call();
  }

  @override
  void onDanmakuInject(DanmakuItem item) {}
  @override
  void onDanmakuItemsChanged() {}
  @override
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous) {}
  @override
  void onDanmakuPause() {}
  @override
  void onDanmakuPlaybackRateChanged(double rate) {}
  @override
  void onDanmakuReset() {
    lastPosition = null;
    events.add('reset');
  }

  @override
  void onDanmakuResume() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('decode and cache', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });

    tearDown(() => DanmakuController.clearCache());

    test(
      'one malformed timestamp does not discard the rest of the episode',
      () {
        final items = DanmakuController.decodeDanmaku(
          '[{"m":"bad","p":"NaN,1,255"},{"m":"ok","p":"1,1,255"}]',
        );
        expect(items.single.text, 'ok');
      },
    );

    test(
      'cache enforces item and episode budgets and refreshes LRU order',
      () async {
        final episode = List.filled(20000, const DanmakuItem('x'));
        DanmakuController.cacheItems('1-1', episode);
        DanmakuController.cacheItems('2-1', episode);
        expect(
          await DanmakuController.fetchDanmaku(subjectId: 1, episodeNumber: 1),
          same(episode),
        );
        DanmakuController.cacheItems('3-1', episode);
        expect(DanmakuController.cachedKeys.toList(), ['1-1', '3-1']);
        expect(DanmakuController.cacheSize.items, 40000);

        const item = DanmakuItem('x');
        for (
          var index = 0;
          index < DanmakuController.maxCachedEpisodes + 1;
          index++
        ) {
          DanmakuController.cacheItems('episode-$index', const [item]);
        }
        expect(
          DanmakuController.cacheSize.episodes,
          DanmakuController.maxCachedEpisodes,
        );
        expect(DanmakuController.cachedKeys, isNot(contains('episode-0')));

        DanmakuController.clearCache();
        DanmakuController.cacheItems(
          'oversized',
          List<DanmakuItem>.filled(DanmakuController.maxCachedItems + 1, item),
        );
        expect(DanmakuController.cacheSize, (episodes: 0, items: 0));
      },
    );

    test(
      'filters unsupported comments and orders playback timestamps',
      () async {
        final items = DanmakuController.decodeDanmaku(
          '{"data":['
          '{"m":"later","p":"2.5,1,16711680"},'
          '{"m":"bottom","p":"1.0,4,255"},'
          '{"m":"","p":"0,1,1"},'
          '{"m":"unsupported","p":"0,8,1"}'
          ']}',
        );
        expect(items.map((item) => item.text), ['bottom', 'later']);
        expect(items.first.time, 1000);
        expect(items.first.type, 4);
        expect(items.last.color, const Color(0xFFFF0000));
      },
    );

    test('parses color from standard parameters after font size', () async {
      final items = DanmakuController.decodeDanmaku(
        '{"data":['
        '{"m":"white","p":"0.0,1,25,16777215,source"},'
        '{"m":"red","p":"1.0,1,25,16711680,source"}'
        ']}',
      );

      expect(items.map((item) => item.color), [
        const Color(0xFFFFFFFF),
        const Color(0xFFFF0000),
      ]);
    });

    test('serializes typed items for local download compatibility', () async {
      const item = DanmakuItem(
        'hello',
        time: 1250,
        type: 5,
        color: Color(0xFF00FF00),
      );
      final raw = DanmakuController.encodeDanmaku([item]);
      final reparsed = DanmakuController.decodeDanmaku(raw);
      expect(reparsed.single.text, 'hello');
      expect(reparsed.single.time, 1250);
      expect(reparsed.single.type, 5);
      expect(reparsed.single.color, const Color(0xFF00FF00));
    });
  });

  group('timeline and display', () {
    test('切集取消旧请求，即使传输层随后返回也不能覆盖新弹幕', () async {
      final controller = DanmakuController();
      addTearDown(controller.dispose);
      final old = Completer<List<DanmakuItem>>();
      late Future<void> cancelled;
      final pending = controller.load((token) {
        cancelled = token.whenCancelled;
        return old.future;
      });
      controller.reset();
      await cancelled;
      expect(
        await controller.load((_) async => const [DanmakuItem('new')]),
        isTrue,
      );
      old.complete(const [DanmakuItem('old')]);
      expect(await pending, isFalse);
      expect(controller.items.single.text, 'new');
      expect(controller.loading, isFalse);
    });
    test('listener changes during dispatch preserve the current snapshot', () {
      final controller = DanmakuController();
      final first = _ProbeDanmakuListener();
      final second = _ProbeDanmakuListener();
      final third = _ProbeDanmakuListener();
      controller.attach(first);
      controller.attach(second);
      first.onSync = () {
        controller.detach(second);
        controller.attach(third);
      };
      controller.syncTime(const Duration(seconds: 1));
      controller.syncTime(const Duration(seconds: 2));
      expect(second.events, ['sync:1000']);
      expect(third.events, ['sync:1000', 'sync:2000']);
      controller.dispose();
    });

    testWidgets('fixed comments repaint on expiry and freeze while paused', (
      tester,
    ) async {
      final controller = DanmakuController();
      controller.updateOption(
        const DanmakuOption(fontFamily: AppFonts.systemFont),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DanmakuView(controller: controller),
        ),
      );
      controller.addItem(const DanmakuItem('top', type: 5));
      await tester.pump();
      final painter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter!;
      var repaints = 0;
      void count() => repaints++;
      painter.addListener(count);
      await tester.pump(const Duration(seconds: 2));
      expect(repaints, 0);
      controller.pause();
      await tester.pump(const Duration(seconds: 10));
      expect(repaints, 0);
      controller.resume();
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(repaints, 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
      painter.removeListener(count);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    test('repeat blocking expires after the latest duplicate', () {
      final window = DanmakuRepeatWindow();
      expect(window.shouldBlock('same', 0), isFalse);
      expect(window.shouldBlock('same', 9000), isTrue);
      expect(window.shouldBlock('same', 11000), isTrue);
      expect(window.shouldBlock('same', 22000), isFalse);
    });

    test('paused controller still forwards seek synchronization', () {
      final controller = DanmakuController();
      final listener = _ProbeDanmakuListener();
      controller.attach(listener);
      controller.pause();
      controller.syncTime(const Duration(seconds: 42));
      expect(listener.lastPosition, const Duration(seconds: 42));
      controller.detach(listener);
    });

    test('reset keeps the current media time as the danmaku anchor', () {
      final controller = DanmakuController();
      final listener = _ProbeDanmakuListener();
      controller.syncTime(const Duration(minutes: 18));
      controller.attach(listener);
      listener.events.clear();

      controller.reset();

      expect(listener.events, ['reset', 'sync:1080000']);
      expect(listener.lastPosition, const Duration(minutes: 18));
      controller.detach(listener);
    });

    test('inline view keeps time sync after fullscreen listener detaches', () {
      final controller = DanmakuController();
      final inline = _ProbeDanmakuListener();
      final fullscreen = _ProbeDanmakuListener();

      controller.syncTime(const Duration(seconds: 12));
      controller.attach(inline);
      controller.attach(fullscreen);
      expect(inline.lastPosition, const Duration(seconds: 12));
      expect(fullscreen.lastPosition, const Duration(seconds: 12));

      controller.syncTime(const Duration(seconds: 48));
      controller.detach(fullscreen);
      controller.syncTime(const Duration(seconds: 49));

      expect(inline.lastPosition, const Duration(seconds: 49));
      expect(fullscreen.lastPosition, const Duration(seconds: 48));
      controller.detach(inline);
    });
  });
  test('block-word edits update filtering and preserve caller input', () {
    final controller = DanmakuController();
    final words = List.generate(20, (i) => 'word$i');
    controller.blockWords = words;
    words.clear();
    expect(controller.isBlocked('a word19 b'), isTrue);
    controller.removeBlockWord('word1');
    controller.removeBlockWord('word19');
    expect(controller.isBlocked('a word19 b'), isFalse);
    controller.addBlockWord('剧透');
    expect(controller.isBlocked('禁止剧透'), isTrue);
    controller.blockWords = const [];
    expect(controller.isBlocked('禁止剧透'), isFalse);
    controller.dispose();
    expect(controller.items, isEmpty);
    expect(controller.blockWords, isEmpty);
  });
}
