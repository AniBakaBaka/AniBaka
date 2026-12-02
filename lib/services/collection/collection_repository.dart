import 'package:baka/api/bangumi_account_api.dart';
import 'dart:async';
import 'dart:convert';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/page.dart';
import 'package:flutter/foundation.dart';

/// 登录 AniBaka 时使用云端收藏；未登录时使用设备本地收藏。
late CollectionRepository collections;

class CollectionRepository {
  CollectionRepository(this.session, this.bangumi);
  final AccountSession session;
  final BangumiSession bangumi;

  /// 收藏数据变更计数。写入或删除后自增，页面监听它刷新列表与统计。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  void _markChanged() => revision.value += 1;

  static const _localKey = 'local_anime_collections_v1';

  /// 云端模式拉到的收藏快照：服务器不可达时用它填界面。
  static const _cloudCacheKey = 'anibaka_collections_cache_v1';
  static const _cloudCacheLimit = 2000;
  List<AnimeCollection>? _cloudCacheMemory;
  String _cloudCacheOwner = '';

  final _bangumiCollectionRequests =
      RequestCache<(int, int), List<AnimeCollection>>(limit: 0);
  final _listRequests =
      RequestCache<
        ({
          int account,
          int bangumi,
          int page,
          int pageSize,
          int? status,
          int? bgmId,
        }),
        PageData<AnimeCollection>
      >(limit: 0);
  final _statsRequests =
      RequestCache<(int account, int bangumi), CollectionStats>(limit: 0);
  final _byBgmIdRequests =
      RequestCache<(int account, int bangumi, int bgmId), AnimeCollection?>(
        limit: 0,
      );
  final _byPostIdRequests =
      RequestCache<(int account, int bangumi, int postId), AnimeCollection?>(
        limit: 0,
      );
  List<AnimeCollection>? _localCache;
  Map<int, int> _localByBgmId = const {};
  Map<int, int> _localByPostId = const {};
  CollectionStats _localStats = const CollectionStats();

  /// 当前展示的是云端离线快照时置 true；页面据此在顶部提示「离线数据」。
  final ValueNotifier<bool> servingCache = ValueNotifier<bool>(false);

  bool get isLocalMode => session.token.isEmpty;
  bool get isBangumiMode => isLocalMode && bangumi.isConnected;

  Future<AnimeCollection> addOrUpdate(
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    final account = session.generation;
    final bgmGeneration = bangumi.generation;
    var next = collection;
    if (statusOnly) {
      final bgmId = collection.bgmId;
      final postId = collection.postId;
      AnimeCollection? existing;
      if (bgmId != null) {
        existing = isLocalMode
            ? _localEntry(bgmId)
            : await AniBakaApi.getCollectionByBgmId(bgmId);
      }
      if (existing == null && postId != null) {
        final byPost = await getByPostId(postId);
        if (bgmId == null || byPost?.bgmId == null || byPost?.bgmId == bgmId) {
          existing = byPost;
        }
      }
      if (account != session.generation) throw StateError('账号已变更');
      next =
          existing?.copyWith(
            status: collection.status,
            bgmId: bgmId,
            postId: postId,
          ) ??
          collection;
    }
    if (!isLocalMode) {
      final saved = await AniBakaApi.saveCollection(next);
      if (account != session.generation) throw StateError('账号已变更');
      if (bangumi.isConnected && bgmGeneration == bangumi.generation) {
        await _mirrorToBangumi(saved, statusOnly: statusOnly);
      }
      unawaited(_cacheCloudPage([saved]));
      _markChanged();
      return saved;
    }
    await storeAll([next]);
    if (next.bgmId case final id?) _localChangedAt[id] = ++_editVersion;
    if (isBangumiMode && bgmGeneration == bangumi.generation) {
      await _mirrorToBangumi(next, statusOnly: statusOnly);
    }
    _markChanged();
    return next;
  }

  /// 导入远端收藏，不回写 Bangumi；分批写入时传 `notify: false`，
  /// 结束后调用 [notifyChanged] 统一通知。
  Future<void> importRemote(
    Iterable<AnimeCollection> items, {
    bool notify = true,
  }) async {
    final list = items.toList();
    if (list.isEmpty) return;
    if (isLocalMode) {
      await storeAll(
        list.map(
          (item) => item.copyWith(bgmSyncOwner: bangumi.account?.username),
        ),
      );
    } else {
      for (final item in list) {
        await AniBakaApi.saveCollection(item);
      }
    }
    if (notify) _markChanged();
  }

  /// 批量写入结束后通知页面刷新。
  void notifyChanged() => _markChanged();

  static const _pendingSyncKey = 'bangumi_pending_collection_sync_v1';
  final _inFlight = <(String, int), Future<bool>>{};
  int _editVersion = 0;
  final _localChangedAt = <int, int>{};
  String? _pendingOwner;
  Map<int, ({AnimeCollection? item, bool statusOnly})> _pending = {};

  String get _pendingKey {
    final owner = bangumi.account?.username ?? '';
    final siteId = session.user.value.id;
    final key = '$_pendingSyncKey:$owner';
    return isLocalMode ? key : '$key:site:$siteId';
  }

  void _loadPending() {
    final key = _pendingKey;
    if (_pendingOwner == key) return;
    _pendingOwner = key;
    _pending = {};
    final prefs = session.preferences;
    final raw = prefs.getString(key);
    try {
      final data = raw == null ? null : jsonDecode(raw);
      if (data is Map) {
        for (final entry in data.entries) {
          final value = entry.value;
          final id = int.tryParse(entry.key.toString());
          if (id == null || value is! Map<String, dynamic>) continue;
          final item = value['status'] == null
              ? null
              : AnimeCollection.fromJson(value);
          _pending[id] = (item: item, statusOnly: value['statusOnly'] == true);
        }
      } else {
        // Older queues stored only IDs. Retry those as status-only updates.
        final legacy = raw == null && isLocalMode
            ? prefs.getString(_pendingSyncKey)
            : null;
        final old = legacy == null ? null : jsonDecode(legacy);
        final ids = data is List
            ? data
            : old is Map && old['owner'] == bangumi.account?.username
            ? old['ids']
            : null;
        if (ids is List) {
          for (final id in ids.whereType<int>()) {
            _pending[id] = (item: null, statusOnly: true);
          }
        }
      }
    } catch (error) {
      Log.w('Collection', '待同步收藏读取失败', error);
    }
  }

  Future<void> _savePending() => session.preferences.setString(
    _pendingKey,
    jsonEncode({
      for (final entry in _pending.entries)
        entry.key.toString(): {
          if (isLocalMode)
            ...?entry.value.item?.toJson(includeLocalFields: true),
          'statusOnly': entry.value.statusOnly,
        },
    }),
  );

  bool hasPendingSync(int bgmId) {
    _loadPending();
    return _pending.containsKey(bgmId);
  }

  Future<void> _mirrorToBangumi(
    AnimeCollection item, {
    required bool statusOnly,
  }) async {
    final id = item.bgmId;
    if (id == null || id <= 0) return;
    _loadPending();
    final key = _pendingKey;
    _pending[id] = (
      item: item,
      statusOnly: statusOnly && (_pending[id]?.statusOnly ?? true),
    );
    await _savePending();
    if (key == _pendingKey) unawaited(_flushPending(id, justSaved: item));
  }

  Future<void> syncPending() async {
    if (!bangumi.isConnected) return;
    _loadPending();
    final key = _pendingKey;
    for (final id in _pending.keys.toList()) {
      if (key != _pendingKey || !await _flushPending(id)) break;
    }
  }

  Future<bool> _flushPending(int id, {AnimeCollection? justSaved}) {
    final key = (_pendingKey, id);
    return _inFlight.putIfAbsent(
      key,
      () => _sendPending(key, justSaved).whenComplete(() {
        _inFlight.remove(key);
      }),
    );
  }

  Future<bool> _sendPending(
    (String, int) key,
    AnimeCollection? justSaved,
  ) async {
    final (owner, id) = key;
    final generation = bangumi.generation;
    final account = session.generation;
    bool current() =>
        bangumi.generation == generation &&
        session.generation == account &&
        owner == _pendingKey;
    while (current()) {
      final pending = _pending[id];
      if (pending == null) break;
      try {
        AnimeCollection? item = pending.item;
        if (isLocalMode) {
          final local = _localEntry(id);
          item = local == null ? null : item ?? local;
        } else if (item == null || !identical(item, justSaved)) {
          item = await AniBakaApi.getCollectionByBgmId(id);
        }
        if (!current()) return false;
        if (_pending[id] != pending) continue;
        if (item != null) {
          await bangumi.updateCollection(item, statusOnly: pending.statusOnly);
          if (!current()) return false;
          if (isLocalMode) await markSynced(id);
        }
      } catch (error) {
        if (!current()) return false;
        if (_pending[id] != pending) continue;
        Log.w('Collection', 'Bangumi 收藏同步失败', error);
        if (error is! BangumiSyncException ||
            (error.statusCode != 400 && error.statusCode != 404)) {
          return false;
        }
      }
      if (!current()) return false;
      if (_pending[id] == pending) {
        _pending.remove(id);
        await _savePending();
      }
    }
    return true;
  }

  Future<void> markSynced(int bgmId) async {
    if (!isLocalMode) return;
    final item = _localEntry(bgmId);
    final owner = bangumi.account?.username;
    if (item != null && owner != null && item.bgmSyncOwner != owner) {
      await storeAll([item.copyWith(bgmSyncOwner: owner)]);
    }
  }

  Future<PageData<AnimeCollection>> getList({
    int page = 1,
    int pageSize = 20,
    int? status,
    int? bgmId,
  }) => _listRequests.get(
    (
      account: session.generation,
      bangumi: bangumi.generation,
      page: page,
      pageSize: pageSize,
      status: status,
      bgmId: bgmId,
    ),
    () =>
        _getList(page: page, pageSize: pageSize, status: status, bgmId: bgmId),
  );

  Future<PageData<AnimeCollection>> _getList({
    required int page,
    required int pageSize,
    required int? status,
    required int? bgmId,
  }) async {
    if (!isLocalMode) {
      final generation = session.generation;
      unawaited(syncPending());
      try {
        final result = await AniBakaApi.getCollections(
          page: page,
          pageSize: pageSize,
          status: status,
          bgmId: bgmId,
        );
        if (generation != session.generation) throw StateError('账号已变更');
        servingCache.value = false;
        if (page == 1 &&
            status == null &&
            bgmId == null &&
            result.list.length >= result.total) {
          await _saveCloudCache(result.list);
        } else {
          await _cacheCloudPage(result.list);
        }
        return result;
      } catch (error) {
        if (generation != session.generation) rethrow;
        final cached = _readCloudCache();
        if (cached.isEmpty) rethrow;
        Log.w('Collection', '云端收藏读取失败，使用本地缓存', error);
        servingCache.value = true;
        return _pageOfCache(
          cached,
          page: page,
          pageSize: pageSize,
          status: status,
          bgmId: bgmId,
        );
      }
    }
    await _refreshLocalForDisplay();
    return _pageOfCache(
      _readLocal(),
      page: page,
      pageSize: pageSize,
      status: status,
      bgmId: bgmId,
    );
  }

  List<AnimeCollection> get cachedCloudCollections =>
      isLocalMode ? const [] : _readCloudCache();

  Future<void> _refreshLocalForDisplay() async {
    if (!isBangumiMode) return;
    unawaited(syncPending());
    final refresh = _refreshBangumiQuietly();
    if (_readLocal().isEmpty) await refresh;
  }

  Future<List<AnimeCollection>> getAll({bool refreshBangumi = true}) async {
    if (isLocalMode) {
      if (refreshBangumi && isBangumiMode) {
        await _refreshLocalForDisplay();
      }
      return _readLocal();
    }
    // Full sync must see the complete AniBaka collection, including deletions.
    const pageSize = 50;
    var page = 1;
    var total = 1;
    final result = <AnimeCollection>[];
    while (result.length < total) {
      final response = await AniBakaApi.getCollections(
        page: page,
        pageSize: pageSize,
      );
      total = response.total;
      result.addAll(response.list);
      if (response.list.isEmpty && result.length < total) {
        throw StateError('云端收藏列表不完整');
      }
      page++;
    }
    return result;
  }

  Future<CollectionStats> getStats() async {
    if (!isLocalMode) {
      final generation = session.generation;
      try {
        return await _statsRequests.get((
          generation,
          bangumi.generation,
        ), AniBakaApi.getCollectionStats);
      } catch (_) {
        if (generation != session.generation) rethrow;
        final cached = _readCloudCache();
        if (cached.isEmpty) rethrow;
        return _statsOfCache(cached);
      }
    }
    await _refreshLocalForDisplay();
    _readLocal();
    return _localStats;
  }

  Future<AnimeCollection?> getByPostId(int postId) {
    if (!isLocalMode) {
      return _byPostIdRequests.get((
        session.generation,
        bangumi.generation,
        postId,
      ), () => AniBakaApi.getCollectionByPostId(postId));
    }
    _readLocal();
    final index = _localByPostId[postId];
    return Future.value(index == null ? null : _localCache![index]);
  }

  Future<AnimeCollection?> getByBgmId(int bgmId, {bool refreshBangumi = true}) {
    if (!isLocalMode || (isBangumiMode && refreshBangumi)) {
      return _byBgmIdRequests.get(
        (session.generation, bangumi.generation, bgmId),
        () => isLocalMode
            ? _getLocalByBgmId(bgmId, refreshBangumi: true)
            : _getCloudByBgmId(bgmId),
      );
    }
    return _getLocalByBgmId(bgmId, refreshBangumi: refreshBangumi);
  }

  Future<AnimeCollection?> _getCloudByBgmId(int bgmId) async {
    final generation = session.generation;
    try {
      return await AniBakaApi.getCollectionByBgmId(bgmId);
    } catch (_) {
      if (generation != session.generation) rethrow;
      for (final item in _readCloudCache()) {
        if (item.bgmId == bgmId) return item;
      }
      rethrow;
    }
  }

  Future<AnimeCollection?> _getLocalByBgmId(
    int bgmId, {
    required bool refreshBangumi,
  }) async {
    final local = _localEntry(bgmId);
    final pendingBefore = hasPendingSync(bgmId);
    final changedBefore = _localChangedAt[bgmId];
    if (refreshBangumi && isBangumiMode) {
      final AnimeCollection? remote;
      try {
        remote = await bangumi
            .getCollection(bgmId)
            .timeout(const Duration(seconds: 6));
      } catch (error) {
        Log.w('Collection', '读取 Bangumi 收藏失败，使用本机记录', error);
        return _localEntry(bgmId);
      }
      if (_localChangedAt[bgmId] != changedBefore ||
          pendingBefore ||
          hasPendingSync(bgmId)) {
        return _localEntry(bgmId);
      }
      if (remote == null) {
        if (local == null) return null;
        if (local.bgmSyncOwner == null ||
            local.bgmSyncOwner != bangumi.account?.username) {
          return local;
        }
        await _deleteLocal((item) => item.bgmId == bgmId);
        return null;
      }
      final merged = _mergeRemote(remote, local);
      await storeAll([merged]);
      return merged;
    }
    return local;
  }

  AnimeCollection? _localEntry(int bgmId) {
    _readLocal();
    final index = _localByBgmId[bgmId];
    return index == null ? null : _localCache![index];
  }

  Future<bool> delete(int postId) async {
    if (!isLocalMode) {
      final deleted = await AniBakaApi.deleteCollection(postId);
      if (deleted) {
        _removeFromCloudCache(postId: postId);
        _markChanged();
      }
      return deleted;
    }
    if (isBangumiMode) {
      throw const BangumiSyncException(
        'Bangumi 官方 API 暂不支持取消收藏，请到 Bangumi 页面操作',
      );
    }
    return _deleteLocal((item) => item.postId == postId);
  }

  Future<bool> deleteByBgmId(int bgmId) async {
    if (!isLocalMode) {
      final deleted = await AniBakaApi.deleteCollectionByBgmId(bgmId);
      if (deleted) {
        _removeFromCloudCache(bgmId: bgmId);
        _markChanged();
      }
      return deleted;
    }
    if (isBangumiMode) {
      throw const BangumiSyncException(
        'Bangumi 官方 API 暂不支持取消收藏，请到 Bangumi 页面操作',
      );
    }
    return _deleteLocal((item) => item.bgmId == bgmId);
  }

  /// 取消收藏后同时从快照里去掉。
  void _removeFromCloudCache({int? postId, int? bgmId}) {
    final cached = _readCloudCache();
    if (cached.isEmpty) return;
    final next = cached
        .where(
          (item) =>
              !(postId != null && item.postId == postId) &&
              !(bgmId != null && item.bgmId == bgmId),
        )
        .toList(growable: false);
    if (next.length == cached.length) return;
    unawaited(_saveCloudCache(next));
  }

  DateTime? _lastBgmRefresh;

  /// 拉取失败时保留本地缓存，20 秒内不重复拉。
  Future<void> _refreshBangumiQuietly({bool force = false}) async {
    final last = _lastBgmRefresh;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 20)) {
      return;
    }
    try {
      await _refreshBangumiCollections();
      _lastBgmRefresh = DateTime.now();
    } catch (error) {
      Log.w('Collection', 'Bangumi 收藏刷新失败，使用本地缓存', error);
    }
  }

  /// 手动刷新：忽略冷却时间，立即向 Bangumi 拉一次。
  Future<void> refreshFromBangumi() async {
    if (!isBangumiMode) return;
    await _refreshBangumiQuietly(force: true);
  }

  Future<List<AnimeCollection>> _refreshBangumiCollections() {
    return _bangumiCollectionRequests.get((
      session.generation,
      bangumi.generation,
    ), _fetchAndStoreBangumiCollections);
  }

  /// 远端列表是唯一权威：合并远端条目，并清掉远端已经删除、且确实同步过的本地条目。
  Future<List<AnimeCollection>> _fetchAndStoreBangumiCollections() async {
    final account = session.generation;
    final bgmGeneration = bangumi.generation;
    final version = _editVersion;
    _loadPending();
    final pendingBefore = _pending.keys.toSet();
    final remote = await bangumi.getCollections();
    bangumi.ensureCurrent(bgmGeneration);
    if (account != session.generation) throw StateError('账号已变更');

    final byId = {
      for (final item in remote)
        if (item.bgmId != null) item.bgmId!: item,
    };
    final result = <AnimeCollection>[];
    for (final local in _readLocal()) {
      final id = local.bgmId;
      final remoteItem = byId.remove(id);
      if (id == null ||
          pendingBefore.contains(id) ||
          hasPendingSync(id) ||
          (_localChangedAt[id] ?? 0) > version) {
        result.add(local);
      } else if (remoteItem != null) {
        result.add(_mergeRemote(remoteItem, local));
      } else if (local.bgmSyncOwner == null ||
          local.bgmSyncOwner != bangumi.account?.username) {
        result.add(local);
      }
    }
    result.addAll(byId.values.map((item) => _mergeRemote(item, null)));
    final before = session.preferences.getString(_localKey);
    await _writeLocal(result);
    if (session.preferences.getString(_localKey) != before) _markChanged();
    return result;
  }

  /// One identity index and one persistence operation for a complete import.
  Future<void> storeAll(Iterable<AnimeCollection> changes) async {
    final items = _readLocal();
    final byBgm = _localByBgmId;
    final byPost = _localByPostId;
    for (final item in changes) {
      var index = item.bgmId == null ? null : byBgm[item.bgmId];
      final postIndex = item.postId == null ? null : byPost[item.postId];
      if (index == null &&
          postIndex != null &&
          (item.bgmId == null || items[postIndex].bgmId == null)) {
        index = postIndex;
      }
      if (index == null) {
        index = items.length;
        items.add(item);
      } else {
        final previous = items[index];
        if (previous.bgmId != item.bgmId) byBgm.remove(previous.bgmId);
        if (previous.postId != item.postId) byPost.remove(previous.postId);
        items[index] = item;
      }
      if (item.bgmId case final id?) byBgm[id] = index;
      if (item.postId case final id?) byPost[id] = index;
    }
    await _writeLocal(items);
  }

  AnimeCollection _mergeRemote(AnimeCollection remote, AnimeCollection? local) {
    final owner = bangumi.account?.username;
    if (local == null) return remote.copyWith(bgmSyncOwner: owner);
    return AnimeCollection(
      postId: local.postId,
      bgmId: remote.bgmId,
      status: remote.status,
      rating: remote.rating,
      comment: remote.comment,
      epTotal: remote.epTotal ?? local.epTotal,
      epWatched: remote.epWatched,
      tags: remote.tags,
      isPrivate: remote.isPrivate,
      nsfw: remote.nsfw || local.nsfw,
      postTitle: local.postTitle,
      postCover: local.postCover,
      bgmRating: remote.bgmRating ?? local.bgmRating,
      bgmImage: remote.bgmImage ?? local.bgmImage,
      bgmTitle: remote.bgmTitle?.isNotEmpty == true
          ? remote.bgmTitle
          : local.bgmTitle,
      bgmSyncOwner: owner,
    );
  }

  Future<bool> _deleteLocal(bool Function(AnimeCollection item) matches) async {
    final items = _readLocal();
    final before = items.length;
    items.removeWhere(matches);
    if (items.length == before) return false;
    await _writeLocal(items);
    _markChanged();
    return true;
  }

  List<AnimeCollection> _readCloudCache() {
    final owner = _cloudCacheStoreKey;
    final cached = _cloudCacheMemory;
    if (cached != null && _cloudCacheOwner == owner) return cached;
    _cloudCacheOwner = owner;
    final raw = session.user.value.id > 0
        ? session.preferences.getString(owner)
        : null;
    if (raw == null || raw.isEmpty) return _cloudCacheMemory = const [];
    try {
      return _cloudCacheMemory = (jsonDecode(raw) as List)
          .cast<Map<String, dynamic>>()
          .map(AnimeCollection.fromJson)
          .toList(growable: false);
    } catch (_) {
      return _cloudCacheMemory = const [];
    }
  }

  /// 快照按账号分开存。
  String get _cloudCacheStoreKey {
    final owner = session.user.value.id;
    return owner > 0
        ? '$_cloudCacheKey:$owner'
        : 'session:${session.generation}';
  }

  /// 云端拉到的单页并进快照，按 bgmId / postId 去重。
  Future<void> _cacheCloudPage(Iterable<AnimeCollection> items) async {
    if (items.isEmpty) return;
    final byKey = <String, AnimeCollection>{
      for (final item in _readCloudCache()) _cloudCacheKeyOf(item): item,
    };
    for (final item in items) {
      byKey[_cloudCacheKeyOf(item)] = item;
    }
    await _saveCloudCache(byKey.values);
  }

  Future<void> _saveCloudCache(Iterable<AnimeCollection> items) async {
    final list = items.take(_cloudCacheLimit).toList(growable: false);
    _cloudCacheOwner = _cloudCacheStoreKey;
    _cloudCacheMemory = list;
    if (session.user.value.id > 0) {
      await session.preferences.setString(
        _cloudCacheOwner,
        jsonEncode(
          list.map((item) => item.toJson(includeLocalFields: true)).toList(),
        ),
      );
    }
  }

  static String _cloudCacheKeyOf(AnimeCollection item) {
    final bgmId = item.bgmId;
    return bgmId != null && bgmId > 0 ? 'b$bgmId' : 'p${item.postId}';
  }

  /// 用快照按状态/条目过滤并分页，口径和本地模式一致。
  PageData<AnimeCollection> _pageOfCache(
    List<AnimeCollection> cached, {
    required int page,
    required int pageSize,
    required int? status,
    required int? bgmId,
  }) {
    final safePage = page < 1 ? 1 : page;
    final safePageSize = pageSize < 1 ? 20 : pageSize;
    final start = (safePage - 1) * safePageSize;
    var total = 0;
    final list = <AnimeCollection>[];
    for (final item in cached) {
      if (status != null && item.status != status) continue;
      if (bgmId != null && item.bgmId != bgmId) continue;
      if (total >= start && list.length < safePageSize) list.add(item);
      total++;
    }
    return (list: list, total: total, page: safePage, pageSize: safePageSize);
  }

  CollectionStats _statsOfCache(List<AnimeCollection> cached) {
    final counts = List<int>.filled(CollectionStatus.values.length, 0);
    for (final item in cached) {
      final status = CollectionStatus.fromValue(item.status);
      if (status != null) counts[status.index]++;
    }
    return CollectionStats(
      wish: counts[CollectionStatus.wish.index],
      collect: counts[CollectionStatus.collect.index],
      doing: counts[CollectionStatus.doing.index],
      onHold: counts[CollectionStatus.onHold.index],
      dropped: counts[CollectionStatus.dropped.index],
      total: cached.length,
    );
  }

  List<AnimeCollection> _readLocal() {
    final cached = _localCache;
    if (cached != null) return cached;
    final raw = session.preferences.getString(_localKey);
    if (raw == null || raw.isEmpty) return _replaceLocal(<AnimeCollection>[]);
    final decoded = jsonDecode(raw) as List<dynamic>;
    return _replaceLocal(
      decoded
          .cast<Map<String, dynamic>>()
          .map(AnimeCollection.fromJson)
          .toList(growable: true),
    );
  }

  Future<void> _writeLocal(List<AnimeCollection> items) {
    _replaceLocal(items);
    final json = StringBuffer('[');
    for (var i = 0; i < items.length; i++) {
      if (i > 0) json.write(',');
      json.write(jsonEncode(items[i].toJson(includeLocalFields: true)));
    }
    json.write(']');
    return session.preferences.setString(_localKey, json.toString());
  }

  List<AnimeCollection> _replaceLocal(List<AnimeCollection> items) {
    final byBgmId = <int, int>{};
    final byPostId = <int, int>{};
    final counts = List<int>.filled(CollectionStatus.values.length, 0);
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      final bgmId = item.bgmId;
      if (bgmId != null) byBgmId.putIfAbsent(bgmId, () => index);
      final postId = item.postId;
      if (postId != null) byPostId.putIfAbsent(postId, () => index);
      final status = CollectionStatus.fromValue(item.status);
      if (status != null) counts[status.index]++;
    }
    _localCache = items;
    _localByBgmId = byBgmId;
    _localByPostId = byPostId;
    _localStats = CollectionStats(
      wish: counts[CollectionStatus.wish.index],
      collect: counts[CollectionStatus.collect.index],
      doing: counts[CollectionStatus.doing.index],
      onHold: counts[CollectionStatus.onHold.index],
      dropped: counts[CollectionStatus.dropped.index],
      total: items.length,
    );
    return items;
  }
}
