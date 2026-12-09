import 'dart:collection';

import 'package:baka/api/playback.dart';
import 'package:baka/api/post.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/source_registry.dart';

late SourceAdapterService sourceRepository;
late SourceCatalog sourceCatalog;

/// 搜索和播放共用同一目录、适配器缓存与 HTTP 会话。
class SourceAdapterService {
  SourceAdapterService(this.catalog) {
    catalog.addListener(_pruneAdapters);
  }

  static const int _maxCachedAdapters = 24;

  final SourceCatalog catalog;

  /// LinkedHashMap insertion order = LRU (re-insert on hit).
  final LinkedHashMap<String, ({SourceAdapter adapter, SourceRule rule})>
  _adapterCache = LinkedHashMap();

  final Map<Object, SourceAdapter> _playbackOwners = {};
  final Set<SourceAdapter> _retired = {};
  bool _disposed = false;

  void retainPlayback(Object owner, SourceAdapter adapter) {
    if (_disposed) throw StateError('SourceAdapterService is disposed');
    _playbackOwners[owner] = adapter;
    _trimAdapters();
  }

  void releasePlayback(Object owner) {
    _playbackOwners.remove(owner);
    _trimAdapters();
  }

  bool _inUse(SourceAdapter adapter) =>
      adapter.hasActiveOperations || _playbackOwners.containsValue(adapter);

  void _retire(SourceAdapter adapter) {
    if (_inUse(adapter)) {
      _retired.add(adapter);
    } else {
      adapter.onIdle = null;
      adapter.dispose();
    }
  }

  void _trimAdapters({SourceAdapter? keep}) {
    _retired.removeWhere((adapter) {
      if (_inUse(adapter)) return false;
      adapter.onIdle = null;
      adapter.dispose();
      return true;
    });
    while (_adapterCache.length > _maxCachedAdapters) {
      String? victim;
      for (final entry in _adapterCache.entries) {
        if (!identical(entry.value.adapter, keep) &&
            !_inUse(entry.value.adapter)) {
          victim = entry.key;
          break;
        }
      }
      if (victim == null) break;
      _retire(_adapterCache.remove(victim)!.adapter);
    }
  }

  Future<void> init() => catalog.init();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    catalog.removeListener(_pruneAdapters);
    for (final entry in _adapterCache.values) {
      entry.adapter.onIdle = null;
      entry.adapter.dispose();
    }
    for (final adapter in _retired) {
      adapter.onIdle = null;
      adapter.dispose();
    }
    _retired.clear();
    _playbackOwners.clear();
    _adapterCache.clear();
  }

  Future<List<SourceSearchResult>> search(
    String sourceKey,
    String query, {
    bool enhanceWithBgm = true,
  }) async {
    if (sourceKey == 'internal') {
      final posts = await getSearch(
        query,
        abortTrigger: SourceOperation.current?.token.whenCancelled,
      );
      return [
        for (final post in posts)
          if (post['videos'] != null || post['videoList'] != null)
            SourceSearchResult.post(post),
      ];
    }
    final adapter = _requireAdapter(sourceKey);
    final displayName = _displayName(sourceKey);
    final results = await adapter.search(query, enhanceWithBgm: enhanceWithBgm);
    return [
      for (final series in results)
        SourceSearchResult(series, source: sourceKey, displayName: displayName),
    ];
  }

  /// Loads the catalog of [item]. [metadata] is merged once at construction.
  Future<PlaybackRequest?> buildPlaybackRequest(
    SourceSearchResult item, {
    Map<String, dynamic> metadata = const {},
  }) async {
    final sourceKey = item.source;
    if (item.postData case final post?) {
      return PlaybackRequest.fromMap(
        post,
        source: sourceKey,
        metadataUpdates: metadata,
      );
    }
    final adapter = _requireAdapter(sourceKey);
    final seriesId = item.id;
    final catalog = await adapter.getPlaybackCatalog(seriesId);
    SourceOperation.check();
    if (catalog.isEmpty) return null;

    final displayName = item.displayName;
    final cover = item.cover;
    return PlaybackRequest(
      source: sourceKey,
      episodes: catalog.episodes,
      sourceNames: catalog.sourceNames,
      episodeIndex: 0,
      lineIndex: 1,
      metadata: {
        'id':
            AdapterRegistry.descriptorFor(
              sourceKey,
            )?.resolveNumericId(seriesId) ??
            stableSourceId(seriesId),
        'seriesId': seriesId,
        'seriesUrl': seriesId,
        'title': item.title,
        'sourceUrl': adapter.baseUrl,
        'sourceDisplayName': displayName,
        'sort': '番剧',
        'tag': displayName,
        'content':
            AdapterRegistry.isCustomSource(sourceKey) &&
                adapter.rule.description.isNotEmpty
            ? adapter.rule.description
            : '来源: $displayName',
        if (cover.isNotEmpty) 'image': cover,
        'bgmId': ?item.series?.bgmId,
        'score': ?item.series?.score,
        ...metadata,
      },
    );
  }

  SourceAdapter _requireAdapter(String sourceKey) {
    SourceOperation.check();
    return adapterFor(sourceKey) ?? (throw StateError('视频源不可用: $sourceKey'));
  }

  Future<PlaybackMedia> resolveLineMedia(String source, String token) =>
      _requireAdapter(source).resolveLineMedia(token);

  /// 播放、投屏、缓存共用线路选择与预解析结果。调用方决定请求的生命周期。
  Future<String?> resolveEpisodeUrl(PlaybackRequest request, int index) async {
    SourceOperation.check();
    final episodes = request.episodes;
    if (index < 0 || index >= episodes.length) return null;
    final episode = episodes[index];
    final line = episode.playableLine(request.lineIndex ?? 1);
    if (line == null) return null;
    final token = episode.lineAt(line)!;
    if (request.source == '_local') return token;
    final cached = request.prefetchedMediaFor(index, line, token);
    if (cached != null) return cached.url;
    if (AdapterRegistry.isAdapterSource(request.source)) {
      final media = await resolveLineMedia(request.source, token);
      return media.url.isEmpty ? null : media.url;
    }
    return getPlayUrl(
      token,
      abortTrigger: SourceOperation.current?.token.whenCancelled,
    );
  }

  /// 按 source key 取（或创建）缓存中的适配器实例。
  ///
  /// 与 [buildPlaybackRequest] 共用同一 LRU 缓存，保证搜索/探针阶段的 Cookie
  /// 与后续 `resolvePlaybackMedia` 一致。
  SourceAdapter? adapterFor(String sourceKey) {
    if (_disposed) throw StateError('SourceAdapterService is disposed');
    final rule = catalog.sourceForKey(sourceKey)?.rule;
    final cached = _adapterCache.remove(sourceKey);
    if (cached != null && identical(cached.rule, rule)) {
      _adapterCache[sourceKey] = cached;
      return cached.adapter;
    }
    if (cached != null) _retire(cached.adapter);
    if (rule == null) return null;
    final adapter = SourceAdapter(rule);
    adapter.onIdle = _trimAdapters;
    _adapterCache[sourceKey] = (adapter: adapter, rule: rule);
    _trimAdapters(keep: adapter);
    return adapter;
  }

  String _displayName(String sourceKey) {
    final builtin = AdapterRegistry.descriptorFor(sourceKey);
    if (builtin != null) return builtin.displayName;
    final id = sourceKey.substring(AdapterRegistry.customSourcePrefix.length);
    return catalog.customSourceById(id)!.name;
  }

  void _pruneAdapters() {
    _adapterCache.removeWhere((key, entry) {
      if (identical(entry.rule, catalog.sourceForKey(key)?.rule)) return false;
      _retire(entry.adapter);
      return true;
    });
  }
}
