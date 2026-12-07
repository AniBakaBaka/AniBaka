import 'dart:convert';

import 'package:baka/instance.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/utils/title_matcher.dart';

abstract final class MatchMemoryService {
  static const _ttl = Duration(days: 14);
  static const _maxEntries = 200;
  static const _storageKey = 'match_memory_v1';
  static const _aliasesKey = 'video_source_search_aliases';

  // Old files can have arbitrary insertion order. Restore oldest-first once.
  static final _entries = _loadEntries();
  static final _aliases =
      (jsonDecode(Instances.sp.getString(_aliasesKey) ?? '{}')
              as Map<String, dynamic>)
          .cast<String, List<dynamic>>();

  static List<String> readAliases(String key, {required String fallbackKey}) =>
      (_aliases[key] ?? _aliases[fallbackKey])?.cast<String>() ?? const [];

  static Future<void> saveAliases(String key, List<String> values) async {
    // An explicit empty list overrides any aliases inherited from the title.
    _aliases[key] = values;
    await Instances.sp.setString(_aliasesKey, jsonEncode(_aliases));
  }

  static String _key(String title, int? bgmId) => bgmId != null && bgmId > 0
      ? 'bgm:$bgmId'
      : 'title:${TitleFingerprint.normalize(title)}';

  static SourceSearchResult? read({required String title, int? bgmId}) {
    final key = _key(title, bgmId);
    final entry = _entries[key];
    if (entry == null) return null;
    final age =
        DateTime.now().millisecondsSinceEpoch - (entry['updatedAtMs'] as int);
    if (age < 0 || age >= _ttl.inMilliseconds) {
      _entries.remove(key);
      return null;
    }
    final source = entry['source'] as String;
    return SourceSearchResult(
      Series(entry['seriesId'] as String, entry['title'] as String? ?? ''),
      source: source,
      displayName: entry['sourceDisplayName'] as String? ?? source,
    );
  }

  static Future<void> writeSuccess(
    SourceSearchResult item, {
    required String title,
    int? bgmId,
  }) async {
    if (item.source == 'internal' || item.source.isEmpty || item.id.isEmpty) {
      return;
    }
    final key = _key(title, bgmId);
    final now = DateTime.now().millisecondsSinceEpoch;
    _entries.remove(key);
    _entries[key] = {
      'source': item.source,
      'seriesId': item.id,
      'title': item.title,
      'sourceDisplayName': item.displayName,
      'updatedAtMs': now,
    };
    final cutoff = now - _ttl.inMilliseconds;
    while (_entries.length > _maxEntries ||
        (_entries.values.first['updatedAtMs'] as int) <= cutoff) {
      _entries.remove(_entries.keys.first);
    }
    await Instances.sp.setString(_storageKey, jsonEncode(_entries));
  }

  static Future<void> remove({required String title, int? bgmId}) async {
    if (_entries.remove(_key(title, bgmId)) != null) {
      await Instances.sp.setString(_storageKey, jsonEncode(_entries));
    }
  }

  static Map<String, Map<String, dynamic>> _loadEntries() {
    final raw = Instances.sp.getString(_storageKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final entries =
          decoded.cast<String, Map<String, dynamic>>().entries.where((e) {
            final time = e.value['updatedAtMs'] as int;
            return time <= now &&
                now - time < _ttl.inMilliseconds &&
                (e.value['source'] as String).isNotEmpty &&
                (e.value['seriesId'] as String).isNotEmpty;
          }).toList()..sort(
            (a, b) => (a.value['updatedAtMs'] as int).compareTo(
              b.value['updatedAtMs'] as int,
            ),
          );
      return Map.fromEntries(
        entries.skip(
          entries.length > _maxEntries ? entries.length - _maxEntries : 0,
        ),
      );
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
  }
}
