import 'package:baka/utils/json_values.dart';

class ContinueWatchingEntry {
  const ContinueWatchingEntry(this.record, this.progress);
  final Map<String, dynamic> record;
  final double progress;

  String get key => _animeKey(record);
  int get watchedAt => toInt(record['watchTime']) ?? 0;
  bool get isFinished => record['isFinished'] == true;

  int? get bgmId {
    final id = toInt(record['bgmId']);
    return id != null && id > 0 ? id : null;
  }

  String get episodeLabel {
    final number = toInt(record['episodeNumber']);
    if (number == null) return isFinished ? '上集已看完' : '继续观看';
    final label = number.toString().padLeft(2, '0');
    return isFinished ? '第$label集已看完' : '继续观看 $label';
  }
}

List<ContinueWatchingEntry> buildContinueWatching(
  Iterable<Map<String, dynamic>> history, {
  int limit = 12,
  int minPositionMs = 10000,
}) {
  final latest = <String, ContinueWatchingEntry>{};
  for (final record in history) {
    final index = toInt(record['index']);
    final duration = toInt(record['duration']) ?? 0;
    final position = toInt(record['position']) ?? 0;
    if (index == null || index < 0 || duration <= 0) continue;
    if (position < minPositionMs) continue;

    final entry = ContinueWatchingEntry(
      record,
      (position / duration).clamp(0.0, 1.0),
    );
    final key = entry.key;
    final existing = latest[key];
    if (existing == null || entry.watchedAt > existing.watchedAt) {
      latest[key] = entry;
    }
  }

  final entries = latest.values.toList()
    ..sort((a, b) => b.watchedAt.compareTo(a.watchedAt));
  return entries.take(limit).toList(growable: false);
}

String _animeKey(Map record) {
  final bgmId = toInt(record['bgmId']);
  if (bgmId != null && bgmId > 0) return 'bgm_$bgmId';
  final id = record['id']?.toString();
  if (id != null && id.isNotEmpty) return 'id_$id';
  return 'title_${record['title']}';
}
