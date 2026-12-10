import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/models/source.dart';
import 'dart:convert';
import 'package:baka/instance.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/matching/source_match_engine.dart';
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
  });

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
}
