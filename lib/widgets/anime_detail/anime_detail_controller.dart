import 'dart:async';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:flutter/widgets.dart';

/// 移动端/桌面端与 TV 番剧详情页共用的数据加载、收藏同步与播放请求构建控制器。
class AnimeDetailController extends ChangeNotifier {
  AnimeDetailController({
    required this.collections,
    required Map data,
    Object? heroTag,
    this.logTag = 'Detail',
  }) : _data = data,
       _heroTag = heroTag {
    _reset(data, heroTag: heroTag);
  }

  final CollectionRepository collections;
  final String logTag;

  Map _data;
  Object? _heroTag;
  int _generation = 0;

  late PlaybackRequest _request;
  Future<PlaybackRequest>? _catalog;
  PlaybackRequest? _loadedCatalog;
  List<BgmEpisode> _bgmEpisodes = const [];
  late BgmInfo _bgmInfo;
  Map<String, dynamic>? _bgmData;
  Map<String, dynamic>? _anibakaData;
  AnimeDetailViewData? _cachedDetail;

  late Future<BgmInfo> _subjectFuture;
  AsyncSnapshot<AnimeCollection?> _collectionSnapshot =
      const AsyncSnapshot.waiting();

  PlaybackRequest get request => _request;
  PlaybackRequest? get catalog => _loadedCatalog;
  List<BgmEpisode> get bgmEpisodes => _bgmEpisodes;
  int? get subjectId => _bgmInfo.subjectId;
  int? get validPostId => AnimeCollection.postIdFrom(_data);
  int get generation => _generation;
  bool get isBangumiCollectionMode => collections.isBangumiMode;

  AsyncSnapshot<AnimeCollection?> get collectionSnapshot => _collectionSnapshot;

  AnimeDetailViewData get detail => _cachedDetail ??= AnimeDetailViewData.from(
    source: _data,
    bgmInfo: _bgmInfo,
    anibaka: _anibakaData,
    bgm: _bgmData,
    heroTag: _heroTag,
  );

  void updateSource(Map data, {Object? heroTag}) {
    if (!identical(_data, data)) {
      _reset(data, heroTag: heroTag);
      notifyListeners();
    } else if (_heroTag != heroTag) {
      _heroTag = heroTag;
      _cachedDetail = null;
      notifyListeners();
    }
  }

  void _reset(Map data, {Object? heroTag}) {
    _generation++;
    _data = data;
    _heroTag = heroTag;
    _request = PlaybackRequest.fromMap(data);
    _catalog = null;
    _loadedCatalog = _request.episodes.isEmpty ? null : _request;
    _bgmEpisodes = const [];
    _bgmInfo = BgmInfo.fromData(data);
    final id = _bgmInfo.subjectId;
    _anibakaData = id == null ? null : AniBakaApi.peekAnimeDetail(id);
    _bgmData =
        (data['bgmDetailData'] as Map<String, dynamic>?) ??
        (id == null ? null : peekBgmSubject(id));
    _cachedDetail = null;
    _collectionSnapshot = const AsyncSnapshot.waiting();
    _subjectFuture = _resolveSubject();
    unawaited(_loadInitialData(_generation));
  }

  void _apply(int generation, VoidCallback update) {
    if (generation != _generation) return;
    update();
    _cachedDetail = null;
    notifyListeners();
  }

  Future<BgmInfo> _resolveSubject() async {
    if (_bgmInfo.subjectId != null) return _bgmInfo;
    try {
      return await resolveBgmSubject(title: _data['title'] as String? ?? '') ??
          _bgmInfo;
    } catch (error) {
      Log.w(logTag, '解析 Bangumi 条目失败: $error');
      return _bgmInfo;
    }
  }

  Future<void> _loadInitialData(int generation) async {
    final resolved = await _subjectFuture;
    if (generation != _generation) return;
    if (resolved != _bgmInfo) {
      _apply(generation, () => _bgmInfo = resolved);
    }

    final bgmId = _bgmInfo.subjectId;
    if (bgmId != null && _anibakaData == null) {
      unawaited(
        AniBakaApi.getAnimeDetail(bgmId).then((data) {
          if (data != null) _apply(generation, () => _anibakaData = data);
        }, onError: (Object e) => Log.w(logTag, '获取 AniBaka 详情失败: $e')),
      );
    }
    if (bgmId != null && _bgmData == null) {
      unawaited(
        getBgmSubject(bgmId).then(
          (data) => _apply(generation, () => _bgmData = data),
          onError: (Object e) => Log.w(logTag, '获取 BGM 条目失败: $e'),
        ),
      );
    }

    await _fetchCollection(generation);
  }

  Future<void> _fetchCollection(int generation) async {
    try {
      final item = await collections.find(
        bgmId: subjectId,
        postId: validPostId,
      );
      if (generation == _generation) {
        _collectionSnapshot = AsyncSnapshot.withData(
          ConnectionState.done,
          item,
        );
        notifyListeners();
      }
    } catch (error) {
      if (generation == _generation) {
        _collectionSnapshot = AsyncSnapshot.withError(
          ConnectionState.done,
          error,
        );
        notifyListeners();
      }
    }
  }

  Future<void> refreshCollection() {
    _collectionSnapshot = _collectionSnapshot.inState(ConnectionState.waiting);
    notifyListeners();
    return _fetchCollection(_generation);
  }

  /// 目录只供展示。Bangumi 分集没有播放线路，不能作为已匹配的源传给播放器。
  Future<PlaybackRequest> loadEpisodes() {
    final generation = _generation;
    return _catalog ??= _loadEpisodes(generation, _request).then((result) {
      if (generation == _generation && _loadedCatalog == null) {
        _loadedCatalog = result;
        notifyListeners();
      }
      return result;
    });
  }

  void retryEpisodes() => _catalog = null;

  Future<PlaybackRequest> _loadEpisodes(
    int generation,
    PlaybackRequest base,
  ) async {
    final id = (await _subjectFuture).subjectId;
    if (id == null || generation != _generation) return base;
    try {
      final rows = await getBgmEpisodes(id);
      if (generation != _generation) return base;
      _bgmEpisodes = rows;
      if (base.episodes.isNotEmpty) return base;
      return base.copyWith(episodes: rows);
    } catch (error) {
      if (base.episodes.isEmpty) rethrow;
      Log.w(logTag, '获取分集资料失败，保留原播放目录: $error');
      return base;
    }
  }

  PlaybackRequest buildPlaybackRequest({
    int? episodeIndex,
    int? episodeNumber,
    bool explicitSelection = false,
  }) => _request.copyWith(
    episodeIndex: episodeIndex,
    metadataUpdates: {
      if (explicitSelection) ...{
        'episodeNumber': episodeNumber,
        'resumeNextEpisode': false,
      },
      'nsfw': detail.nsfw,
      'bgmId': ?subjectId,
      'score': ?_bgmInfo.score,
      'bgmImageUrl': ?_bgmInfo.imageUrl,
      'bgmDetailData': ?_bgmData,
      if (detail.logoUrl.isNotEmpty) 'logoUrl': detail.logoUrl,
    },
  );

  /// 应用收藏状态变更（新增/更新/删除），并统一同步本地状态与提示。
  Future<void> applyCollectionStatus(CollectionStatus? target) async {
    if (_collectionSnapshot.connectionState == ConnectionState.waiting) return;
    final current = _collectionSnapshot.data;
    final generation = _generation;
    _collectionSnapshot = _collectionSnapshot.inState(ConnectionState.waiting);
    notifyListeners();
    var result = current;
    try {
      if (target == null) {
        if (current != null && await collections.delete(current)) {
          if (generation != _generation) return;
          result = null;
          showSnackBar('已取消收藏');
        }
      } else {
        if (validPostId == null && subjectId == null) {
          showSnackBar('缺少条目标识，无法收藏', isError: true);
          return;
        }
        result = await collections.addOrUpdate(
          AnimeCollection(
            postId: validPostId ?? current?.postId,
            bgmId: subjectId,
            status: target.value,
            nsfw: detail.nsfw || (current?.nsfw ?? false),
            postTitle: _data['title'] as String? ?? detail.title,
            postCover: detail.coverUrl,
            bgmImage: _bgmInfo.imageUrl,
            bgmTitle: detail.bgmTitle,
          ),
          statusOnly: true,
        );
        if (generation != _generation) return;
        showSnackBar('已标记为「${target.label}」');
      }
    } catch (error) {
      if (generation == _generation) {
        Log.w(logTag, '更新收藏状态失败: $error');
        showSnackBar('操作失败: $error', isError: true);
      }
    } finally {
      if (generation == _generation) {
        _collectionSnapshot = AsyncSnapshot.withData(
          ConnectionState.done,
          result,
        );
        notifyListeners();
      }
    }
  }

  Future<List<Map<String, dynamic>>> loadCharacters() async {
    final id = (await _subjectFuture).subjectId;
    if (id == null) return const [];
    return getBgmCharacters(id);
  }

  Future<List<BgmStaffMember>> loadStaff() async {
    final id = (await _subjectFuture).subjectId;
    if (id == null) return const [];
    return getBgmStaff(id);
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
