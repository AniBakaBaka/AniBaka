import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class SearchHistoryStore {
  SearchHistoryStore(this._preferences);

  static const _key = 'search_history';
  static const _limit = 15;
  final SharedPreferences _preferences;

  List<String> read() {
    final stored = _preferences.getString(_key);
    if (stored == null) return const [];
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! List) return const [];
      final entries = <String>{};
      for (final item in decoded) {
        final term = item.toString().trim();
        if (term.isNotEmpty) entries.add(term);
        if (entries.length == _limit) break;
      }
      return entries.toList();
    } on FormatException {
      return const [];
    }
  }

  List<String> record(String term) {
    final entries = read();
    if (entries.firstOrNull == term) return entries;
    return _save([
      term,
      ...entries.where((entry) => entry != term).take(_limit - 1),
    ]);
  }

  List<String> remove(String term) => _save([...read()]..remove(term));

  void clear() => unawaited(_preferences.remove(_key));

  List<String> _save(List<String> entries) {
    if (entries.isEmpty) {
      clear();
    } else {
      unawaited(_preferences.setString(_key, jsonEncode(entries)));
    }
    return entries;
  }
}
