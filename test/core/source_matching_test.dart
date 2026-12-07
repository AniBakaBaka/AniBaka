import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/models/series.dart';
import 'dart:async';
import 'dart:convert';
import 'package:baka/instance.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/matching/media_readiness.dart';
import 'package:baka/services/matching/probe_scheduler.dart';
import 'package:baka/services/matching/source_match_engine.dart';
import 'package:baka/utils/title_matcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('候选源评分', () {
    SourceSearchResult candidate(String title, {int episodes = 1}) =>
        SourceSearchResult.post({
          'id': title,
          'title': title,
          'videoList': List.generate(episodes, (i) => 'Episode ${i + 1}'),
        });

    test('同名结果优先选季度和集数都匹配的线路', () {
      final engine = SourceMatchEngine([
        'Example 第二季',
        'Example 第一季',
      ], bgmEpisodeCount: 12);
      final ranked = [
        for (final item in [
          candidate('Example 第一季', episodes: 12),
          candidate('Example 第二季', episodes: 48),
          candidate('Example 第二季', episodes: 12),
        ])
          engine.score(item),
      ]..sort(SourceMatchEngine.compareScores);
      expect(ranked.map((s) => s.candidate.episodeCount), [12, 48, 12]);
      expect(ranked.first.candidate.title, 'Example 第二季');
      expect(ranked.map((s) => s.shouldProbeImmediately), [true, false, false]);
      expect(ranked.map((s) => s.scoreForCurrentSource('internal')), [
        100,
        32,
        28,
      ]);
    });

    test(
      'rejects other works containing a short title from search results',
      () {
        // Titles returned by the rule hub when searching for 深海.
        for (final title in ['深海危情', '二郎神之深海蛟龙', '深海鱼']) {
          final score = SourceMatchEngine([
            '深海',
          ], bgmEpisodeCount: 1).score(candidate(title));
          expect(
            score.confidence,
            lessThan(SourceMatchEngine.admissionConfidence),
            reason: title,
          );
          expect(score.shouldProbeImmediately, isFalse, reason: title);
        }
      },
    );

    test('keeps exact short titles, release tags and explicit aliases', () {
      for (final title in ['深海', '深海【国语】', '深海 (1080p)']) {
        final score = SourceMatchEngine([
          '深海',
        ], bgmEpisodeCount: 1).score(candidate(title));
        expect(score.shouldProbeImmediately, isTrue, reason: title);
      }
      final alias = SourceMatchEngine([
        '深海',
        'Deep Sea',
      ]).score(candidate('Deep Sea'));
      expect(alias.shouldProbeImmediately, isTrue);
    });

    test(
      'rejects short substrings in either direction and in Latin titles',
      () {
        for (final (query, title) in [
          ('深海危情', '深海'),
          ('龙珠', '龙珠超'),
          ('AIR', 'FAIRY'),
          ('K', 'K-ON!'),
        ]) {
          final score = SourceMatchEngine([
            query,
          ], bgmEpisodeCount: 12).score(candidate(title, episodes: 12));
          expect(
            score.confidence,
            lessThan(SourceMatchEngine.admissionConfidence),
            reason: '$query -> $title',
          );
          expect(score.shouldProbeImmediately, isFalse);
        }
      },
    );

    test('不同作品即使同季、同集数，也不能靠元数据加分进入列表', () {
      final score = SourceMatchEngine([
        'Example 第二季',
      ], bgmEpisodeCount: 1).score(candidate('另一作品 第二季 剧场版'));
      expect(score.confidence, lessThan(SourceMatchEngine.admissionConfidence));
    });
    test('保留假名和属于片名的括号内容', () {
      expect(keepTitleUnits('【㐀鿿・が𠮷·E\u0301🎬】'), '㐀鿿が𠮷e\u0301');
      for (final title in ['けいおん', '【推しの子】']) {
        expect(
          SourceMatchEngine([
            title,
          ]).score(candidate(title)).shouldProbeImmediately,
          isTrue,
        );
      }
      expect(
        SourceMatchEngine([
          '花と星',
        ]).score(candidate('花の星')).shouldProbeImmediately,
        isFalse,
      );
    });
  });

  test(
    'media readiness distinguishes media, torrents and unresolved pages',
    () {
      for (final (url, kind) in [
        ('https://cdn.example.com/ep1/index.m3u8', MediaTokenKind.directMedia),
        ('https://cdn.example.com/a.mp4?token=1', MediaTokenKind.directMedia),
        ('magnet:?xt=urn:btih:abcdef', MediaTokenKind.torrent),
        (
          'https://site.example.com/play/12345.html',
          MediaTokenKind.needsResolve,
        ),
        (
          'https://site.example.com/vod/detail/id/9',
          MediaTokenKind.needsResolve,
        ),
        ('/bangumi/12/episode/3', MediaTokenKind.needsResolve),
        ('ep-12-line-1', MediaTokenKind.needsResolve),
        ('', MediaTokenKind.empty),
        (
          'https://cdn.example.com/poster.mp4?mime=image',
          MediaTokenKind.needsResolve,
        ),
      ]) {
        expect(MediaReadiness.classify(url), kind, reason: url);
      }
    },
  );

  group('match memory', () {
    test(
      'bounded writes preserve newest entries and remove expired data',
      () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        SharedPreferences.setMockInitialValues({
          'match_memory_v1': jsonEncode({
            for (var i = 1; i <= 205; i++)
              'bgm:$i': {
                'source': 'test',
                'seriesId': '$i',
                'updatedAtMs': now - 10000 + i,
              },
            'bgm:999': {
              'source': 'test',
              'seriesId': 'expired',
              'updatedAtMs': 0,
            },
          }),
        });
        Instances.sp = await SharedPreferences.getInstance();
        expect(MatchMemoryService.read(title: '', bgmId: 1), isNull);
        expect(MatchMemoryService.read(title: '', bgmId: 999), isNull);
        expect(MatchMemoryService.read(title: '', bgmId: 6)?.id, '6');
        await MatchMemoryService.writeSuccess(
          SourceSearchResult(
            Series('new', 'Updated'),
            source: 'updated',
            displayName: 'Updated',
          ),
          title: '',
          bgmId: 6,
        );
        await MatchMemoryService.writeSuccess(
          SourceSearchResult(
            Series('206', 'New'),
            source: 'test',
            displayName: 'Test',
          ),
          title: '',
          bgmId: 206,
        );
        expect(MatchMemoryService.read(title: '', bgmId: 6)?.source, 'updated');
        expect(MatchMemoryService.read(title: '', bgmId: 7), isNull);
        expect(MatchMemoryService.read(title: '', bgmId: 206)?.id, '206');
        expect(
          (jsonDecode(Instances.sp.getString('match_memory_v1')!) as Map)
              .length,
          200,
        );
        await MatchMemoryService.remove(title: '', bgmId: 206);
        expect(MatchMemoryService.read(title: '', bgmId: 206), isNull);
      },
    );
  });

  group('ProbeScheduler', () {
    test('限流去重，同步或异步失败后队列仍能排空', () async {
      final release = Completer<void>();
      final started = <int>[];
      final scheduler = ProbeScheduler<int>(
        concurrency: 2,
        keyOf: (job) => '$job',
        run: (job) {
          started.add(job);
          if (job == 3) throw StateError('sync');
          if (job == 4) return Future.error(StateError('async'));
          return release.future;
        },
      );
      for (final job in [1, 2, 3, 3, 4, 5]) {
        scheduler.add(job);
      }
      expect(started, [1, 2]);
      release.complete();
      await scheduler.drained;
      scheduler.add(1);
      expect(started, [1, 2, 3, 4, 5]);
    });

    test('关闭时丢弃排队任务，等待已启动的任务结束', () async {
      final release = Completer<void>();
      final calls = <int>[];
      final scheduler = ProbeScheduler<int>(
        concurrency: 1,
        keyOf: (job) => '$job',
        run: (job) async {
          calls.add(job);
          await release.future;
          calls.add(-job);
        },
      );
      scheduler
        ..add(1)
        ..add(2)
        ..close()
        ..add(3);
      final finished = scheduler.drained.then((_) => calls.add(0));
      release.complete();
      await finished;
      expect(calls, [1, -1, 0]);
    });
  });
}
