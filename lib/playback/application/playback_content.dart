import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as paths;
import 'package:synchronized/synchronized.dart';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/playback/data/danmaku_repository.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/danmaku_item.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/services/torrent/torrent_service.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/source/video_url_extractor.dart' show isTorrentLink;
import 'package:baka/utils/json_values.dart';

typedef PreparedPlaybackMedia = ({
  String url,
  Map<String, String>? headers,
  String castUrl,
  String timeline,
  int? keepAlive,
});

/// 播放器业务逻辑服务
///
/// 持有当前播放会话、剧集/线路选择和资源解析；持久化由 Repository 持有。
class PlaybackContent {
  PlaybackContent({
    required PlaybackRequest request,
    required this.sources,
    required this.collections,
    required this.history,
    DanmakuRepository? danmaku,
    int? posIndex,
  }) : danmaku = danmaku ?? DanmakuRepository(),
       _request = request.copyWith() {
    if (posIndex != null) _request.episodeIndex = posIndex;
    if (!isLocalSource) {
      bgmInfo = BgmInfo.fromData(data);
      bgmDetailData = data['bgmDetailData'] as Map<String, dynamic>?;
      final remembered = history.getResumeSelection(
        this.request,
        bgmId: bgmInfo.subjectId,
      );
      if (posIndex == null) {
        _resumeNumber =
            toInt(data['episodeNumber']) ??
            (request.episodeIndex == null ? remembered?.episodeNumber : null);
        _advanceOnResume = data['resumeNextEpisode'] == true;
      }
      _request.episodeIndex = _request.episodeIndex ?? remembered?.episodeIndex;
      _request.lineIndex = request.lineIndex ?? remembered?.lineIndex;
    }
    if (videoList.isNotEmpty) _selectFromCatalog();
  }

  final TorrentService torrent = TorrentService();
  PlaybackRequest _request;
  PlaybackRequest get request => _request;
  SourceOperation _lifetime = SourceOperation();
  bool _disposed = false;
  final SourceAdapterService sources;
  final CollectionRepository collections;
  final HistoryRepository history;
  final DanmakuRepository danmaku;
  Map<String, dynamic> get data => request.metadata;

  List<PlaybackEpisode> get videoList => request.episodes;
  int get currPlayIndex => request.selection.episodeIndex;
  int get currUrl => request.selection.lineIndex;
  List<String>? get sourceNames => request.sourceNames;

  int? _resumeNumber;
  bool _advanceOnResume = false;

  int? get currentEpisodeNumber =>
      _resumeNumber ?? episodeNumbering.numberAt(currPlayIndex);

  /// 源分集标题里的集号。
  EpisodeNumbering get episodeNumbering => request.numbering;

  int? nextEpisodeIndex() => episodeNumbering.nextIndex(currPlayIndex);
  int? previousEpisodeIndex() => episodeNumbering.previousIndex(currPlayIndex);

  /// 当前集在 Bangumi 分集列表里的 `sort`，用于单集标记；对不上时为 null。
  int? get currentBgmEpisodeSort => bgmEpisodeSortAt(currPlayIndex);

  /// 指定源下标对应 Bangumi 分集的 `sort`；集号对不上时为 null。
  int? bgmEpisodeSortAt(int index) {
    final number = episodeNumbering.numberAt(index);
    if (number == null) return null;
    if (bgmEpisodes.isEmpty) return number;
    return findBgmEpisode(bgmEpisodes, number) == null ? null : number;
  }

  bool isEpisodeWatched(int index) => history.isEpisodeWatched(
    data['id'].toString(),
    index,
    bgmId: bgmInfo.subjectId,
    episodeNumber: bgmEpisodeSortAt(index),
  );

  /// Bangumi 条目的本篇总集数；未知时为 null。
  int? get bgmEpisodeCount {
    if (bgmEpisodes.isNotEmpty) return bgmEpisodes.length;
    final total = toInt(
      bgmDetailData?['eps'] ?? bgmDetailData?['total_episodes'],
    );
    return total != null && total > 0 ? total : null;
  }

  /// 源下标 → Bangumi 分集条目；集号对不上时返回 null。
  Map<String, dynamic>? bgmEpisodeForSource(int index) =>
      findBgmEpisode(bgmEpisodes, episodeNumbering.numberAt(index));

  bool get isLocalSource => request.source == '_local';
  bool get isAdapter {
    final source = request.source;
    return !isLocalSource && AdapterRegistry.isAdapterSource(source);
  }

  /// Bangumi 条目的 `id` 是 BGM 条目 id，与贴文 id 不在同一命名空间。
  bool get isBgmSubject => request.source.trim() == 'bgm';

  /// A cloud history record identifies the anime, not a source on this device.
  bool get needsSourceMatch =>
      isBgmSubject || request.source.trim() == 'history';

  String? get localFilePath => isLocalSource && videoList.isNotEmpty
      ? currentVideoItem?.lineAt(currUrl)
      : data['localFilePath'] as String?;

  String? get danmakuPath => data['danmakuPath'] as String?;

  BgmInfo bgmInfo = const BgmInfo();
  Map<String, dynamic>? bgmDetailData;
  List<Map<String, dynamic>> bgmEpisodes = const [];
  Future<BgmInfo>? _bgmInfoFuture;
  final _collection = ValueNotifier<AnimeCollection?>(null);
  final _collectionWrites = Lock();
  ValueListenable<AnimeCollection?> get collection => _collection;
  CollectionStatus? get collectionStatus =>
      CollectionStatus.fromValue(_collection.value?.status);

  /// 收藏读取的版本号；写入时自增，用来丢弃过期的读取结果。
  int _collectionRevision = 0;

  SourceAdapter? _activeAdapter;
  int _keepAliveGeneration = 0;

  PlaybackEpisode? get currentVideoItem => request.episodeAt(currPlayIndex);

  String get currentEpisodeTitle {
    if (isLocalSource) {
      final item = currentVideoItem;
      if (item != null && item.title.isNotEmpty) return item.title;

      final localEpisodeTitle = data['episodeTitle']?.toString().trim();
      if (localEpisodeTitle != null && localEpisodeTitle.isNotEmpty) {
        return localEpisodeTitle;
      }

      final path = localFilePath;
      if (path != null && path.isNotEmpty) {
        final uri = Uri.tryParse(path);
        if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
          return uri.pathSegments.lastOrNull ?? '';
        }
        return paths.windows.basename(path);
      }
    }
    return currentVideoItem?.title ?? '';
  }

  ({int? bgmEpisodeId, String title}) get currentEpisodeInfo {
    final ep = bgmEpisodeForSource(currPlayIndex);
    return (
      bgmEpisodeId: ep?['id'] as int?,
      title:
          trimmed(ep?['name_cn']) ??
          trimmed(ep?['name']) ??
          currentEpisodeTitle,
    );
  }

  String get title => request.title;

  bool get isNsfw =>
      ContentFilter.isNsfw(data) || bgmDetailData?['nsfw'] == true;

  /// Matching progress is rendered by the source chips themselves.
  String get sourceName => needsSourceMatch
      ? '选择播放源'
      : trimmed(data['sourceDisplayName']) ?? trimmed(request.source) ?? '播放源';

  String? get lineName => request.lineNameAt(currUrl);

  /// External sources share one comment thread per Bangumi subject.
  int? get commentPostId {
    final id = (isAdapter ? bgmInfo.subjectId : null) ?? toInt(data['id']);
    return id != null && id > 0 ? id : null;
  }

  List<String> get tags {
    final bgmTags = bgmDetailData?['tags'] as List?;
    if (bgmTags != null && bgmTags.isNotEmpty) {
      return [
        for (final tag in bgmTags.take(6)) (tag as Map)['name'] as String,
      ];
    }
    final raw = data['tag']?.toString();
    if (raw == null) return const [];
    final hidden = {
      data['sourceDisplayName']?.toString(),
      request.source,
      sourceName,
    };
    return raw
        .split(' ')
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty && !hidden.contains(tag))
        .take(5)
        .toList(growable: false);
  }

  /// Annotation identity of the open line. The hashed parts must stay stable,
  /// or saved OP/ED segments of existing users stop matching.
  SkipContext buildSkipContext(String timelineKey) {
    final names = sourceNames;
    final Object line = names != null && currUrl <= names.length
        ? names[currUrl - 1]
        : currUrl;
    return SkipContext(
      sourceKey: SkipContext.sourceIdentity([
        request.source,
        request.contentId,
        currentVideoItem?.lineAt(currUrl),
        line,
      ]),
      timelineKey: timelineKey,
      episodeNumber:
          episodeNumbering.numberAt(currPlayIndex)?.toDouble() ??
          skipEpisodeNumber(currentEpisodeTitle) ??
          (currPlayIndex + 1).toDouble(),
      seriesKey: SkipContext.sourceIdentity([
        request.source,
        request.contentId,
        line,
      ]),
      // Display metadata may come from fuzzy title search; only an explicit
      // playback identity (or a saved personal binding) can drive a seek.
      subjectId: BgmInfo.fromData(data).subjectId,
    );
  }

  String? get coverImageUrl => resolveCoverImage(data, bgmInfo: bgmInfo);

  String? _logoUrl;
  String get logoUrl => _logoUrl ?? AnimeDetailViewData.resolveLogoUrl(data);

  ({
    PlaybackRequest request,
    BgmInfo bgmInfo,
    Map<String, dynamic>? bgmDetail,
    String? logo,
  })?
  _detailInputs;
  Map<String, dynamic>? _detailData;

  /// The item as the detail page and source search read it. One map is kept
  /// until the request or its Bangumi metadata changes, so widgets given it
  /// see the same item across rebuilds.
  Map<String, dynamic> get detailData {
    final inputs = (
      request: request,
      bgmInfo: bgmInfo,
      bgmDetail: bgmDetailData,
      logo: _logoUrl,
    );
    if (_detailData != null && _detailInputs == inputs) return _detailData!;
    _detailInputs = inputs;
    final logo = logoUrl;
    return _detailData = Map.unmodifiable({
      ...data,
      'source': request.source,
      'bgmId': ?bgmInfo.subjectId,
      'score': ?bgmInfo.score,
      'bgmImageUrl': ?coverImageUrl,
      'bgmDetailData': ?bgmDetailData,
      if (logo.isNotEmpty) 'logoUrl': logo,
    });
  }

  PlaybackMediaInfo get currentMediaInfo {
    return (
      title: title,
      episode: currentEpisodeInfo.title,
      imageUrl: coverImageUrl ?? '',
      logoUrl: logoUrl,
      episodeNumber: currentEpisodeNumber,
      totalEpisodes: videoList.length,
    );
  }

  String get videoKey => isLocalSource
      ? localFilePath ?? ''
      : "${data['id']}_${currPlayIndex}_$currUrl";

  void _replaceCatalog(
    List<PlaybackEpisode> episodes, {
    List<String>? sourceNames,
    Map<String, dynamic>? metadata,
  }) {
    _resumeNumber ??= episodeNumbering.numberAt(currPlayIndex);
    _request = request.copyWith(
      episodes: episodes,
      sourceNames: sourceNames,
      metadataUpdates: metadata,
    );
    _selectFromCatalog();
  }

  void _selectFromCatalog() {
    var index = currPlayIndex;
    if (videoList.isNotEmpty) {
      final number = _resumeNumber;
      final mapped = number == null
          ? null
          : episodeNumbering.indexOfNumber(number);
      index = mapped ?? index;
      if (_advanceOnResume && (number == null || mapped != null)) {
        index = episodeNumbering.nextIndex(index) ?? index;
      }
      _resumeNumber = null;
      _advanceOnResume = false;
    }
    request.select(index);
  }

  /// A source name alone is not ready to play. Reload its catalog on this
  /// device, then require an actual line for the selected episode.
  Future<bool> prepareCatalog() async {
    if (needsSourceMatch) return false;
    if (currentEpisodeId.trim().isNotEmpty) return true;
    if (isAdapter) {
      await _lifetime.runChild(_prepareAdapter);
    } else if (isLocalSource) {
      if (videoList.isEmpty && localFilePath != null) {
        _request = request.copyWith(
          episodes: [
            PlaybackEpisode(
              title: currentEpisodeTitle,
              lines: [localFilePath!],
            ),
          ],
        );
      }
      request.select(currPlayIndex);
    } else if (request.source.isEmpty || request.source == 'internal') {
      final postId = validPostId;
      if (postId != null) {
        await _lifetime.runChild(() async {
          final token = SourceOperation.current!;
          final response = await getPostDetail(
            postId,
            abortTrigger: token.whenCancelled,
          );
          token.throwIfCancelled();
          final detail = PlaybackRequest.fromMap(response);
          _replaceCatalog(
            detail.episodes,
            sourceNames: detail.sourceNames,
            metadata: detail.metadata,
          );
        });
      }
    }
    return currentEpisodeId.trim().isNotEmpty;
  }

  Future<SourceAdapter> _prepareAdapter() async {
    final current = request;
    await sources.init();
    SourceOperation.check();
    final source = current.source;
    final adapter = sources.adapterFor(source);
    if (adapter == null) throw Exception('不支持的源类型: $source');

    sources.retainPlayback(this, adapter);

    if (currentEpisodeId.trim().isEmpty) {
      final seriesUrl = data['seriesUrl'] ?? data['id'].toString();
      final catalog = await adapter.getPlaybackCatalog(seriesUrl.toString());
      SourceOperation.check();
      if (!identical(current, request)) throw StateError('播放会话已变更');
      if (catalog.isEmpty) throw Exception('无法获取剧集信息');
      _replaceCatalog(catalog.episodes, sourceNames: catalog.sourceNames);
    }
    return adapter;
  }

  String get currentEpisodeId => currentVideoItem?.lineAt(currUrl) ?? '';

  /// Casting uses the upstream URL even when local playback needs an HLS proxy.
  Future<PreparedPlaybackMedia> prepareMedia({
    void Function(String)? onNotice,
    bool? filterHlsAds,
  }) async {
    int? startedKeepAlive;
    try {
      return await _lifetime.runChild<PreparedPlaybackMedia>(() async {
        if (!isAdapter) {
          final local = isLocalSource;
          final url = local
              ? localFilePath
              : await sources.resolveEpisodeUrl(request, currPlayIndex);
          SourceOperation.check();
          if (url == null || url.isEmpty) throw Exception('无法获取视频播放地址');
          return (
            url: url,
            headers: local ? request.httpHeaders : null,
            castUrl: local ? '' : url,
            timeline: 'original',
            keepAlive: null,
          );
        }

        final adapter = await _prepareAdapter();
        SourceOperation.check();
        stopKeepAlive();
        final keepAlive = _keepAliveGeneration;
        void checkCurrent() {
          SourceOperation.check();
          if (keepAlive != _keepAliveGeneration) {
            throw StateError('播放会话已变更');
          }
        }

        final media = await _resolveAdapterMedia(adapter);
        checkCurrent();
        if (media.url.isEmpty) throw Exception('无法获取视频播放地址');
        _activeAdapter = adapter;
        startedKeepAlive = keepAlive;
        await adapter.startPlaybackKeepAlive(media.url);
        checkCurrent();
        var timeline = 'original';
        final playable = await adapter.preparePlaybackMedia(
          media,
          filterHlsAds: filterHlsAds,
          onTimelinePrepared: (key) => timeline = key,
          onHlsAdFilterStatus: onNotice,
        );
        checkCurrent();
        return (
          url: playable.url,
          headers: playable.httpHeaders,
          castUrl: media.url,
          timeline: timeline,
          keepAlive: keepAlive,
        );
      });
    } catch (_) {
      // Cancellation can finish the operation before the adapter returns.
      if (startedKeepAlive != null) {
        stopKeepAlive(startedKeepAlive);
      }
      rethrow;
    }
  }

  Future<PlaybackMedia> _resolveAdapterMedia(SourceAdapter adapter) async {
    final episodeId = currentEpisodeId;
    final media =
        request.cachedMediaAt(currPlayIndex, currUrl) ??
        await adapter.resolveLineMedia(episodeId);
    SourceOperation.check();
    if (!isTorrentLink(media.url)) {
      return media;
    }

    final detach = SourceOperation.current!.onCancel(() {
      unawaited(torrent.stopStream());
    });
    try {
      return (
        url: await torrent.resolvePlaybackUrl(media.url),
        httpHeaders: const <String, String>{},
      );
    } finally {
      detach();
    }
  }

  void stopKeepAlive([int? generation]) {
    if (generation != null && generation != _keepAliveGeneration) {
      return;
    }
    _keepAliveGeneration++;
    _activeAdapter?.stopPlaybackKeepAlive();
    _activeAdapter = null;
  }

  void adopt(PlaybackRequest next) {
    _lifetime.throwIfCancelled();
    _lifetime.cancel();
    _lifetime = SourceOperation();
    stopKeepAlive();
    sources.releasePlayback(this);
    _request = next.copyWith();
    _selectFromCatalog();
  }

  Future<BgmInfo> ensureBgmInfo() {
    if (isLocalSource || bgmInfo.subjectId != null) {
      return Future.value(bgmInfo);
    }
    return _bgmInfoFuture ??= _loadBgmInfo();
  }

  Future<BgmInfo> _loadBgmInfo() async {
    try {
      bgmInfo = await resolveBgmSubject(title: title) ?? bgmInfo;
      return bgmInfo;
    } catch (_) {
      _bgmInfoFuture = null;
      return bgmInfo;
    }
  }

  Future<void> ensureBgmDetail() async {
    if (isLocalSource) return;
    try {
      final subjectId = (await ensureBgmInfo()).subjectId;
      if (subjectId == null) return;
      await Future.wait<void>([
        if (bgmDetailData == null)
          getBgmSubject(subjectId).then((value) => bgmDetailData = value),
        if (bgmEpisodes.isEmpty)
          getBgmEpisodes(subjectId).then((value) => bgmEpisodes = value),
        if (logoUrl.isEmpty)
          AniBakaApi.getAnimeDetail(subjectId).then((value) {
            final logo = AnimeDetailViewData.resolveLogoUrl(value);
            if (logo.isNotEmpty) _logoUrl = logo;
          }),
      ]);
    } catch (e) {
      Log.w('Playback', '获取 BGM 放映信息失败: $e');
    }
  }

  Future<List<DanmakuItem>> loadDanmaku([SourceOperation? cancelToken]) async {
    if (isLocalSource) {
      return danmaku.loadLocal(localFilePath, danmakuPath: danmakuPath);
    }
    final episodeNumber = currentEpisodeNumber;
    if (episodeNumber == null) return const [];
    final token = cancelToken ?? SourceOperation();
    final detach = _lifetime.onCancel(token.cancel);
    final detachOuter = SourceOperation.current?.onCancel(token.cancel);
    try {
      final bgmId = (await ensureBgmInfo()).subjectId;
      token.throwIfCancelled();
      if (bgmId == null) return const [];
      return await danmaku.fetch(
        subjectId: bgmId,
        episodeNumber: episodeNumber,
        title: title,
        abortTrigger: token.whenCancelled,
      );
    } finally {
      detach();
      detachOuter?.call();
    }
  }

  /// 贴文 id 只对本站条目成立，BGM 条目 id 不能写进收藏的 post_id。
  int? get validPostId =>
      AnimeCollection.postIdFrom(data, source: request.source);

  Future<void> refreshCollection() async {
    if (isLocalSource || _disposed) return;
    final revision = ++_collectionRevision;
    final bgmId = (await ensureBgmInfo()).subjectId;
    final postId = validPostId;
    // A refresh opened during a save must read its committed value.
    if (_collectionWrites.locked) await _collectionWrites.synchronized(() {});
    if (_disposed || revision != _collectionRevision) return;
    final current = await collections.find(bgmId: bgmId, postId: postId);
    // An initial read must not overwrite a newer follow/unfollow operation.
    if (!_disposed && revision == _collectionRevision) {
      _collection.value = current;
    }
  }

  Future<void> setCollectionStatus(CollectionStatus? status) =>
      _collectionWrites.synchronized(() async {
        final previous = _collection.value;
        if (_disposed ||
            (status == null ? previous == null : collectionStatus == status)) {
          return;
        }
        ++_collectionRevision;

        final detail = bgmDetailData;
        final optimistic = status == null
            ? null
            : (previous?.copyWith(status: status.value) ??
                  AnimeCollection(
                    postId: validPostId,
                    bgmId: bgmInfo.subjectId,
                    status: status.value,
                    epTotal:
                        bgmEpisodeCount ??
                        (videoList.isEmpty ? null : videoList.length),
                    nsfw: isNsfw,
                    postTitle: title,
                    postCover: coverImageUrl,
                    bgmImage: bgmInfo.imageUrl,
                    bgmTitle:
                        detail?['name_cn']?.toString() ??
                        detail?['name']?.toString() ??
                        title,
                  ));
        _collection.value = optimistic;
        try {
          if (optimistic == null) {
            if (!await collections.delete(previous!)) throw Exception('取消追番失败');
          } else {
            final saved = await collections.addOrUpdate(
              optimistic,
              statusOnly: true,
            );
            if (!_disposed) _collection.value = saved;
          }
        } catch (error) {
          if (!_disposed) _collection.value = previous;
          rethrow;
        }
      });

  Future<void> dispose() {
    if (!_disposed) {
      _disposed = true;
      _collection.dispose();
      _lifetime.cancel();
      stopKeepAlive();
      sources.releasePlayback(this);
    }
    return torrent.dispose();
  }
}
