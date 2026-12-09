import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/models/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

part 'bangumi_sync.dart';

/// 登录 AniBaka 时使用云端收藏；未登录时使用设备本地收藏。
late CollectionRepository collections;

class CollectionRepository {
  CollectionRepository(this.session, this.bangumi);
  final AccountSession session;
  final BangumiSession bangumi;

  /// 收藏数据变更计数。写入或删除后自增，页面监听它刷新列表与统计。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  void notifyChanged() => revision.value += 1;

  static const _localKey = 'local_anime_collections_v1';

  /// 云端模式拉到的收藏快照：服务器不可达时用它填界面。
  static const _cloudCacheKey = 'anibaka_collections_cache_v1';
  static const _cloudCacheLimit = 2000;
  _CollectionIndex? _cloudCache;
  String? _cloudOwner;
  // 各账号共用设备收藏。关闭并重开 box 时重新从磁盘建立索引。
  static final _localIndexes = Expando<Future<_CollectionIndex>>();
  Future<_CollectionIndex> get _local async {
    await AppStorage.open(AppStorage.collectionsBoxName);
    final box = AppStorage.collectionsBox;
    return _localIndexes[box] ??= _loadLocal(box).onError((
      Object error,
      StackTrace stack,
    ) {
      _localIndexes[box] = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<_CollectionIndex> _loadLocal(Box<Map> box) async {
    final prefs = session.preferences;
    final legacy = prefs.getString(_localKey);
    _CollectionIndex? migrated;
    if (legacy != null) {
      if (!box.containsKey(_localKey)) {
        final rows = (jsonDecode(legacy) as List).cast<Map<String, dynamic>>();
        migrated = _CollectionIndex(
          rows.map(AnimeCollection.fromJson).toList(),
        );
        // 原列表位置就是迁移键。中断后重试同一批，不会重复追加。
        await box.putAll({...rows.asMap(), _localKey: const {}});
      }
      await box.flush();
      if (!await prefs.remove(_localKey)) throw StateError('无法清理已迁移的收藏');
    }
    return migrated ?? _CollectionIndex.fromBox(box);
  }

  (int, int) get _accounts => (session.generation, bangumi.generation);
  final _refreshRequests = RequestCache<(int, int), void>(limit: 1);
  final _syncRequests = RequestCache<(int, int), BangumiSyncReport>(limit: 0);
  final _listRequests =
      RequestCache<
        (int, int, int, int, int?),
        ({List<AnimeCollection> list, int total, int pageSize})
      >(limit: 0);
  final _statsRequests = RequestCache<(int, int), Map<CollectionStatus?, int>>(
    limit: 0,
  );
  final _detailRequests =
      RequestCache<((int, int), int, int?, int?), AnimeCollection?>(limit: 0);

  /// 当前展示的是云端离线快照时置 true；页面据此在顶部提示「离线数据」。
  final ValueNotifier<bool> servingCache = ValueNotifier<bool>(false);

  bool get isLocalMode => session.token.isEmpty;
  bool get isBangumiMode => isLocalMode && bangumi.isConnected;

  Future<AnimeCollection> addOrUpdate(
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    final accounts = _accounts;
    final bgmId = collection.bgmId;
    final postId = collection.postId;
    final local = isLocalMode ? await _local : null;
    var saved = collection;
    if (statusOnly) {
      final existing = local != null
          ? local.match(bgmId, postId)
          : await _readCloudItem(bgmId, postId);
      saved =
          existing?.copyWith(
            status: collection.status,
            bgmId: bgmId,
            postId: postId,
          ) ??
          collection;
    }
    if (accounts != _accounts) throw StateError('账号已变更');
    final Future<void> persist;
    if (local != null) {
      persist = _writeLocal(local, [saved]);
      saved = local.match(bgmId, postId) ?? saved;
    } else {
      saved = await AniBakaApi.saveCollection(saved);
      if (accounts.$1 != session.generation) throw StateError('账号已变更');
      persist = _cacheCloudPage([saved]);
    }
    final id = saved.bgmId;
    if (id != null && id > 0 && accounts == _accounts && bangumi.isConnected) {
      _loadPending();
      final key = _pendingKey;
      _pending[id] = (
        item: saved,
        statusOnly: statusOnly && (_pending[id]?.statusOnly ?? true),
      );
      await Future.wait([persist, _savePending()]);
      if (accounts == _accounts && key == _pendingKey) {
        unawaited(_flushPending(id, justSaved: saved));
      }
    } else {
      await persist;
    }
    notifyChanged();
    return saved;
  }

  static const _pendingSyncKey = 'bangumi_pending_collection_sync_v1';
  final _pendingRequests = RequestCache<((int, int), String, int), bool>(
    limit: 0,
  );
  Set<int>? _refreshEdits;
  String? _pendingOwner;
  Map<int, ({AnimeCollection? item, bool statusOnly})> _pending = {};

  String get _pendingKey => bangumi.scopedKey(_pendingSyncKey);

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

  Future<void> syncPending() async {
    if (!bangumi.isConnected) return;
    _loadPending();
    final key = _pendingKey;
    for (final id in _pending.keys.toList()) {
      if (key != _pendingKey || !await _flushPending(id)) break;
    }
  }

  Future<bool> _flushPending(int id, {AnimeCollection? justSaved}) {
    final accounts = _accounts;
    final owner = _pendingKey;
    bool current() => accounts == _accounts && owner == _pendingKey;
    return _pendingRequests.get((accounts, owner, id), () async {
      while (current()) {
        final pending = _pending[id];
        if (pending == null) break;
        try {
          AnimeCollection? item = pending.item;
          final index = isLocalMode ? await _local : null;
          if (index != null) {
            final local = index.byBgm(id);
            item = local == null ? null : item ?? local;
          } else if (item == null || !identical(item, justSaved)) {
            item = await AniBakaApi.getCollectionByBgmId(id);
          }
          if (!current()) return false;
          if (_pending[id] != pending) continue;
          if (item != null) {
            await bangumi.updateCollection(
              item,
              statusOnly: pending.statusOnly,
            );
            if (!current()) return false;
            if (index != null && _pending[id] == pending) {
              final local = index.byBgm(id);
              if (local != null &&
                  local.bgmSyncOwner != bangumi.account?.username) {
                await _writeLocal(index, [
                  local.copyWith(bgmSyncOwner: bangumi.account?.username),
                ]);
              }
            }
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
    });
  }

  Future<({List<AnimeCollection> list, int total, int pageSize})> getList({
    int page = 1,
    int pageSize = 20,
    int? status,
  }) async {
    if (isLocalMode) {
      servingCache.value = false;
      return (await _localForDisplay()).page(page, pageSize, status);
    }
    final account = session.generation;
    final version = revision.value;
    return _listRequests.get(
      (account, version, page, pageSize, status),
      () async {
        unawaited(syncPending());
        final ({List<AnimeCollection> list, int total, int pageSize}) result;
        try {
          result = await AniBakaApi.getCollections(
            page: page,
            pageSize: pageSize,
            status: status,
          );
        } catch (error) {
          if (account != session.generation || _cloud == null) rethrow;
          Log.w('Collection', '云端收藏读取失败，使用本地缓存', error);
          servingCache.value = true;
          return _cloud!.page(page, pageSize, status);
        }
        if (account != session.generation) throw StateError('账号已变更');
        if (version == revision.value) {
          servingCache.value = false;
          await _cacheCloudPage(
            result.list,
            replace:
                page == 1 &&
                status == null &&
                result.list.length >= result.total,
          );
        }
        return result;
      },
    );
  }

  List<AnimeCollection> get cachedCloudCollections =>
      isLocalMode ? const [] : _cloud?.view ?? const [];

  Future<_CollectionIndex> _localForDisplay({bool force = false}) async {
    final accounts = _accounts;
    final local = await _local;
    if (accounts != _accounts) throw StateError('账号已变更');
    if (!isBangumiMode) return local;
    unawaited(syncPending());
    final refresh = refreshFromBangumi(force: force);
    if (force || local.items.isEmpty) await refresh;
    if (accounts != _accounts) throw StateError('账号已变更');
    return local;
  }

  Future<List<AnimeCollection>> getAll({bool refreshBangumi = true}) async {
    if (isLocalMode) {
      final local = refreshBangumi
          ? await _localForDisplay(force: true)
          : await _local;
      return local.view;
    }
    // Full sync must see the complete AniBaka collection, including deletions.
    final account = session.generation;
    final version = revision.value;
    const pageSize = 50;
    var page = 1;
    var total = 1;
    final result = <AnimeCollection>[];
    while (result.length < total) {
      final response = await AniBakaApi.getCollections(
        page: page,
        pageSize: pageSize,
      );
      if (account != session.generation) throw StateError('账号已变更');
      total = response.total;
      result.addAll(response.list);
      if (response.list.isEmpty && result.length < total) {
        throw StateError('云端收藏列表不完整');
      }
      page++;
    }
    if (version == revision.value) await _cacheCloudPage(result, replace: true);
    return result;
  }

  Future<Map<CollectionStatus?, int>> getStats() async {
    if (!isLocalMode) {
      final generation = session.generation;
      try {
        final stats = await _statsRequests.get((
          generation,
          revision.value,
        ), AniBakaApi.getCollectionStats);
        if (generation != session.generation) throw StateError('账号已变更');
        return stats;
      } catch (_) {
        if (generation != session.generation || _cloud == null) rethrow;
        return _cloud!.stats;
      }
    }
    return (await _localForDisplay()).stats;
  }

  Future<AnimeCollection?> _readCloudItem(int? bgmId, int? postId) {
    final generation = session.generation;
    return _detailRequests.get(
      (_accounts, revision.value, bgmId, postId),
      () async {
        final exact = bgmId == null
            ? null
            : await AniBakaApi.getCollectionByBgmId(bgmId);
        if (generation != session.generation) throw StateError('账号已变更');
        if (exact != null || postId == null) return exact;
        final byPost = await AniBakaApi.getCollectionByPostId(postId);
        if (generation != session.generation) throw StateError('账号已变更');
        return bgmId == null || byPost?.bgmId == null || byPost?.bgmId == bgmId
            ? byPost
            : null;
      },
    );
  }

  Future<AnimeCollection?> find({int? bgmId, int? postId}) async {
    if (bgmId == null && postId == null) return null;
    final accounts = _accounts;
    if (!isLocalMode) {
      try {
        return await _readCloudItem(bgmId, postId);
      } catch (_) {
        if (accounts != _accounts) rethrow;
        final cached = _cloud?.match(bgmId, postId);
        if (cached == null) rethrow;
        return cached;
      }
    }
    final index = await _local;
    if (accounts != _accounts) throw StateError('账号已变更');
    if (bgmId == null || !isBangumiMode || hasPendingSync(bgmId)) {
      return index.match(bgmId, postId);
    }
    final exact = await _detailRequests.get(
      (accounts, revision.value, bgmId, null),
      () async {
        final local = index.byBgm(bgmId);
        final AnimeCollection? remote;
        try {
          remote = await bangumi.getCollection(bgmId);
        } catch (error) {
          if (accounts != _accounts) rethrow;
          Log.w('Collection', '读取 Bangumi 收藏失败，使用本机记录', error);
          return index.byBgm(bgmId);
        }
        if (accounts != _accounts) throw StateError('账号已变更');
        final current = index.byBgm(bgmId);
        if (!identical(local, current) || hasPendingSync(bgmId)) return current;
        if (remote == null) {
          if (local?.bgmSyncOwner == null ||
              local!.bgmSyncOwner != bangumi.account?.username) {
            return local;
          }
          _refreshEdits?.add(bgmId);
          await _writeLocal(
            index,
            const [],
            remove: (item) => item.bgmId == bgmId,
          );
        } else {
          final merged = _mergeRemote(remote, local);
          if (identical(merged, local)) return local;
          await _writeLocal(index, [merged]);
        }
        notifyChanged();
        return index.byBgm(bgmId);
      },
    );
    if (accounts != _accounts) throw StateError('账号已变更');
    return exact ?? index.match(bgmId, postId);
  }

  Future<bool> delete(AnimeCollection collection) async {
    final bgmId = collection.bgmId;
    final id = bgmId ?? collection.postId;
    if (id == null) return false;
    bool matches(AnimeCollection item) => bgmId != null
        ? item.bgmId == id
        : item.bgmId == null && item.postId == id;
    if (isBangumiMode) {
      throw const BangumiSyncException(
        'Bangumi 官方 API 暂不支持取消收藏，请到 Bangumi 页面操作',
      );
    }
    if (isLocalMode) {
      final accounts = _accounts;
      final local = await _local;
      if (accounts != _accounts) throw StateError('账号已变更');
      if (!await _writeLocal(local, const [], remove: matches)) return false;
    } else {
      final account = session.generation;
      final deleted = bgmId != null
          ? await AniBakaApi.deleteCollectionByBgmId(id)
          : await AniBakaApi.deleteCollection(id);
      if (account != session.generation) throw StateError('账号已变更');
      if (!deleted) return false;
      final cached = _cloud;
      if (cached != null &&
          cached.removeWhere(matches) &&
          session.user.value.id > 0) {
        await _persistCloudSnapshot(_cloudOwner!, cached);
      }
    }
    notifyChanged();
    return true;
  }

  Future<void> refreshFromBangumi({bool force = true}) async {
    if (!isBangumiMode) return;
    try {
      await _refreshRequests.get(
        _accounts,
        _fetchAndStoreBangumiCollections,
        refresh: force,
      );
    } catch (error) {
      Log.w('Collection', 'Bangumi 收藏刷新失败，使用本地缓存', error);
    }
  }

  Future<void> _fetchAndStoreBangumiCollections() async {
    final accounts = _accounts;
    _loadPending();
    final edited = _refreshEdits = _pending.keys.toSet();
    try {
      final local = await _local;
      if (accounts != _accounts) throw StateError('账号已变更');
      final remote = await bangumi.getCollections();
      if (accounts != _accounts) throw StateError('账号已变更');
      _refreshEdits = null;
      final owner = bangumi.account!.username;
      bool removed(AnimeCollection item) =>
          item.bgmSyncOwner == owner &&
          item.bgmId != null &&
          !edited.contains(item.bgmId) &&
          !remote.containsKey(item.bgmId);
      Iterable<AnimeCollection> changes() sync* {
        for (final item in remote.values) {
          if (edited.contains(item.bgmId)) continue;
          final previous = local.byBgm(item.bgmId!);
          final merged = _mergeRemote(item, previous);
          if (!identical(merged, previous)) yield merged;
        }
      }

      if (await _writeLocal(local, changes(), remove: removed) &&
          accounts == _accounts) {
        notifyChanged();
      }
    } finally {
      if (identical(_refreshEdits, edited)) _refreshEdits = null;
    }
  }

  Future<void> storeAll(Iterable<AnimeCollection> changes) async {
    final local = await _local;
    await _writeLocal(local, changes);
  }

  Future<bool> _writeLocal(
    _CollectionIndex local,
    Iterable<AnimeCollection> changes, {
    bool Function(AnimeCollection)? remove,
  }) async {
    final box = AppStorage.collectionsBox;
    final length = local.items.length;
    // Hive 按整数键排序。删除产生的空号保留，新收藏追加在末尾。
    late final nextKey = length == 0 ? 0 : (box.keyAt(length - 1) as int) + 1;
    final writes = <int, Map>{};
    final deletes = <int>[];
    try {
      for (final item in changes) {
        final index = local.put(item);
        if (index == null) continue;
        final key = index < length
            ? box.keyAt(index) as int
            : nextKey + index - length;
        final saved = local.items[index];
        writes[key] = saved.toJson(includeLocalFields: true);
        if (saved.bgmId case final id?) _refreshEdits?.add(id);
      }
      if (remove != null) {
        local.removeWhere(
          remove,
          onRemove: (index) => deletes.add(box.keyAt(index) as int),
        );
      }
      if (writes.isEmpty && deletes.isEmpty) return false;
      await Future.wait([
        if (writes.isNotEmpty) box.putAll(writes),
        if (deletes.isNotEmpty) box.deleteAll(deletes),
      ]);
      return true;
    } catch (_) {
      if (box.isOpen) local.reload(box);
      rethrow;
    }
  }

  AnimeCollection _mergeRemote(AnimeCollection remote, AnimeCollection? local) {
    final owner = bangumi.account?.username;
    if (local == null) return remote.copyWith(bgmSyncOwner: owner);
    if (local.bgmSyncOwner == owner &&
        local.status == remote.status &&
        local.rating == remote.rating &&
        local.comment == remote.comment &&
        local.epWatched == remote.epWatched &&
        local.isPrivate == remote.isPrivate &&
        (!remote.nsfw || local.nsfw) &&
        (remote.epTotal == null || remote.epTotal == local.epTotal) &&
        (remote.bgmImage == null || remote.bgmImage == local.bgmImage) &&
        (remote.bgmRating == null || remote.bgmRating == local.bgmRating) &&
        (remote.bgmTitle?.isNotEmpty != true ||
            remote.bgmTitle == local.bgmTitle) &&
        listEquals(remote.tags, local.tags)) {
      return local;
    }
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

  _CollectionIndex? get _cloud {
    final id = session.user.value.id;
    final key = id > 0
        ? '$_cloudCacheKey:$id'
        : 'session:${session.generation}';
    if (_cloudOwner != key) {
      _cloudOwner = key;
      final raw = id > 0 ? session.preferences.getString(key) : null;
      _cloudCache = null;
      if (raw != null) {
        try {
          _cloudCache = _CollectionIndex.read(raw);
        } catch (error) {
          Log.w('Collection', '云端收藏快照读取失败', error);
        }
      }
    }
    return _cloudCache;
  }

  Future<void> _cacheCloudPage(
    List<AnimeCollection> items, {
    bool replace = false,
  }) async {
    var cache = _cloud;
    if (replace) {
      final previous = cache?.items;
      final rows = items.take(_cloudCacheLimit);
      if (previous == null ||
          previous.length != rows.length ||
          !rows.indexed.every((row) => previous[row.$1].sameRecord(row.$2))) {
        cache = _cloudCache = _CollectionIndex(rows.toList());
      }
    } else {
      if (items.isEmpty) return;
      cache ??= _cloudCache = _CollectionIndex([]);
      for (final item in items) {
        if (cache.items.length < _cloudCacheLimit ||
            cache.match(item.bgmId, item.postId) != null) {
          cache.put(item);
        }
      }
    }
    if (session.user.value.id > 0) {
      await _persistCloudSnapshot(_cloudOwner!, cache!);
    }
  }

  Future<void> _persistCloudSnapshot(String key, _CollectionIndex index) async {
    final version = index.version;
    if (index.persistedVersion == version) return;
    final encoded = jsonEncode(
      index.items,
      toEncodable: (item) =>
          (item as AnimeCollection).toJson(includeLocalFields: true),
    );
    if (!await session.preferences.setString(key, encoded)) {
      throw StateError('无法保存收藏');
    }
    if (version == index.version) index.persistedVersion = version;
  }
}

class _CollectionIndex {
  _CollectionIndex(this.items);
  _CollectionIndex.fromBox(Box<Map> box) : items = [] {
    reload(box);
  }
  void reload(Box<Map> box) {
    // Hive 的整数行键排在字符串迁移标记之前。
    final count =
        box.length - (box.containsKey(CollectionRepository._localKey) ? 1 : 0);
    items.clear();
    for (final row in box.values.take(count)) {
      items.add(AnimeCollection.fromJson(row.cast<String, dynamic>()));
    }
    _bgm = _posts = null;
    _byStatus = null;
    _stats = null;
    version++;
  }

  factory _CollectionIndex.read(String raw) => _CollectionIndex(
    (jsonDecode(raw) as List)
        .cast<Map<String, dynamic>>()
        .map(AnimeCollection.fromJson)
        .toList(),
  )..persistedVersion = 0;

  int version = 0;
  int? persistedVersion;
  final List<AnimeCollection> items;
  late final view = UnmodifiableListView(items);
  Map<int, int>? _bgm, _posts;
  Map<int, List<int>>? _byStatus;
  Map<CollectionStatus?, int>? _stats;

  Map<int, int> _index(bool byBgm) {
    final positions = <int, int>{};
    for (var i = items.length - 1; i >= 0; i--) {
      final id = byBgm ? items[i].bgmId : items[i].postId;
      if (id != null && id > 0) positions[id] = i;
    }
    return positions;
  }

  Map<int, int> get bgm => _bgm ??= _index(true);
  Map<int, int> get posts => _posts ??= _index(false);
  AnimeCollection? _at(int? index) => index == null ? null : items[index];
  AnimeCollection? byBgm(int id) => _at(bgm[id]);

  int? _position(int? id, int? postId) {
    if (id != null) {
      final index = bgm[id];
      if (index != null) return index;
    }
    if (postId == null) return null;
    final index = posts[postId];
    return index != null && (id == null || items[index].bgmId == null)
        ? index
        : null;
  }

  AnimeCollection? match(int? bgmId, int? postId) =>
      _at(_position(bgmId, postId));

  int? put(AnimeCollection item) {
    final index = _position(item.bgmId, item.postId) ?? items.length;
    if (index == items.length) {
      items.add(item);
      if (_byStatus case final groups?) {
        (groups[item.status] ??= []).add(index);
      }
      _stats = null;
    } else {
      final old = items[index];
      if (old.status != item.status) {
        _byStatus = null;
        _stats = null;
      }
      if (item.bgmId == null && old.bgmId != null ||
          item.postId == null && old.postId != null) {
        item = item.copyWith(
          bgmId: item.bgmId ?? old.bgmId,
          postId: item.postId ?? old.postId,
        );
      }
      if (old.sameRecord(item)) return null;
      if (old.postId != null && old.postId != item.postId) _posts = null;
      items[index] = item;
    }
    if (item.bgmId case final int id when id > 0) _bgm?[id] = index;
    if (item.postId case final int id when id > 0) {
      final first = _posts?[id];
      if (first == null || index < first) _posts?[id] = index;
    }
    version++;
    return index;
  }

  bool removeWhere(
    bool Function(AnimeCollection) matches, {
    void Function(int)? onRemove,
  }) {
    final first = items.indexWhere(matches);
    if (first < 0) return false;
    onRemove?.call(first);
    var write = first;
    for (var read = first + 1; read < items.length; read++) {
      if (matches(items[read])) {
        onRemove?.call(read);
      } else {
        items[write++] = items[read];
      }
    }
    items.length = write;
    _bgm = _posts = null;
    version++;
    _byStatus = null;
    _stats = null;
    return true;
  }

  ({List<AnimeCollection> list, int total, int pageSize}) page(
    int page,
    int size,
    int? status,
  ) {
    List<int>? positions;
    if (status != null) {
      if (_byStatus == null) {
        final groups = <int, List<int>>{};
        for (var i = 0; i < items.length; i++) {
          (groups[items[i].status] ??= []).add(i);
        }
        _byStatus = groups;
      }
      positions = _byStatus![status] ?? const [];
    }
    if (page < 1) page = 1;
    if (size < 1) size = 20;
    final total = positions?.length ?? items.length;
    final start = ((page - 1) * size).clamp(0, total);
    final end = (start + size).clamp(start, total);
    return (
      list: positions == null
          ? items.sublist(start, end)
          : [for (var i = start; i < end; i++) items[positions[i]]],
      total: total,
      pageSize: size,
    );
  }

  Map<CollectionStatus?, int> get stats {
    if (_stats case final stats?) return stats;
    final counts = <CollectionStatus?, int>{
      null: items.length,
      for (final status in CollectionStatus.values) status: 0,
    };
    if (_byStatus case final groups?) {
      for (final status in CollectionStatus.values) {
        counts[status] = groups[status.value]?.length ?? 0;
      }
    } else {
      for (final item in items) {
        final status = CollectionStatus.fromValue(item.status);
        if (status != null) counts[status] = counts[status]! + 1;
      }
    }
    return _stats = Map.unmodifiable(counts);
  }
}
