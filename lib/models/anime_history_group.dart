import 'package:baka/utils/json_values.dart';

typedef HistoryRecord = Map<String, dynamic>;

/// Group only for display. Every record keeps its playback route and position.
class AnimeHistoryGroup {
  AnimeHistoryGroup(this.identity);
  final HistoryRecord identity;
  final records = <HistoryRecord>[];
  HistoryRecord get latest => records.first;
}

String _historySource(Map record) {
  final source = record['source']?.toString().trim() ?? '';
  return source.isEmpty || source == 'history' ? 'internal' : source;
}

int? _subject(Map record) {
  final id = toInt(record['bgmId']);
  return id != null && id > 0 ? id : null;
}

List<AnimeHistoryGroup> groupAnimeHistory(List<HistoryRecord> history) {
  final bySubject = <int, AnimeHistoryGroup>{};
  final byId = <(String, String), Set<AnimeHistoryGroup>>{};
  final byTitle = <String, Set<AnimeHistoryGroup>>{};
  final membership = Map<HistoryRecord, AnimeHistoryGroup>.identity();
  // Resolve known subjects first so a legacy title cannot join two seasons.
  for (final known in [true, false]) {
    for (final record in history) {
      final subject = _subject(record);
      if ((subject != null) != known) continue;
      final id = record['id']?.toString().trim() ?? '';
      final route = (_historySource(record), id);
      final title = record['title']?.toString().trim() ?? '';
      final group = subject != null
          ? bySubject.putIfAbsent(subject, () => AnimeHistoryGroup(record))
          : (id.isEmpty ? null : byId[route]?.singleOrNull) ??
                (title.isEmpty ? null : byTitle[title]?.singleOrNull) ??
                AnimeHistoryGroup(record);
      if (id.isNotEmpty) (byId[route] ??= {}).add(group);
      if (title.isNotEmpty) (byTitle[title] ??= {}).add(group);
      membership[record] = group;
    }
  }
  final groups = <AnimeHistoryGroup>{};
  // Repository records are ordered by most recent playback.
  for (final record in history) {
    final group = membership[record]!;
    groups.add(group);
    group.records.add(record);
  }
  return groups.toList(growable: false);
}
