import 'dart:async';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/playback/domain/playback_request.dart';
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

  late BgmInfo _bgmInfo;
  Map<String, dynamic>? _bgmData;
  Map<String, dynamic>? _anibakaData;
  AnimeDetailViewData? _cachedDetail;

  late Future<BgmInfo> _subjectFuture;
  AsyncSnapshot<AnimeCollection?> _collectionSnapshot =
      const AsyncSnapshot.waiting();

  Map get data => _data;
  BgmInfo get bgmInfo => _bgmInfo;
  int? get subjectId => _bgmInfo.subjectId;
  int? get validPostId => AnimeCollection.postIdFrom(_data);
  Map<String, dynamic>? get bgmData => _bgmData;
  Map<String, dynamic>? get anibakaData => _anibakaData;
  int get generation => _generation;
  bool get isBangumiCollectionMode => collections.isBangumiMode;

  Future<BgmInfo> get subjectFuture => _subjectFuture;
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
        _collectionSnapshot = AsyncSnapshot.withData(ConnectionState.done, item);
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

  /// 构建附加当前详情元数据（BGM ID、封面、Logo、NSFW）的播放请求。
  PlaybackRequest buildPlaybackRequest({
    PlaybackRequest? base,
    int? episodeIndex,
    int? episodeNumber,
    bool clearResumeNext = false,
    bool includeBgmDetailData = false,
  }) {
    final updates = <String, dynamic>{
      if (clearResumeNext) ...{
        'episodeNumber': episodeNumber,
        'resumeNextEpisode': false,
      },
      'nsfw': detail.nsfw,
      if (subjectId != null) 'bgmId': subjectId,
      if (_bgmInfo.score != null) 'score': _bgmInfo.score,
      if (_bgmInfo.imageUrl != null) 'bgmImageUrl': _bgmInfo.imageUrl,
      if (includeBgmDetailData && _bgmData != null) 'bgmDetailData': _bgmData,
      if (detail.logoUrl.isNotEmpty) 'logoUrl': detail.logoUrl,
    };
    if (base != null) {
      return base.copyWith(
        episodeIndex: episodeIndex,
        metadataUpdates: updates,
      );
    }
    final request = PlaybackRequest.fromMap(_data, metadataUpdates: updates);
    if (episodeIndex != null) request.episodeIndex = episodeIndex;
    return request;
  }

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

  Future<List<Map<String, dynamic>>> loadStaff() async {
    final id = (await _subjectFuture).subjectId;
    if (id == null) return const [];
    return getBgmPersons(id);
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
