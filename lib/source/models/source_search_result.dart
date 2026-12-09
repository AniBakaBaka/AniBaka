import 'package:baka/models/bgm.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/source/models/source.dart';

class SourceSearchResult {
  SourceSearchResult(
    Series this.series, {
    required this.source,
    required this.displayName,
  }) : postData = null;

  SourceSearchResult.post(
    Map<String, dynamic> this.postData, {
    this.source = 'internal',
    this.displayName = '站内',
  }) : series = null;

  final Series? series;
  final Map<String, dynamic>? postData;
  final String source, displayName;
  String get title => series?.name ?? postData!['title'] as String? ?? '';
  String get id =>
      series?.seriesId ?? '${postData!['id'] ?? postData!['bgmId']}';
  late final String key = '$source|$id';
  String get cover =>
      series != null ? series!.image ?? '' : resolveCoverImage(postData!) ?? '';

  late final int? episodeCount = _episodeCount();

  int? _episodeCount() {
    final post = postData;
    if (post == null) return null;
    final count = PlaybackEpisodeCatalog.countFrom(post);
    return count > 0 ? count : null;
  }

  // Only card widgets need a map. Playback keeps the adapter's original Series.
  late final Map<String, dynamic> cardData =
      postData ??
      {
        'title': title,
        'subtitle': series!.description ?? '暂无描述',
        'source': source,
        'tag': displayName,
        'image': cover,
        'score': ?series!.score,
      };
}
