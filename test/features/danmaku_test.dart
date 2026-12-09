import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baka/playback/domain/danmaku_item.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/data/danmaku_repository.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/theme.dart';
import 'package:baka/playback/presentation/danmaku_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProbeDanmakuListener implements DanmakuListener {
  VoidCallback? onSync;
  Duration? lastPosition;
  final List<String> events = [];

  @override
  void onDanmakuTimeSync(Duration position, {bool reposition = false}) {
    lastPosition = position;
    events.add('${reposition ? "seek" : "sync"}:${position.inMilliseconds}');
    onSync?.call();
  }

  @override
  void onDanmakuInject(DanmakuItem item) {}
  @override
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('decode and cache', () {
    test(
      'one malformed timestamp does not discard the rest of the episode',
      () {
        final items = decodeDanmaku(
          '[{"m":"bad","p":"NaN,1,255"},{"m":"ok","p":"1,1,255"}]',
        );
        expect(items.single.text, 'ok');
      },
    );

    test(
      'cache enforces item and episode budgets and refreshes LRU order',
      () async {
        final repository = DanmakuRepository();
        final episode = List.filled(20000, const DanmakuItem('x'));
        repository.cacheItems('1-1', episode);
        repository.cacheItems('2-1', episode);
        expect(
          await repository.fetch(subjectId: 1, episodeNumber: 1),
          same(episode),
        );
        repository.cacheItems('3-1', episode);
        expect(repository.cachedKeys, unorderedEquals(['1-1', '3-1']));
        expect(repository.cacheSize.items, 40000);

        const item = DanmakuItem('x');
        for (
          var index = 0;
          index < DanmakuRepository.maxCachedEpisodes + 1;
          index++
        ) {
          repository.cacheItems('episode-$index', const [item]);
        }
        expect(
          repository.cacheSize.episodes,
          DanmakuRepository.maxCachedEpisodes,
        );
        expect(repository.cachedKeys, isNot(contains('episode-0')));

        repository.clearCache();
        repository.cacheItems(
          'oversized',
          List<DanmakuItem>.filled(DanmakuRepository.maxCachedItems + 1, item),
        );
        expect(repository.cacheSize, (episodes: 0, items: 0));
      },
    );

    test(
      'filters unsupported comments and orders playback timestamps',
      () async {
        final items = decodeDanmaku(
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
      final items = decodeDanmaku(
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
        '他说 "hello"\n第二行',
        time: 1250,
        type: 5,
        color: Color(0xFF00FF00),
      );
      final temp = await Directory.systemTemp.createTemp('danmaku-test-');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/episode.mp4';
      await File('${path}_danmaku.json').writeAsString(jsonEncode([item]));
      final reparsed = await DanmakuRepository().loadLocal(path);
      expect(reparsed.single.text, item.text);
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
      final controller = DanmakuController()..pause();
      final first = _ProbeDanmakuListener();
      final second = _ProbeDanmakuListener();
      final third = _ProbeDanmakuListener();
      controller.attach(first);
      controller.attach(second);
      second.events.clear();
      first.onSync = () {
        controller.detach(second);
        controller.attach(third);
      };
      controller.syncTime(const Duration(seconds: 1));
      controller.syncTime(const Duration(seconds: 2));
      expect(second.events, ['sync:1000']);
      expect(third.events, ['seek:1000', 'sync:2000']);
      controller.dispose();
    });

    testWidgets('fixed comments repaint on expiry and freeze while paused', (
      tester,
    ) async {
      final controller = DanmakuController(
        clock: tester.binding.clock.stopwatch(),
      );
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

    testWidgets('短跳转和弹幕偏移立即定位到对应的弹幕', (tester) async {
      final player = PlaybackController();
      final danmaku = DanmakuController(
        clock: tester.binding.clock.stopwatch(),
      );
      player.timeline.value = const (
        position: Duration.zero,
        buffered: Duration.zero,
        duration: Duration(minutes: 1),
      );
      player.attachDanmaku(danmaku);
      danmaku.updateOption(
        const DanmakuOption(fontFamily: AppFonts.systemFont, strokeWidth: 0),
      );
      await danmaku.load(
        (_) async => const [DanmakuItem('片头', time: 1000, type: 5)],
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DanmakuView(controller: danmaku),
        ),
      );
      final canvas = find.byType(CustomPaint);
      await player.seek(const Duration(seconds: 1));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 1));
      await player.seek(const Duration(milliseconds: 1100));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 0));
      await player.seek(const Duration(seconds: 1));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 1));

      danmaku.setTimeOffset(0.5);
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 0));
      danmaku.playbackRate = 2;
      danmaku.resume();
      await tester.pump(const Duration(milliseconds: 249));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 0));
      await tester.pump(const Duration(milliseconds: 1));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 1));
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
      danmaku.dispose();
    });

    test('repeat blocking expires after the latest duplicate', () {
      final window = DanmakuRepeatWindow();
      expect(window.shouldBlock('same', 0), isFalse);
      expect(window.shouldBlock('same', 9000), isTrue);
      expect(window.shouldBlock('same', 11000), isTrue);
      expect(window.shouldBlock('same', 22000), isFalse);
    });

    testWidgets('续播只画仍在显示期的弹幕，并按原时间到期', (tester) async {
      final controller = DanmakuController()..pause();
      controller.syncTime(Duration.zero);
      controller.setTimeOffset(0.5);
      controller.updateOption(
        const DanmakuOption(fontFamily: AppFonts.systemFont, strokeWidth: 0),
      );
      await controller.load(
        (_) async => const [
          DanmakuItem('起点', type: 5),
          DanmakuItem('已过期', time: 7000, type: 4),
          DanmakuItem('仍可见', time: 9000, type: 5),
        ],
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DanmakuView(controller: controller),
        ),
      );
      final canvas = find.byType(CustomPaint);
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 0));
      controller.syncTime(const Duration(milliseconds: 500));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 1));
      controller.syncTime(const Duration(milliseconds: 12500));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 1));
      controller.syncTime(const Duration(milliseconds: 15500));
      expect(canvas, paintsExactlyCountTimes(#drawParagraph, 0));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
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
      final controller = DanmakuController()..pause();
      final listener = _ProbeDanmakuListener();
      controller.syncTime(const Duration(minutes: 18));
      controller.attach(listener);
      listener.events.clear();

      controller.reset();

      expect(listener.events, ['seek:1080000']);
      expect(listener.lastPosition, const Duration(minutes: 18));
      controller.detach(listener);
    });

    test('inline view keeps time sync after fullscreen listener detaches', () {
      final controller = DanmakuController()..pause();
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
