import 'package:baka/utils/json_values.dart';

typedef HistoryRecord = Map<String, dynamic>;

(String, String)? historyRoute(Map data, {String? source}) {
  final id = trimmed(data['id']);
  if (id == null) return null;
  final name = trimmed(source ?? data['source']);
  return (name == null || name == 'history' ? 'internal' : name, id);
}

class AnimeHistoryGroup {
  AnimeHistoryGroup(this.bgmId);
  final int? bgmId;
  final records = <HistoryRecord>[];
  HistoryRecord get latest => records.first;
}

/// Repository order is newest first. A legacy alias can identify a subject
/// only when all records using that alias agree.
List<AnimeHistoryGroup> groupAnimeHistory(
  List<HistoryRecord> history, {
  bool Function(HistoryRecord)? include,
}) {
  final known = <Object, int>{};
  final inferred = <(String, String), int>{};
  // Zero marks an alias shared by multiple subjects.
  void bind<K>(Map<K, int> index, K? key, int subject) {
    if (key == null) return;
    final previous = index[key];
    if (previous == null) {
      index[key] = subject;
    } else if (previous != subject) {
      index[key] = 0;
    }
  }

  for (final record in history) {
    final id = toInt(record['bgmId']) ?? 0;
    if (id <= 0) continue;
    bind(known, historyRoute(record), id);
    bind(known, trimmed(record['title']), id);
  }
  // A legacy route may span several translations. Resolve it before emitting
  // any groups, so changing the watch order cannot change its identity.
  if (known.isNotEmpty) {
    for (final record in history) {
      if ((toInt(record['bgmId']) ?? 0) > 0) continue;
      final subject = known[trimmed(record['title'])];
      if (subject == null || subject == 0) continue;
      final route = historyRoute(record);
      if (!known.containsKey(route)) bind(inferred, route, subject);
    }
  }

  final groups = <Object, AnimeHistoryGroup>{};
  for (final record in history) {
    if (include != null && !include(record)) continue;
    var id = toInt(record['bgmId']) ?? 0;
    Object key = id;
    if (id <= 0) {
      final route = historyRoute(record);
      final title = trimmed(record['title']);
      final routeId = known[route] ?? inferred[route] ?? 0;
      id = routeId > 0 ? routeId : known[title] ?? 0;
      key = id > 0 ? id : route ?? title ?? record;
    }
    (groups[key] ??= AnimeHistoryGroup(id > 0 ? id : null)).records.add(record);
  }
  return groups.values.toList(growable: false);
}
