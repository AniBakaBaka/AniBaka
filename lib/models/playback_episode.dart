import 'dart:convert';

import 'package:baka/utils/json_values.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

@immutable
class PlaybackEpisode {
  const PlaybackEpisode({required this.title, required this.lines});

  final String title;
  final List<String> lines;

  Iterable<int> get availableLineIndexes sync* {
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].isNotEmpty) yield i + 1;
    }
  }

  int? playableLine(int preferred) {
    if (lineAt(preferred) != null) return preferred;
    final index = lines.indexWhere((line) => line.isNotEmpty);
    return index < 0 ? null : index + 1;
  }

  /// Preferred route first, followed by each remaining distinct media token.
  Iterable<int> distinctLineIndexes(int preferred) sync* {
    final seen = <String>{};
    if (lineAt(preferred) case final token?) {
      seen.add(token);
      yield preferred;
    }
    for (final index in availableLineIndexes) {
      if (seen.add(lines[index - 1])) yield index;
    }
  }

  String? lineAt(int oneBasedIndex) {
    final index = oneBasedIndex - 1;
    return index >= 0 && index < lines.length && lines[index].isNotEmpty
        ? lines[index]
        : null;
  }
}

/// Bangumi 正篇目录本身可供详情页展示，不带播放线路。
final class BgmEpisode extends PlaybackEpisode {
  const BgmEpisode({
    required this.id,
    required this.sort,
    this.name,
    this.airDate,
    this.overview,
  }) : super(
         title: name == null ? '第$sort集' : '第$sort集 $name',
         lines: const [],
       );

  factory BgmEpisode.fromJson(Map json) {
    final sort = json['sort'] as num;
    return BgmEpisode(
      id: toInt(json['id']) ?? 0,
      sort: sort == sort.truncate() ? sort.truncate() : sort,
      name: trimmed(json['name_cn']) ?? trimmed(json['name']),
      airDate: trimmed(json['airdate']),
      overview: trimmed(json['desc']),
    );
  }

  final int id;
  final num sort;
  final String? name, airDate, overview;
  int? get number => sort is int && sort > 0 ? sort as int : null;
}

extension BgmEpisodes on List<BgmEpisode> {
  /// 按 sort 查找首个匹配。自动绑定跳过区间时，重复集号不能确定唯一剧集。
  BgmEpisode? byNumber(num? number, {bool unique = false}) {
    if (number == null) return null;
    var lo = 0, hi = length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (this[mid].sort < number) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == length || this[lo].sort != number) return null;
    if (unique && lo + 1 < length && this[lo + 1].sort == number) return null;
    return this[lo];
  }
}

abstract final class PlaybackEpisodeCatalog {
  static const _separator = r'$';
  // 只规范序号的前导零与标题分隔符，保留集号（含半集）和副标题。
  static final _ordinal = RegExp(r'^(\d+)(\.\d+)?(?:[\s.、:：]+|$)');

  static Object _key(String title) {
    final match = _ordinal.matchAsPrefix(title);
    if (match == null) return title;
    final digits = match[1]!;
    return (
      int.tryParse(digits) ?? digits,
      match[2],
      title.substring(match.end),
    );
  }

  // 旧格式的 videoList 有内容时优先，否则按行读取 videos。
  static Iterable<(String, Object, int)> _rows(Map data) sync* {
    final list = data['videoList'];
    final videos = data['videos'];
    for (final rows in <Iterable<Object?>>[
      if (list is List) list,
      if (videos is String) LineSplitter.split(videos),
    ]) {
      var found = false;
      for (final row in rows) {
        if (row is PlaybackEpisode) {
          yield (row.title.trim(), row, -1);
        } else if (row is String && row.trim().isNotEmpty) {
          final end = row.indexOf(_separator);
          yield ((end < 0 ? row : row.substring(0, end)).trim(), row, end);
        } else {
          continue;
        }
        found = true;
      }
      if (found) return;
    }
  }

  static List<PlaybackEpisode> episodesOf(Map data) {
    final list = data['videoList'];
    if (list is List<PlaybackEpisode>) return list;

    final byTitle = <Object, PlaybackEpisode>{};
    for (final (title, row, end) in _rows(data)) {
      final episode = byTitle.putIfAbsent(
        _key(title),
        () => PlaybackEpisode(
          title: title,
          lines: List<String>.empty(growable: true),
        ),
      );
      if (row is PlaybackEpisode) {
        episode.lines.addAll(row.lines);
      } else if (end >= 0) {
        final lines = (row as String).substring(end + 1).split(_separator);
        episode.lines.addAll(lines.map((line) => line.trim()));
      }
    }
    return byTitle.values.toList(growable: false);
  }

  static int countFrom(Map data) {
    final list = data['videoList'];
    if (list is List<PlaybackEpisode>) return list.length;
    return {for (final (title, _, _) in _rows(data)) _key(title)}.length;
  }

  /// 调用方规范化搜索词，排序只改变界面的读取方向。
  static List<int> filterIndexes(
    List<PlaybackEpisode> episodes,
    String query,
  ) => [
    for (var i = 0; i < episodes.length; i++)
      if (episodes[i].title.toLowerCase().contains(query)) i,
  ];
}

/// 从分集标题里读集号；排除分辨率、年份这类数字。
int? parseEpisodeNumber(String title) {
  final text = title.trim();
  if (text.isEmpty) return null;
  for (final (pattern, explicit) in _patterns) {
    final match = pattern.firstMatch(text);
    if (match == null) continue;
    final value = int.tryParse(match.group(1)!);
    if (value == null || !_isPlausibleEpisode(value, explicit: explicit)) {
      continue;
    }
    // 半集（`9.5`）不按整数集号处理。
    final digits = match.group(1)!;
    final whole = match.group(0)!;
    var end = match.start + whole.lastIndexOf(digits) + digits.length;
    while (end < text.length && ')]】'.contains(text[end])) {
      end++;
    }
    if (end + 1 < text.length &&
        text[end] == '.' &&
        _isAsciiDigit(text[end + 1])) {
      continue;
    }
    return value;
  }
  return null;
}

class EpisodeNumbering {
  // 播放请求共享只读剧集目录；目录释放时，对应的索引也可回收。
  static final _catalogs = Expando<EpisodeNumbering>();
  factory EpisodeNumbering.forEpisodes(List<PlaybackEpisode> episodes) =>
      _catalogs[episodes] ??= EpisodeNumbering._(episodes);

  EpisodeNumbering._(List<PlaybackEpisode> episodes)
    : _numbers = episodes.map((e) => e is BgmEpisode ? e.number : parseEpisodeNumber(e.title)).toList(growable: false) {
    for (final (index, number) in _numbers.indexed) {
      if (number == null) continue;
      if (_indexByNumber.containsKey(number)) {
        _indexByNumber.clear();
        return;
      }
      _indexByNumber[number] = index;
    }
    if (!isUsable) return;

    // Ordered catalogs need no permutation. A stable sort leaves unnumbered
    // specials in source order after the numbered episodes.
    final indices = _numbers.asMap().keys;
    num sortKey(int index) => _numbers[index] ?? double.infinity;
    if (indices.isSortedBy(sortKey)) return;
    _reversed =
        _indexByNumber.length == _numbers.length &&
        _indexByNumber.keys.isSorted((a, b) => b.compareTo(a));
    if (_reversed) return;
    _order = indices.sortedBy(sortKey);
    _positions = List.filled(_order.length, 0);
    for (final (position, index) in _order.indexed) {
      _positions[index] = position;
    }
  }

  final List<int?> _numbers;
  final _indexByNumber = <int, int>{};
  bool _reversed = false;
  List<int> _order = const [];
  List<int> _positions = const [];

  bool get isUsable => _indexByNumber.isNotEmpty;
  int? numberAt(int index) =>
      isUsable && index >= 0 ? _numbers.elementAtOrNull(index) : null;
  int? indexOfNumber(int number) => _indexByNumber[number];

  int? nextIndex(int index) => _adjacent(index, 1);
  int? previousIndex(int index) => _adjacent(index, -1);
  int remainingAfter(int index) => _numbers.length - 1 - positionOf(index);

  int _sourceOrder(int index) =>
      _reversed ? _numbers.length - 1 - index : index;
  int positionOf(int index) =>
      _positions.isEmpty ? _sourceOrder(index) : _positions[index];
  int indexAt(int position) =>
      _order.isEmpty ? _sourceOrder(position) : _order[position];

  int? _adjacent(int index, int step) {
    if (index < 0 || index >= _numbers.length) return null;
    final position = positionOf(index) + step;
    if (position < 0 || position >= _numbers.length) return null;
    return indexAt(position);
  }
}

const _implausibleNumbers = <int>{360, 480, 540, 576, 720, 1080, 1440, 2160};

bool _isAsciiDigit(String char) {
  final code = char.codeUnitAt(0);
  return code >= 0x30 && code <= 0x39;
}

bool _isPlausibleEpisode(int value, {required bool explicit}) {
  if (value < 1 || value > 999) return false;
  // 分辨率数值不按集号处理。
  if (!explicit && _implausibleNumbers.contains(value)) return false;
  return true;
}

/// 正则按顺序尝试，命中即返回。
/// 第二列为 true 表示写法本身已点明是集号，可跳过分辨率黑名单。
final _patterns = <(RegExp, bool)>[
  // 第9集 / 第 12 话 / 第3話
  (RegExp(r'第\s*(\d{1,4})\s*[集话話回]'), true),
  // EP09 / EP.09 / Episode 9 / E09（前面不能紧贴字母）
  (
    RegExp(
      r'(?:^|[^A-Za-z0-9])(?:episode|ep|e)\s*\.?\s*(\d{1,4})(?![0-9])',
      caseSensitive: false,
    ),
    true,
  ),
  // [09] / (09) / 【09】
  (RegExp(r'[\[\(【]\s*(\d{1,4})\s*[\]\)】]'), false),
  // 名字 - 09
  (RegExp(r'[-–—_]\s*(\d{1,4})(?:\s*[vV]\d)?\s*$'), false),
  // 09 / 09 标题 / 09.标题
  (RegExp(r'^\s*(\d{1,4})(?:\s*[vV]\d)?\s*(?:$|[\s.、:：])'), false),
];
