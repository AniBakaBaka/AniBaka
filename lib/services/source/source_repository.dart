import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/api/playback.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/source/source_codec.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/source/store/bundled_rule_store.dart';

/// 适配器的创建、缓存与搜索/播放调用入口。
///
/// [sourceCatalog] 保存规则。使用同一规则的调用方共享适配器与 HTTP 会话。
late SourceAdapterService sourceRepository;
late SourceCatalog sourceCatalog;

class SourceAdapterService {
  SourceAdapterService(this._catalog) {
    _catalog.addListener(_pruneAdapters);
  }

  static const int _maxCachedAdapters = 24;

  final SourceCatalog _catalog;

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

  Future<void> init() => _catalog.init();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _catalog.removeListener(_pruneAdapters);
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
    final rule = _catalog.sourceForKey(sourceKey)?.rule;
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
    return _catalog.customSourceById(id)!.name;
  }

  void _pruneAdapters() {
    _adapterCache.removeWhere((key, entry) {
      if (identical(entry.rule, _catalog.sourceForKey(key)?.rule)) return false;
      _retire(entry.adapter);
      return true;
    });
  }
}

/// Shared catalog of builtin enable/order state and custom sources.
///
/// Derived views are rebuilt only on mutation, not on every read.
class SourceCatalog extends ChangeNotifier {
  static const String _ruleVersionKeyPrefix = 'rule_hub_version:';
  static const String _disabledKeysKey = 'disabled_builtin_sources';
  static const String _orderKeysKey = 'ordered_builtin_sources';
  static const String _customSourcesKey = 'custom_sources';
  static const String _builtinOverridesKey = 'builtin_source_overrides';

  SourceCatalog(this.preferences) {
    _disabledKeys = preferences.getStringList(_disabledKeysKey)?.toSet() ?? {};
    final usedKeys = <String>{};
    final ordered = <AdapterDescriptor>[];
    for (final key
        in preferences.getStringList(_orderKeysKey) ?? const <String>[]) {
      final source = AdapterRegistry.descriptorFor(key);
      if (source != null && usedKeys.add(key)) ordered.add(source);
    }
    for (final source in AdapterRegistry.builtinSources) {
      if (usedKeys.add(source.key)) ordered.add(source);
    }
    _allSources = List<AdapterDescriptor>.unmodifiable(ordered);
    _customSourcesView = UnmodifiableListView<CustomSourceConfig>(
      _customSources,
    );
    _rebuildBuiltinViews();
  }

  final SharedPreferences preferences;

  static String installedVersionKey(String sourceId) =>
      '$_ruleVersionKeyPrefix$sourceId';

  /// The revision of the rule actually used by the adapter.
  int installedVersionFor(String sourceId) {
    if (AdapterRegistry.isBuiltinSource(sourceId)) {
      return builtinOverrideById(sourceId) == null
          ? BundledRuleStore.versionFor(sourceId)
          : preferences.getInt(installedVersionKey(sourceId)) ?? 0;
    }
    return customSourceById(sourceId) == null
        ? 0
        : preferences.getInt(installedVersionKey(sourceId)) ?? 0;
  }

  late Set<String> _disabledKeys;
  late List<AdapterDescriptor> _allSources;
  late List<AdapterDescriptor> _enabledBuiltin;

  final List<CustomSourceConfig> _customSources = <CustomSourceConfig>[];
  final Map<String, CustomSourceConfig> _builtinOverrides =
      <String, CustomSourceConfig>{};
  final Map<String, CustomSourceConfig> _bundledConfigCache =
      <String, CustomSourceConfig>{};
  late final List<CustomSourceConfig> _customSourcesView;
  final Map<String, int> _customIndexById = <String, int>{};
  List<CustomSourceConfig> _enabledCustom = const [];
  Future<void>? _initialization;

  List<AdapterDescriptor> get builtinSources => _allSources;
  List<AdapterDescriptor> get enabledBuiltinSources => _enabledBuiltin;
  List<AdapterDescriptor> get quickSearchSources => _enabledBuiltin;
  Iterable<({String key, String label})> get searchSources sync* {
    for (final source in enabledBuiltinSources) {
      yield (key: source.key, label: source.displayName);
    }
    for (final source in enabledCustomSources) {
      yield (
        key: AdapterRegistry.customSourceKey(source.id),
        label: source.name,
      );
    }
  }

  bool isBuiltinEnabled(String key) => !_disabledKeys.contains(key);

  Future<void> setSourceEnabled(String id, bool enabled) async {
    if (AdapterRegistry.isBuiltinSource(id)) {
      if (enabled == isBuiltinEnabled(id)) return;
      await _writeBuiltinEnabled(id, enabled);
      notifyListeners();
    } else {
      final index = _customIndexById[id];
      if (index == null || _customSources[index].enabled == enabled) return;
      _customSources[index] = _customSources[index].copyWith(enabled: enabled);
      await _commit();
    }
  }

  Future<bool> _writeBuiltinEnabled(String id, bool enabled) {
    if (enabled) {
      _disabledKeys.remove(id);
    } else {
      _disabledKeys.add(id);
    }
    _rebuildBuiltinViews();
    return preferences.setStringList(_disabledKeysKey, _disabledKeys.toList());
  }

  Future<void> reorderBuiltinSource(int oldIndex, int newIndex) async {
    final next = _allSources.toList();
    if (!_move(next, oldIndex, newIndex)) return;
    _allSources = List<AdapterDescriptor>.unmodifiable(next);
    _rebuildBuiltinViews();
    await preferences.setStringList(
      _orderKeysKey,
      next.map((item) => item.key).toList(growable: false),
    );
    notifyListeners();
  }

  void _rebuildBuiltinViews() {
    _enabledBuiltin = _disabledKeys.isEmpty
        ? _allSources
        : List.unmodifiable(_allSources.where((s) => isBuiltinEnabled(s.key)));
  }

  Future<void> init() => _initialization ??= _loadSources().catchError((
    Object error,
    StackTrace stack,
  ) {
    _initialization = null;
    Error.throwWithStackTrace(error, stack);
  });

  Future<void> _loadSources() async {
    await BundledRuleStore.load();
    await AppStorage.open(AppStorage.customSourcesBoxName);
    var storageChanged = false;
    final staleVersionKeys = <String>[];

    void loadBuiltinOverride(CustomSourceConfig source) {
      if (_bundledRuleReplacesOverride(source)) {
        storageChanged = true;
        staleVersionKeys.add(installedVersionKey(source.id));
        return;
      }
      final current = _builtinOverrides[source.id];
      if (current == null || source.updatedAt.isAfter(current.updatedAt)) {
        _builtinOverrides[source.id] = source;
      }
    }

    final storedOverrides = AppStorage.customSourcesBox.get(
      _builtinOverridesKey,
    );
    if (storedOverrides is List) {
      for (final json in storedOverrides.whereType<Map>()) {
        final source = CustomSourceConfig.fromJson(
          Map<String, dynamic>.from(json),
        );
        if (AdapterRegistry.isBuiltinSource(source.id)) {
          loadBuiltinOverride(source);
        }
      }
    }

    final storedSources = AppStorage.customSourcesBox.get(_customSourcesKey);
    if (storedSources is List) {
      for (final json in storedSources.whereType<Map>()) {
        final source = CustomSourceConfig.fromJson(
          Map<String, dynamic>.from(json),
        );
        if (AdapterRegistry.isBuiltinSource(source.id)) {
          loadBuiltinOverride(source);
          storageChanged = true;
        } else {
          _customSources.add(source);
        }
      }
    }

    if (staleVersionKeys.isNotEmpty) {
      await Future.wait(staleVersionKeys.toSet().map(preferences.remove));
    }
    if (storageChanged) {
      await _commit(overrides: true);
      return;
    }
    _rebuildCustomIndex();
  }

  bool _bundledRuleReplacesOverride(CustomSourceConfig source) {
    final revision = preferences.getInt(installedVersionKey(source.id));
    // Keep unversioned local edits and rules newer than the bundled snapshot.
    return revision != null &&
        BundledRuleStore.versionFor(source.id) > revision;
  }

  Future<void> _commit({
    bool custom = true,
    bool overrides = false,
    Iterable<Future<void>> writes = const [],
  }) async {
    if (custom) _rebuildCustomIndex();
    await Future.wait<void>([
      ...writes,
      if (custom || overrides)
        AppStorage.customSourcesBox.putAll({
          if (custom)
            _customSourcesKey: [for (final s in _customSources) s.toJson()],
          if (overrides)
            _builtinOverridesKey: [
              for (final s in _builtinOverrides.values) s.toJson(),
            ],
        }),
    ]);
    notifyListeners();
  }

  void _rebuildCustomIndex() {
    _customIndexById.clear();
    final enabled = <CustomSourceConfig>[];
    for (var i = 0; i < _customSources.length; i++) {
      final source = _customSources[i];
      _customIndexById[source.id] = i;
      if (source.enabled) enabled.add(source);
    }
    _enabledCustom = UnmodifiableListView(enabled);
  }

  List<CustomSourceConfig> get customSources => _customSourcesView;

  List<CustomSourceConfig> get enabledCustomSources => _enabledCustom;

  CustomSourceConfig? customSourceById(String id) {
    final index = _customIndexById[id];
    return index == null ? null : _customSources[index];
  }

  CustomSourceConfig? sourceForKey(String key) =>
      AdapterRegistry.isCustomSource(key)
      ? customSourceById(
          key.substring(AdapterRegistry.customSourcePrefix.length),
        )
      : builtinSourceById(key);

  CustomSourceConfig? builtinOverrideById(String key) {
    final override = _builtinOverrides[key];
    if (override == null || _bundledRuleReplacesOverride(override)) {
      return null;
    }
    return override;
  }

  /// 内置源的只读配置视图。
  /// （override 命中优先于查表，更新/重置只写 _builtinOverrides）。
  CustomSourceConfig? builtinSourceById(String key) {
    final override = builtinOverrideById(key);
    if (override != null) return override;

    final cached = _bundledConfigCache[key];
    if (cached != null) return cached;

    final rule = BundledRuleStore.ruleFor(key);
    if (rule == null) return null;
    return _bundledConfigCache[key] = CustomSourceConfig.fromRule(rule);
  }

  Future<bool> saveSource(
    CustomSourceConfig source, {
    required bool replace,
    int? revision,
  }) async {
    final id = source.id;
    final builtin = AdapterRegistry.isBuiltinSource(id);
    final index = _customIndexById[id];
    if (replace != (builtin || index != null)) return false;
    source.validate();
    final existing = builtin ? builtinSourceById(id) : customSourceById(id);
    final enabled = builtin ? isBuiltinEnabled(id) : existing?.enabled;
    final next = source.copyWith(
      enabled: revision == null ? source.enabled : enabled,
      createdAt: existing?.createdAt,
      updatedAt: DateTime.now(),
    );
    if (builtin) {
      _builtinOverrides[id] = next;
    } else if (index == null) {
      _customSources.add(next);
    } else {
      _customSources[index] = next;
    }
    final key = installedVersionKey(id);
    await _commit(
      custom: !builtin,
      overrides: builtin,
      writes: [
        if (builtin && next.enabled != enabled)
          _writeBuiltinEnabled(id, next.enabled),
        if (revision != preferences.getInt(key))
          revision == null
              ? preferences.remove(key)
              : preferences.setInt(key, revision),
      ],
    );
    return true;
  }

  Future<bool> resetBuiltinSource(String key) async {
    if (_builtinOverrides.remove(key) == null) return false;
    await _commit(
      custom: false,
      overrides: true,
      writes: [preferences.remove(installedVersionKey(key))],
    );
    return true;
  }

  Future<bool> deleteCustomSource(String id) async {
    final index = _customIndexById[id];
    if (index == null) return false;
    _customSources.removeAt(index);
    await _commit(writes: [preferences.remove(installedVersionKey(id))]);
    return true;
  }

  Future<bool> reorderCustomSource(int oldIndex, int newIndex) async {
    if (!_move(_customSources, oldIndex, newIndex)) return false;
    await _commit();
    return true;
  }

  Future<void> enableAllSources() async {
    final builtin = _disabledKeys.isNotEmpty;
    if (builtin) {
      _disabledKeys.clear();
      _rebuildBuiltinViews();
    }
    var custom = false;
    for (var i = 0; i < _customSources.length; i++) {
      final source = _customSources[i];
      if (source.enabled) continue;
      _customSources[i] = source.copyWith(enabled: true);
      custom = true;
    }
    if (builtin || custom) {
      await _commit(
        custom: custom,
        writes: [
          if (builtin) preferences.setStringList(_disabledKeysKey, const []),
        ],
      );
    }
  }

  Future<int> importCustomSource(String input) async {
    try {
      final decoded = SourceCodec.decode(input.trim());
      final items = switch (decoded) {
        Map() => <Map>[decoded],
        List() => decoded.whereType<Map>(),
        _ => const <Map>[],
      };
      final now = DateTime.now();
      final revisions = <String>{};
      var custom = false;
      var overrides = false;
      var count = 0;
      for (final item in items) {
        try {
          final source = CustomSourceConfig.fromJson(
            item.cast<String, dynamic>(),
          );
          source.validate();
          if (AdapterRegistry.isBuiltinSource(source.id)) {
            _builtinOverrides[source.id] = source.copyWith(updatedAt: now);
            overrides = true;
          } else {
            final index = _customIndexById[source.id];
            if (index == null) {
              _customIndexById[source.id] = _customSources.length;
              _customSources.add(source);
            } else {
              _customSources[index] = source.copyWith(updatedAt: now);
            }
            custom = true;
          }
          final key = installedVersionKey(source.id);
          if (preferences.containsKey(key)) revisions.add(key);
          count++;
        } catch (e) {
          Log.w('SourceCatalog', '跳过无效规则: $e');
        }
      }
      if (count > 0) {
        await _commit(
          custom: custom,
          overrides: overrides,
          writes: revisions.map(preferences.remove),
        );
      }
      return count;
    } catch (e) {
      Log.w('SourceCatalog', '导入失败: $e');
      return 0;
    }
  }

  Future<void> clearCustomSources() async {
    if (_customSources.isEmpty) return;
    final writes = [
      for (final source in _customSources)
        preferences.remove(installedVersionKey(source.id)),
    ];
    _customSources.clear();
    await _commit(writes: writes);
  }

  static bool _move<T>(List<T> items, int from, int to) {
    if (from == to ||
        from < 0 ||
        from >= items.length ||
        to < 0 ||
        to >= items.length) {
      return false;
    }
    items.insert(to, items.removeAt(from));
    return true;
  }
}
