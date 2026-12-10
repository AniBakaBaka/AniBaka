import 'dart:async';

import 'package:baka/playback/domain/danmaku_item.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/data/danmaku_repository.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/theme.dart';
import 'package:baka/playback/presentation/danmaku_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
  });

  group('timeline and display', () {
    test('替换弹幕请求不会取消调用方，取消后立即结束加载', () async {
      final controller = DanmakuController();
      addTearDown(controller.dispose);
      final owner = SourceOperation();
      final response = Completer<List<DanmakuItem>>();
      final first = controller.load((_) => response.future, cancelToken: owner);
      final second = controller.load(
        (_) => response.future,
        cancelToken: owner,
      );
      expect(owner.isCancelled, isFalse);
      expect(await first, isFalse);
      expect(controller.loading, isTrue);
      owner.cancel();
      expect(await second, isFalse);
      expect(controller.loading, isFalse);
      final playback = SourceOperation();
      late Future<bool> episode;
      await playback.run(() async {
        episode = controller.load((_) => response.future);
      });
      playback.cancel();
      expect(await episode, isFalse);
      response.complete(const [DanmakuItem('旧请求')]);
      expect(controller.items, isEmpty);
    });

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
  });
}
