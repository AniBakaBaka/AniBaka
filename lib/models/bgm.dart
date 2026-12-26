import 'package:collection/collection.dart';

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

typedef BgmStaffMember = ({
  String displayName,
  String originalName,
  int type,
  String info,
  List<String> relations,
  String imageUrl,
  String epsText,
});

/// 解析 Bangumi `/staffs/positions` 分组列表并按职位优先级合并同一人。
List<BgmStaffMember> parseBgmStaffPositions(List<dynamic>? groups) =>
    mergeBgmStaff([
      for (final group in (groups ?? const []).whereType<Map>())
        ..._flattenStaffGroup(group),
    ]);

Iterable<Map<String, dynamic>> _flattenStaffGroup(Map group) sync* {
  final position = group['position'] as Map?;
  final positionId = toInt(position?['id']);
  final relation =
      trimmed(position?['cn']) ??
      trimmed(position?['en']) ??
      trimmed(position?['jp']) ??
      '';
  for (final entry in (group['staffs'] as List? ?? const []).whereType<Map>()) {
    final person = entry['person'] as Map?;
    if (person == null) continue;
    yield {
      'id': person['id'],
      'name': person['name'],
      'nameCN': person['nameCN'],
      'type': person['type'],
      'info': person['info'],
      'career': person['career'],
      'images': person['images'],
      'relation': relation,
      'positionId': ?positionId,
      'eps': entry['appearEps'] ?? '',
    };
  }
}

/// A person can have one row per role. Preserve credit order within each rank.
List<BgmStaffMember> mergeBgmStaff(List<Map<String, dynamic>> rows) {
  final groups = <Object, List<Map<String, dynamic>>>{};
  for (final row in rows) {
    final name = trimmed(row['name']) ?? trimmed(row['nameCN']);
    if (name == null) continue;
    final id = toInt(row['id']) ?? 0;
    (groups[id > 0 ? id : name] ??= []).add(row);
  }

  BgmStaffMember member(List<Map<String, dynamic>> credits) {
    String firstText(String key) =>
        credits.map((row) => trimmed(row[key])).nonNulls.firstOrNull ?? '';
    final name =
        trimmed(credits.first['name']) ?? trimmed(credits.first['nameCN'])!;
    final display = firstText('nameCN');
    final relations = {for (final row in credits) ?trimmed(row['relation'])};
    final images = credits.map((row) => row['images']).whereType<Map>();
    final episodes = credits.map(
      (row) => switch (row['eps']) {
        final List values => values.map(trimmed).nonNulls.join(', '),
        final String value => value.trim(),
        _ => '',
      },
    );
    return (
      displayName: display.isEmpty ? name : display,
      originalName: display.isEmpty || display == name ? '' : name,
      type: toInt(credits.first['type']) ?? 1,
      info: firstText('info'),
      relations: relations.toList(growable: false),
      imageUrl:
          images
              .map(
                (image) =>
                    trimmed(image['large']) ??
                    trimmed(image['medium']) ??
                    trimmed(image['grid']),
              )
              .nonNulls
              .firstOrNull ??
          '',
      epsText: episodes.firstWhereOrNull((text) => text.isNotEmpty) ?? '',
    );
  }

  final staff = groups.values.map(member).toList();
  mergeSort(
    staff,
    compare: (a, b) =>
        _staffPriority(a.relations).compareTo(_staffPriority(b.relations)),
  );
  return staff;
}

const _staffRolePriority = <String, int>{
  '动画制作': 0,
  '原作': 1,
  '总导演': 2,
  '导演': 3,
  '系列构成': 4,
  '脚本': 5,
  '人物设定': 6,
  '人物原案': 7,
  '音乐': 8,
  '音乐制作': 9,
  '总作画监督': 10,
  '作画监督': 11,
  '美术监督': 12,
  '色彩设计': 13,
  '摄影监督': 14,
  '音响监督': 15,
  '剪辑': 16,
  '总制片人': 17,
  '执行制片人': 18,
  '制片人': 19,
  '企画': 20,
  '分镜': 21,
  '演出': 22,
};

int _staffPriority(List<String> relations) {
  var best = 100;
  for (final relation in relations) {
    final rank = _staffRolePriority[relation];
    if (rank != null && rank < best) best = rank;
  }
  return best;
}
