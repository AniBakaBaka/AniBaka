import 'package:baka/playback/domain/playback_episode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseEpisodeNumber', () {
    test('半集不算整数集号', () {
      expect(parseEpisodeNumber('09.5'), isNull);
      expect(parseEpisodeNumber('[09].5'), isNull);
      // 标题里另带半集编号时，正经的集号写法仍然生效
      expect(parseEpisodeNumber('第9集 9.5'), 9);
      expect(parseEpisodeNumber('09.标题'), 9);
    });
  });

  group('EpisodeNumbering', () {
    test('乱序目录复用播放顺序查找集号，未编号条目保持相对顺序', () {
      final list = EpisodeNumbering(['SP A', 'EP7', 'EP1', 'SP B', 'EP3']);
      expect([1, 3, 7, 2, 8].map(list.indexOfNumber), [2, 4, 1, null, null]);
      expect([2, 4, 1, 0, 3].map(list.nextIndex), [4, 1, 0, 3, null]);
      expect([2, 4, 1, 0, 3].map(list.previousIndex), [null, 2, 4, 1, 0]);
      final duplicate = EpisodeNumbering(['EP3', 'EP2', 'EP3']);
      expect(duplicate.indexOfNumber(3), isNull);
      expect(duplicate.nextIndex(0), 1);
    });
  });

  group('findBgmEpisode', () {
    List<Map<String, dynamic>> episodes(List<num> sorts) => [
      for (final sort in sorts) {'id': sort.toInt() * 10, 'sort': sort},
    ];

    test('按实际集号读取有缺集和特别篇的分集列表', () {
      final list = episodes([1, 1.5, 3]);
      expect(findBgmEpisode(list, 3)?['id'], 30);
      expect(findBgmEpisode(list, 2), isNull);
      final duplicates = episodes([1, 3, 3, 4]);
      expect(findBgmEpisode(duplicates, 3), same(duplicates[1]));
    });
  });
}
