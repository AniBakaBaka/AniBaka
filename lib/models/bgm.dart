import 'package:baka/utils/json_values.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/utils/reg_utils.dart';
import 'package:baka/utils/title_matcher.dart';

class BgmInfo {
  final int? subjectId;
  final double? score;
  final String? imageUrl;
  final bool nsfw;
  final String? name;
  final String? nameCn;
  final String? summary;

  const BgmInfo({
    this.score,
    this.subjectId,
    this.imageUrl,
    this.nsfw = false,
    this.name,
    this.nameCn,
    this.summary,
  });

  String get displayTitle => nameCn ?? name ?? '';

  List<String> get searchTitles => buildSearchTitles([nameCn, name]);

  factory BgmInfo.fromCache(Map data) => BgmInfo(
    subjectId: toInt(data['subjectId']),
    score: toDouble(data['score']),
    name: data['name'] as String?,
    nameCn: data['nameCn'] as String?,
    nsfw: data['nsfw'] as bool,
    imageUrl: data['imageUrl'] as String?,
    summary: data['summary'] as String?,
  );

  Map<String, dynamic> toCache() => {
    'subjectId': subjectId,
    'score': ?score,
    'name': ?name,
    'nameCn': ?nameCn,
    'nsfw': nsfw,
    'imageUrl': ?imageUrl,
    'summary': ?summary,
  };

  Map<String, dynamic> toSearchCard() => {
    'source': 'bgm',
    'bgmId': subjectId,
    'title': nameCn ?? name ?? '未知标题',
    'subtitle': nameCn != null && name != null && nameCn != name
        ? name
        : summary ?? '暂无描述',
    if (imageUrl != null)
      'bgmImageUrl': BgmUtils.bgmImageProxyUrl(imageUrl!)
    else if (subjectId != null)
      'bgmImageUrl': BgmUtils.bgmCoverProxyUrl(subjectId!),
    'nsfw': nsfw,
    'score': ?score,
  };

  factory BgmInfo.fromData(Map data) {
    final detail = data['bgmDetailData'] as Map?;
    return BgmInfo(
      subjectId: toInt(data['bgmId'] ?? detail?['id']),
      score: toDouble(
        data['score'] ?? BgmUtils.extractScore(detail?['rating']),
      ),
      imageUrl: _readBgmImageUrl(data),
    );
  }

  factory BgmInfo.fromJson(Map<String, dynamic> data) => BgmInfo(
    subjectId: data['id'] as int,
    nsfw: data['nsfw'] == true,
    name: trimmed(data['name']),
    nameCn: trimmed(data['name_cn']),
    summary: trimmed(data['summary']),
    imageUrl: trimmed((data['images'] as Map?)?['large']),
    score: BgmUtils.extractScore(data['rating'] as Map?),
  );
}

String? _readBgmImageUrl(Map data) {
  final detail = data['bgmDetailData'] as Map?;
  return trimmed(data['bgmImageUrl']) ??
      trimmed((detail?['images'] as Map?)?['large']);
}

String? _readContentImage(dynamic content) {
  final suo = trimmed(getSuo(content?.toString()));
  return (suo == kDefaultImage) ? null : suo;
}

String coverHeroTag(Map data) {
  final override = data['_heroTag'];
  if (override != null) return override.toString();
  final base = data['url']?.toString() ?? data['title']?.toString() ?? 'cover';
  return '${base}_${data.hashCode}';
}

String? resolveCoverImage(Map data, {BgmInfo? bgmInfo}) {
  return trimmed(bgmInfo?.imageUrl) ??
      _readBgmImageUrl(data) ??
      trimmed(data['image']) ??
      _readContentImage(data['content']);
}

/// Shared card format for Bangumi listings, calendar entries and related anime.
Iterable<Map<String, dynamic>> convertBgmSubjectsToAppFormat(
  Iterable<Map<String, dynamic>> items, {
  bool trending = false,
}) sync* {
  for (final item in items) {
    final subject = trending ? item['subject'] as Map<String, dynamic> : item;

    final id = subject['id'] as int;
    final nameCn = trimmed(subject[trending ? 'nameCN' : 'name_cn']);
    final name = trimmed(subject['name']);
    final title = nameCn ?? name;
    if (title == null) continue;

    // Calendar subjects can have no cover or rating yet. Keep the entry;
    // cards already handle a missing image and an unrated score.
    final images = subject['images'] as Map?;
    final imageUrl = trimmed(images?['large']) ?? '';
    final relation = subject['relation'] as String?;
    final rating = subject['rating'] as Map?;
    yield <String, dynamic>{
      'id': id,
      'title': title,
      'subtitle': nameCn != null && name != null && name != nameCn ? name : '',
      'bgmImageUrl': imageUrl,
      'bgmThumbnailUrl': ?trimmed(images?['common']),
      'tag': relation ?? '动画',
      'sort': relation != null
          ? '番剧'
          : trending
          ? '推荐'
          : '',
      'bgmId': id,
      'nsfw': subject['nsfw'] == true,
      'source': 'bgm',
      if (relation != null)
        'info': relation
      else ...{
        'status': 'public',
        'time': trimmed(subject['date']) ?? '',
        'score': BgmUtils.extractScore(rating) ?? 0.0,
        'rank': toInt(rating?['rank']) ?? 0,
        'summary': trimmed(subject['summary']) ?? '',
        'eps': subject['eps'] ?? subject['total_episodes'] ?? 0,
        if (trending) 'info': trimmed(subject['info']) ?? '',
      },
    };
  }
}
