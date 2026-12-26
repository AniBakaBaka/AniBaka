import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:quiver/collection.dart' show LruMap;

import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/features/danmaku/danmaku_item.dart';
import 'package:baka/utils/title_matcher.dart';

/// Episode data shared by playback, manual matching and offline downloads.
class DanmakuRepository {
  DanmakuRepository({this._api});

  final ApiTransport? _api;
  static const maxCachedEpisodes = 5;
  static const maxCachedItems = 50000;
  final _cache = LruMap<String, List<DanmakuItem>>(
    maximumSize: maxCachedEpisodes,
  );

  Future<List<DanmakuItem>> fetch({
    required int subjectId,
    required int episodeNumber,
    String? title,
    Future<void>? abortTrigger,
  }) async {
    final key = '$subjectId-$episodeNumber';
    final cached = _cache[key];
    if (cached != null) return cached;
    final rows = await getDanmu(
      subjectId,
      episodeNumber,
      title?.trim(),
      abortTrigger: abortTrigger,
      api: _api,
    );
    final items = _decodeItems(rows);
    if (items.isNotEmpty) cacheItems(key, items);
    return items;
  }

  Future<List<DanmakuItem>> loadLocal(
    String? path, {
    String? danmakuPath,
  }) async {
    if (path == null) return const [];
    for (final candidate in [
      ?danmakuPath,
      if (!path.startsWith('http://') && !path.startsWith('https://'))
        '${path}_danmaku.json',
    ]) {
      final file = File(candidate);
      if (await file.exists()) return decodeDanmaku(await file.readAsString());
    }
    return const [];
  }

  void clearCache() => _cache.clear();

  @visibleForTesting
  void cacheItems(String key, List<DanmakuItem> items) {
    if (items.length > maxCachedItems) return;
    _cache[key] = items;
    var count = cacheSize.items;
    while (count > maxCachedItems) {
      count -= _cache.remove(_cache.keys.last)!.length;
    }
  }

  @visibleForTesting
  ({int episodes, int items}) get cacheSize => (
    episodes: _cache.length,
    items: _cache.values.map((items) => items.length).sum,
  );

  @visibleForTesting
  Iterable<String> get cachedKeys => _cache.keys;
}

List<DanmakuItem> decodeDanmaku(String raw) {
  if (raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    return _decodeItems(switch (decoded) {
      final List rows || {'data': final List rows} => rows,
      _ => const [],
    });
  } on FormatException catch (error) {
    Log.w('Danmaku', '解析弹幕异常: $error');
    return const [];
  }
}

List<DanmakuItem> _decodeItems(List<dynamic> rows) {
  final items = rows.map(DanmakuItem.tryParse).nonNulls.toList();
  if (!items.isSortedBy((item) => item.time)) {
    mergeSort(items, compare: (a, b) => a.time.compareTo(b.time));
  }
  return items;
}

Future<List<dynamic>> getDanmu(
  int bgmId,
  int episodeIndex,
  String? title, {
  Future<void>? abortTrigger,
  ApiTransport? api,
}) async {
  final season = title == null ? null : extractSeason(title);
  final uri = Uri.https('danmu.anibaka.com', '/danmu/list', {
    'gv': '$bgmId',
    'p': '$episodeIndex',
    if (title != null && title.isNotEmpty) 'title': title,
    if (season != null) 'season': '$season',
  });
  final response = await (api ?? apiTransport).getJson<Map<String, dynamic>>(
    uri.toString(),
    // The service bounds lookup work to 10s; leave room for the network/body.
    timeout: const Duration(seconds: 15),
    abortTrigger: abortTrigger,
    notifyOnError: false,
  );
  if (response['retryable'] == true || response['imported'] == true) {
    throw ApiException(response['message'] as String? ?? '弹幕暂时不可用，请重试');
  }
  final data = response['data'];
  if (data is! List) throw const FormatException('弹幕响应缺少有效 data');
  return data;
}
