import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/network_service.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/models/rule_hub.dart';
import 'package:baka/services/source/source_codec.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/source/source_registry.dart';

enum RuleInstallResult { added, updated, failed }

/// Official anx-rulehub/2 repository client and installer.
late RuleRepositoryService ruleRepository;

class RuleRepositoryService extends ChangeNotifier {
  RuleRepositoryService(this.catalog) {
    catalog.addListener(_catalogChanged);
  }
  final SourceCatalog catalog;
  Map<String, List<RuleHubItem>> _indices = const {};
  Map<String, RuleHubItem> _rulesById = const {};
  RuleHubCatalog? _hubCatalog;
  RuleHubCatalog get hubCatalog =>
      _hubCatalog ??= RuleHubCatalog(_rulesById, catalog);
  final Set<String> _offlineSubscriptions = {};
  bool _disposed = false;
  int _fetchGeneration = 0;
  Future<void>? _checking;
  Future<void> _installQueue = Future.value();
  DateTime? _lastCheck;

  int get updateCount => hubCatalog.updates.length;
  bool get hasIndices => _indices.isNotEmpty;
  bool get hasOfflineSubscriptions => _offlineSubscriptions.isNotEmpty;

  void _catalogChanged() {
    if (_disposed) return;
    _hubCatalog = null;
    notifyListeners();
  }

  /// Called after startup and on resume. Never blocks launching the app.
  Future<void> checkForUpdates() {
    if (_disposed) return Future.value();
    if (_checking != null) return _checking!;
    final lastCheck = _lastCheck;
    if (lastCheck != null && DateTime.now().difference(lastCheck) < _cacheTtl) {
      return Future.value();
    }
    return _checking = _checkForUpdates().whenComplete(() => _checking = null);
  }

  Future<void> _checkForUpdates() async {
    try {
      await catalog.init();
      if (_disposed) return;
      if (_indices.isEmpty) {
        _setIndices({
          for (final url in subscriptions) url: ?_loadPersistedIndex(url),
        });
      }
      await fetchAll();
    } catch (error) {
      Log.w('RuleHub', 'Update check failed: $error');
    }
  }

  static const String directSubscription =
      'https://raw.githubusercontent.com/AniBakaBaka/AniBakaRule/main/index.json';
  static const String githubMirrorPrefix = 'https://gh.dpik.top/';
  static const String mirrorSubscription =
      '$githubMirrorPrefix$directSubscription';
  static const String defaultSubscription = mirrorSubscription;
  static const String assetScheme = 'asset://';
  static const _subscriptionsKey = 'rule_hub_subscriptions';
  static const _cacheKeyPrefix = 'rule_hub_cache:';
  static const _cacheTtl = Duration(minutes: 10);

  static const _legacyOfficialSubscriptions = {
    'https://cdn.jsdelivr.net/gh/AniBakaBaka/AniBakaRule@main/index.json',
    directSubscription,
  };

  final Dio _dio = NetworkService.createDio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
      responseType: ResponseType.plain,
      headers: const {'Accept': 'application/json'},
    ),
  );
  final _memoryCache = RequestCache<String, List<RuleHubItem>>(
    limit: 32,
    ttl: _cacheTtl,
  );

  @override
  void dispose() {
    _disposed = true;
    catalog.removeListener(_catalogChanged);
    _dio.close(force: true);
    _memoryCache.clear();
    super.dispose();
  }

  late Set<String> _subscriptions = _readSubscriptions();
  Set<String> get subscriptions => _subscriptions;

  Set<String> _readSubscriptions() {
    final stored = catalog.preferences.getStringList(_subscriptionsKey);
    if (stored == null || stored.isEmpty) return const {defaultSubscription};
    return Set.unmodifiable(stored.map(_subscriptionUrl));
  }

  static String _subscriptionUrl(String url) {
    final trimmed = url.trim();
    return _legacyOfficialSubscriptions.contains(trimmed)
        ? defaultSubscription
        : trimmed;
  }

  Future<bool> addSubscription(String url) async {
    final value = _subscriptionUrl(url);
    if (!_isHttpUrl(value) || subscriptions.contains(value)) return false;
    _subscriptions = UnmodifiableSetView({...subscriptions, value});
    _lastCheck = null;
    final saved = catalog.preferences.setStringList(
      _subscriptionsKey,
      subscriptions.toList(),
    );
    if (!_disposed) notifyListeners();
    await saved;
    return true;
  }

  Future<bool> removeSubscription(String url) async {
    final value = _subscriptionUrl(url);
    if (value == defaultSubscription || !subscriptions.contains(value)) {
      return false;
    }
    _subscriptions = Set.unmodifiable(
      subscriptions.where((url) => url != value),
    );
    if (_subscriptions.isEmpty) _subscriptions = const {defaultSubscription};
    _lastCheck = null;
    _memoryCache.remove(value);
    _offlineSubscriptions.remove(value);
    final saved = catalog.preferences.setStringList(
      _subscriptionsKey,
      subscriptions.toList(),
    );
    _setIndices({..._indices}..remove(value));
    await Future.wait([
      saved,
      catalog.preferences.remove('$_cacheKeyPrefix$value'),
    ]);
    return true;
  }

  Future<void> fetchAll({bool forceRefresh = false}) async {
    final generation = ++_fetchGeneration;
    await catalog.init();
    if (_disposed) return;
    final requested = subscriptions;
    final results = await Future.wait([
      for (final url in requested)
        fetchIndex(
          url,
          forceRefresh: forceRefresh,
        ).then<MapEntry<String, List<RuleHubItem>>?>(
          (items) => MapEntry(url, items),
          onError: (Object error, StackTrace stack) {
            Log.w('RuleHub', 'Failed to fetch $url: $error');
            return null;
          },
        ),
    ]);
    if (!_disposed && generation == _fetchGeneration) {
      if (identical(requested, subscriptions)) _lastCheck = DateTime.now();
      _setIndices({
        for (final index in results)
          if (index != null && subscriptions.contains(index.key))
            index.key: index.value,
      });
    }
  }

  void _setIndices(Map<String, List<RuleHubItem>> indices) {
    _indices = indices;
    final rules = <String, RuleHubItem>{};
    for (final entries in indices.values) {
      for (final item in entries) {
        final previous = rules[item.id];
        if (previous != null) {
          if (item.file.isEmpty && previous.file.isNotEmpty) {
            continue;
          }
          if (item.file.isNotEmpty == previous.file.isNotEmpty &&
              item.version <= previous.version) {
            continue;
          }
        }
        rules[item.id] = item;
      }
    }
    _rulesById = UnmodifiableMapView(rules);
    _catalogChanged();
  }

  Future<List<RuleHubItem>> fetchIndex(
    String url, {
    bool forceRefresh = false,
  }) {
    final local = url.startsWith(assetScheme);
    return _memoryCache.get(url, () async {
      try {
        final body = await _getString(url, forceRefresh: forceRefresh);
        final index = _parseIndex(body, url);
        _offlineSubscriptions.remove(url);
        if (!local && subscriptions.contains(url)) {
          await catalog.preferences.setString('$_cacheKeyPrefix$url', body);
        }
        return index;
      } catch (_) {
        if (subscriptions.contains(url)) _offlineSubscriptions.add(url);
        final persisted = local ? null : _loadPersistedIndex(url);
        if (persisted != null) return persisted;
        rethrow;
      }
    }, refresh: forceRefresh || local);
  }

  Future<CustomSourceConfig> resolveConfig(RuleHubItem item) async {
    final body = await _getString(
      resolveRuleUrl(item.indexUrl, item.file),
      forceRefresh: true,
    );
    final decoded = SourceCodec.decode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Rule file must contain one JSON object');
    }
    final config = CustomSourceConfig.fromJson(decoded);
    if (config.id != item.id) {
      throw FormatException('Rule id ${config.id} does not match ${item.id}');
    }
    return config;
  }

  Future<RuleInstallResult> install(RuleHubItem item) async {
    try {
      final config = await resolveConfig(item);
      await catalog.init();

      // Downloads may overlap, but each config and its revision must finish
      // saving before the next install reads or changes the catalog.
      final pending = _installQueue.then((_) => _installResolved(item, config));
      _installQueue = pending.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {},
      );
      return await pending;
    } catch (error) {
      Log.w('RuleHub', 'Failed to install ${item.name}: $error');
      return RuleInstallResult.failed;
    }
  }

  Future<RuleInstallResult> _installResolved(
    RuleHubItem item,
    CustomSourceConfig config,
  ) async {
    final replace =
        AdapterRegistry.isBuiltinSource(item.id) ||
        catalog.customSourceById(item.id) != null;
    final saved = await catalog.saveSource(
      config,
      replace: replace,
      revision: item.version,
    );
    if (!saved) return RuleInstallResult.failed;
    return replace ? RuleInstallResult.updated : RuleInstallResult.added;
  }

  List<RuleHubItem> _parseIndex(String body, String url) => readRuleHubIndex(
    jsonDecode(body) as Map<String, dynamic>,
    sourceUrl: url,
  );

  List<RuleHubItem>? _loadPersistedIndex(String url) {
    final body = catalog.preferences.getString('$_cacheKeyPrefix$url');
    if (body == null) return null;
    try {
      return _parseIndex(body, url);
    } catch (_) {
      return null;
    }
  }

  Future<String> _getString(String url, {bool forceRefresh = false}) async {
    if (url.startsWith(assetScheme)) {
      return rootBundle.loadString(url.substring(assetScheme.length));
    }
    final options = forceRefresh
        ? Options(
            headers: const {'Cache-Control': 'no-cache', 'Pragma': 'no-cache'},
          )
        : null;
    try {
      return await _downloadString(url, options);
    } catch (_) {
      final direct = _directMirrorTarget(url);
      if (direct == null) rethrow;
      return _downloadString(direct, options);
    }
  }

  Future<String> _downloadString(String url, Options? options) async {
    final response = await _dio.get<String>(url, options: options);
    final body = response.data;
    if (body == null || body.isEmpty) {
      throw const FormatException('Empty rule repository response');
    }
    return body;
  }

  static String resolveRuleUrl(String indexUrl, String relative) {
    if (_isHttpUrl(relative)) return relative;
    if (indexUrl.startsWith(assetScheme)) {
      final slash = indexUrl.lastIndexOf('/');
      return '${indexUrl.substring(0, slash + 1)}$relative';
    }
    final direct = _directMirrorTarget(indexUrl);
    if (direct != null) {
      return '$githubMirrorPrefix${Uri.parse(direct).resolve(relative)}';
    }
    return Uri.parse(indexUrl).resolve(relative).toString();
  }

  static String? _directMirrorTarget(String url) =>
      url.startsWith(githubMirrorPrefix)
      ? url.substring(githubMirrorPrefix.length)
      : null;

  static bool _isHttpUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https');
  }
}

class RuleHubCatalog {
  final Map<String, RuleHubItem> byId;
  final List<RuleHubItem> available;
  final List<RuleHubItem> updates;
  Iterable<RuleHubItem> get installable =>
      available.where((rule) => rule.file.isNotEmpty);

  RuleHubCatalog._(this.byId, this.available, this.updates);

  factory RuleHubCatalog(Map<String, RuleHubItem> byId, SourceCatalog catalog) {
    final available = <RuleHubItem>[];
    final updates = <RuleHubItem>[];
    for (final entry in byId.values) {
      final id = entry.id;
      if (!AdapterRegistry.isBuiltinSource(id) &&
          catalog.customSourceById(id) == null) {
        available.add(entry);
      } else if (entry.file.isNotEmpty &&
          entry.version > catalog.installedVersionFor(id)) {
        updates.add(entry);
      }
    }
    return RuleHubCatalog._(
      byId,
      UnmodifiableListView(available),
      UnmodifiableListView(updates),
    );
  }
}
