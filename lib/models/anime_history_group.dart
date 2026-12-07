import 'package:baka/utils/json_values.dart';

typedef HistoryRecord = Map<String, dynamic>;

(String, String)? historyRoute(Map data, {String? source}) {
  final id = trimmed(data['id']) ?? trimmed(data['seriesUrl']);
  if (id == null) return null;
  final name = trimmed(source ?? data['source']);
  return (name == null || name == 'history' ? 'internal' : name, id);
}

class AnimeHistoryGroup {
  AnimeHistoryGroup(this.bgmId);
  final int? bgmId;
  final records = <HistoryRecord>[];
  HistoryRecord get latest => records.first;

  /// The most recent route for each numbered episode. Unnumbered specials
  /// retain their own playback entries because catalog indices vary by source.
  List<HistoryRecord> get episodes {
    final numbers = <int>{};
    return records
        .where((record) {
          final number = toInt(record['episodeNumber']);
          return number == null || numbers.add(number);
        })
        .toList(growable: false);
  }
}

/// Repository order is newest first. A legacy alias can identify a subject
/// only when all records using that alias agree. A shelf requesting the
/// [latestLimit] most recent subjects only needs one record per subject.
List<AnimeHistoryGroup> groupAnimeHistory(
  List<HistoryRecord> history, {
  bool Function(HistoryRecord)? include,
  int? latestLimit,
}) {
  if (latestLimit != null && latestLimit <= 0) return [];
  final keyFor = _historyKeyFor(history);
  final groups = <Object, AnimeHistoryGroup>{};
  for (final record in history) {
    if (include != null && !include(record)) continue;
    final key = keyFor(record);
    final group = groups[key] ??= AnimeHistoryGroup(key is int ? key : null);
    if (latestLimit == null || group.records.isEmpty) group.records.add(record);
    if (groups.length == latestLimit) break;
  }
  return groups.values.toList(growable: false);
}

int countAnimeHistory(List<HistoryRecord> history) {
  final keyFor = _historyKeyFor(history);
  return {for (final record in history) keyFor(record)}.length;
}

final _titleSpaces = RegExp(r'\s+');

String? _historyTitle(HistoryRecord record) {
  final title = trimmed(record['title']);
  if (title == null || title == '未知标题' || title == '未知番剧') return null;
  return title.toLowerCase().replaceAll(_titleSpaces, ' ');
}

Object Function(HistoryRecord) _historyKeyFor(List<HistoryRecord> history) {
  final owners = <Object, int>{};
  final aliases = <Object, Set<Object>>{};
  for (final record in history) {
    final subject = toInt(record['bgmId']) ?? 0;
    final route = historyRoute(record);
    final title = _historyTitle(record);
    for (final alias in <Object>[?route, ?title]) {
      aliases.putIfAbsent(alias, () => {});
      if (subject > 0) {
        owners.update(
          alias,
          (old) => old == subject ? old : 0,
          ifAbsent: () => subject,
        );
      }
    }
    if (route != null && title != null) {
      aliases[route]!.add(title);
      aliases[title]!.add(route);
    }
  }

  // Follow source/title aliases, including renamed entries without a Bangumi
  // ID. A shared alias must never join two separately identified subjects.
  final resolved = <Object, Object>{};
  final visited = <Object>{};
  for (final alias in aliases.keys) {
    if (owners[alias] == 0 || !visited.add(alias)) continue;
    final component = [alias];
    final subjects = <int>{};
    for (var i = 0; i < component.length; i++) {
      final current = component[i];
      if (owners[current] case final int subject) subjects.add(subject);
      for (final next in aliases[current]!) {
        if (owners[next] != 0 && visited.add(next)) component.add(next);
      }
    }
    if (subjects.length > 1) continue;
    final key = subjects.firstOrNull ?? alias;
    for (final member in component) {
      resolved[member] = key;
    }
  }

  return (record) {
    final id = toInt(record['bgmId']) ?? 0;
    if (id > 0) return id;
    final route = historyRoute(record);
    final title = _historyTitle(record);
    for (final alias in [route, title]) {
      if (owners[alias] case final int subject when subject > 0) return subject;
    }
    return resolved[route] ?? resolved[title] ?? route ?? title ?? record;
  };
}
