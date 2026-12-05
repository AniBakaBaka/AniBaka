import 'dart:convert';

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
        final text = row as String;
        var start = end + 1;
        while (true) {
          final next = text.indexOf(_separator, start);
          episode.lines.add(
            text.substring(start, next < 0 ? null : next).trim(),
          );
          if (next < 0) break;
          start = next + 1;
        }
      }
    }
    return byTitle.values.toList(growable: false);
  }

  static int countFrom(Map data) {
    final list = data['videoList'];
    if (list is List<PlaybackEpisode>) return list.length;
    return {for (final (title, _, _) in _rows(data)) _key(title)}.length;
  }

  /// 按搜索词和正倒序过滤剧集下标。
  static List<int> filterIndexes(
    List<PlaybackEpisode> episodes, {
    required bool ascending,
    String searchQuery = '',
  }) {
    final query = searchQuery.trim().toLowerCase();
    final result = <int>[];
    final last = episodes.length - 1;

    for (var n = 0; n <= last; n++) {
      final i = ascending ? n : last - n;
      if (query.isEmpty || episodes[i].title.toLowerCase().contains(query)) {
        result.add(i);
      }
    }
    return result;
  }
}
