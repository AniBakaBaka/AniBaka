import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:synchronized/synchronized.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_media_resolver.dart';
import 'package:baka/playback/application/playback_progress.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/integrations/dlna_cast_controller.dart';
import 'package:baka/playback/integrations/media_session.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/utils/format_utils.dart';

typedef PlaybackFailure = ({
  String message,
  String title,
  String sourceKey,
  String? seriesId,
  String? episodeId,
});

/// Owns media opens, progress and source recovery for a single player route.
class PlaybackSession extends ChangeNotifier {
  PlaybackSession({
    required this.content,
    required this.controller,
    required this.party,
    required this.onNotice,
    this.mediaSession,
    VideoSourceSearchController? searchController,
  }) : _sourceSearch = searchController;

  final PlaybackContent content;
  final PlaybackController controller;
  final WatchPartyService party;
  final PlaybackAudioHandler? mediaSession;
  final void Function(String, {bool isError}) onNotice;
  late final cast = DlnaCastController(
    content,
    onEpisodeChanged: switchEpisode,
  );
  final danmaku = DanmakuController();
  bool _started = false;
  bool _disposed = false;
  var _failedRoutes = <(String, String)>{};
  StreamSubscription<Duration>? _seekSubscription;

  /// Recovery must not inherit the cancellation context of the failed open.
  final Zone _zone = Zone.current;

  PlaybackProgress? _progress;
  final _pendingSaves = <Future<void>>{};
  Future<void>? _playerReady;
  final _hlsReload = Lock();
  SourceOperation? _operation;
  VideoSourceSearchController? _autoMatch;
  VideoSourceSearchController? _sourceSearch;
  PlaybackFailure? _failure;
  Object? _lastError;
  String? _refreshedMediaKey;

  /// The upstream media URL; a renderer cannot reach local HLS proxies.
  String _castUrl = '';
  int _generation = 0;
  bool _inited = false;
  // A non-null recovery owns this failure. While opening, a manual pick of
  // that same route can join the existing playback attempt.
  ({PlaybackRequest? opening})? _recovery;
  bool _wasPlaying = false;

  PlaybackFailure? get failure => _failure;
  String get castUrl => _castUrl;
  bool get hasNextEpisode => content.nextEpisodeIndex() != null;
  bool get hasOpenedMedia => _inited;
  bool get isMatching => _autoMatch != null;
  bool get hidden => contentFilter.value && content.isNsfw;
  VideoSourceSearchController get manualSearch =>
      _sourceSearch ??= VideoSourceSearchController(
        repository: content.sources,
        seedData: content.detailData,
      );
  bool _isStale(int id) => _disposed || id != _generation;

  void _refresh() {
    if (!_disposed) notifyListeners();
  }

  void start({required bool autoMatch}) {
    if (_disposed || _started) return;
    _started = true;
    contentFilter.addListener(_onContentFilterChanged);
    controller.mediaInfo.value = content.currentMediaInfo;
    controller.core.addListener(_onCoreChanged);
    controller.onHlsAdFilterChanged = _reloadHlsFilter;
    if (!hidden) unawaited(_loadBgmMeta());
    if (!content.isLocalSource && (autoMatch || content.needsSourceMatch)) {
      _startAutoMatch();
    } else {
      unawaited(_loadInitialData());
    }
  }

  void handleLifecycleState(AppLifecycleState state) {
    controller.handleAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) unawaited(_save(_progress));
  }

  Future<void>? _closing;

  @override
  Future<void> dispose() {
    if (_closing case final closing?) return closing;
    _disposed = true;
    contentFilter.removeListener(_onContentFilterChanged);
    _operation?.cancel();
    controller.onHlsAdFilterChanged = null;
    controller.core.removeListener(_onCoreChanged);
    controller.onCompleted = null;
    final stopListening = _seekSubscription?.cancel();
    _releaseAutoMatch();
    _sourceSearch?.dispose();
    mediaSession?.detach(controller);
    party.detachPlayer(controller);
    controller.detachDanmaku();
    cast.dispose();
    final closing = _closing = Future.wait<void>([
      ?stopListening,
      ..._pendingSaves,
      _flushProgress(),
      controller.dispose(),
      content.dispose(),
    ]).then((_) {});
    danmaku.dispose();
    super.dispose();
    return closing;
  }

  Future<void> _save(PlaybackProgress? progress, {bool seeked = false}) {
    // OP/ED calibration may pause, seek to the ending, or enter the background.
    // Those preview positions must not replace watch progress or mark it watched.
    if (progress == null ||
        controller.skipSelection.value != null ||
        controller.seekPreview.value != null) {
      return Future<void>.value();
    }
    final saving = progress
        .save(
          controller.timeline.value,
          rememberPosition: controller.preferences.value.rememberLastPosition,
          seeked: seeked,
        )
        .catchError((Object error) {
          Log.w('Player', '保存播放进度失败: $error');
        });
    _pendingSaves.add(saving);
    return saving.whenComplete(() {
      _pendingSaves.remove(saving);
    });
  }

  /// Saves before the media is replaced: stop/open reset the timeline.
  Future<void> _flushProgress() {
    final progress = _progress;
    _progress = null;
    return _save(progress);
  }

  void _onContentFilterChanged() {
    if (hidden) {
      ++_generation;
      _failedRoutes = {};
      _recovery = null;
      _operation?.cancel();
      _releaseAutoMatch();
      unawaited(controller.pause());
    } else if (content.isNsfw && _progress == null) {
      unawaited(_loadBgmMeta());
      unawaited(_loadInitialData());
    }
    _refresh();
  }

  void _onCoreChanged() {
    final core = controller.core.value;
    if (_wasPlaying && !core.playing) unawaited(_save(_progress));
    _wasPlaying = core.playing;
    final error = core.errorMessage;
    if (_progress != null && error != null && _failure == null && !hidden) {
      _scheduleRecovery(error);
    }
  }

  void _startAutoMatch() {
    if (hidden || _autoMatch != null) return;
    _failure = null;
    late final VideoSourceSearchController search;
    search = VideoSourceSearchController(
      repository: content.sources,
      seedData: content.detailData,
      autoMatchMode: true,
      targetEpisodeIndex: content.currPlayIndex,
      onMatchFound: (request) {
        if (identical(_autoMatch, search)) unawaited(_adopt(request));
      },
      onMatchFailed: () {
        if (!identical(_autoMatch, search)) return;
        _releaseAutoMatch();
        // Try an existing local route once, then expose failure. An unresolved
        // cloud record must not restart matching or leave an empty player.
        unawaited(_loadInitialData(allowSourceMatch: false));
      },
    );
    search.targetEpisodeNumber = content.currentEpisodeNumber;
    _autoMatch = search;
    _refresh();
    unawaited(
      search.startSearch().catchError((Object error) {
        if (!identical(_autoMatch, search)) return;
        _releaseAutoMatch();
        _fail(error);
      }),
    );
  }

  void _releaseAutoMatch() {
    final search = _autoMatch;
    _autoMatch = null;
    search?.dispose();
  }

  /// Display metadata only; matching and opening run in parallel.
  Future<void> _loadBgmMeta() async {
    if (content.isLocalSource) return;
    await content.ensureBgmDetail();
    if (_disposed) return;
    if (hidden) {
      _onContentFilterChanged();
      return;
    }
    controller.mediaInfo.value = content.currentMediaInfo;
    _refresh();
    party.publishCurrentMedia();
  }

  Future<void> _loadInitialData({bool allowSourceMatch = true}) async {
    if (hidden) return;
    final id = _generation;
    _operation?.cancel();
    final operation = _operation = SourceOperation();
    var ready = false;
    Object? error;
    try {
      ready = await operation.run(content.prepareInitialPlayback);
    } catch (e) {
      if (operation.isCancelled) return;
      Log.w('Player', '加载初始数据失败: $e');
      error = e;
    }
    if (_isStale(id)) return;
    controller.mediaInfo.value = content.currentMediaInfo;
    _refresh();
    if (ready) {
      await _open(id);
    } else if (allowSourceMatch && !content.isLocalSource) {
      _startAutoMatch();
    } else {
      _fail(error ?? '未找到可播放的线路，请选择播放源后重试');
    }
  }

  /// Reopening a URL reuses the subscriptions for this playback session.
  Future<void> _initPlayer() async {
    controller.attachDanmaku(danmaku);
    danmaku.loadSettings();
    await Future.wait([
      controller.initialize(),
      if (mediaSession case final handler?) handler.init(),
    ]);
    if (_disposed) return;
    controller.onCompleted = playNext;
    _seekSubscription = controller.seekEvents.listen(
      (_) => unawaited(_save(_progress, seeked: true)),
    );
    mediaSession?.attach(
      controller,
      onNextEpisode: playNext,
      onPreviousEpisode: _playPrevious,
    );
  }

  bool get quickMarkGrid => content.history.bangumi.quickMarkGrid;

  /// 手动点格子：先记本地，连着 Bangumi 时再后台同步。
  Future<bool> setEpisodeWatched(int episodeIndex, bool watched) async {
    final subjectId = content.bgmInfo.subjectId;
    final number = content.bgmEpisodeSortAt(episodeIndex);
    await content.history.setEpisodeWatched(
      content.data['id'].toString(),
      episodeIndex,
      watched,
      bgmId: subjectId,
      episodeNumber: number,
    );
    if (_disposed) return true;
    _refresh();
    onNotice(watched ? '已标记为看过' : '已取消看过标记');

    if (subjectId != null && content.history.bangumi.isConnected) {
      unawaited(_syncEpisodeWatchedToBangumi(subjectId, number, watched));
    }
    return true;
  }

  Future<void> _syncEpisodeWatchedToBangumi(
    int subjectId,
    int? number,
    bool watched,
  ) async {
    if (number == null) {
      onNotice('认不出这一集在 Bangumi 上的集号，只记在本地', isError: true);
      return;
    }
    try {
      final ok = await content.history.bangumi.setEpisodeWatched(
        subjectId: subjectId,
        episodeNumber: number,
        watched: watched,
      );
      if (!_disposed && !ok) {
        onNotice('Bangumi 上没有第 $number 集，只记在本地', isError: true);
      }
    } catch (error) {
      if (!_disposed) onNotice('Bangumi 同步失败，已记在本地：$error', isError: true);
    }
  }

  void playNext() {
    final next = content.nextEpisodeIndex();
    if (next != null) unawaited(switchEpisode(next));
  }

  void _playPrevious() {
    final previous = content.previousEpisodeIndex();
    if (previous != null) unawaited(switchEpisode(previous));
  }

  Future<void> _reloadHlsFilter(bool enabled) {
    // Serialize toggles so two proxy manifests never close each other.
    final id = _generation;
    return _hlsReload
        .synchronized(() async {
          if (_isStale(id) ||
              !content.isAdapter ||
              _progress == null ||
              controller.preferences.value.filterHlsAds != enabled) {
            return;
          }
          final position = controller.timeline.value.position;
          final core = controller.core.value;
          // Stop the old manifest before replacing the proxy, so its closed
          // connection is not mistaken for a broken line.
          await _flushProgress();
          if (_isStale(id)) return;
          await controller.stop();
          if (_isStale(id)) return;
          await _open(
            id,
            resumeAt: position,
            autoplay: core.playing,
            filterHlsAds: enabled,
          );
          if (!_isStale(id) && _progress != null) {
            await controller.setRate(core.playbackRate);
          }
        })
        .catchError((Object _) {
          if (!_isStale(id)) {
            onNotice('重新应用去广告失败，请重新打开当前集', isError: true);
          }
        });
  }

  Future<void> _open(
    int id, {
    Duration? resumeAt,
    bool autoplay = true,
    bool? filterHlsAds,
  }) {
    if (hidden || _isStale(id)) return Future<void>.value();
    _operation?.cancel();
    final operation = _operation = SourceOperation();
    return operation
        .run(
          () => _openMedia(
            id,
            resumeAt: resumeAt,
            autoplay: autoplay,
            filterHlsAds: filterHlsAds,
          ),
        )
        .catchError((Object error) {
          if (!operation.isCancelled) throw error;
        });
  }

  Future<void> _openMedia(
    int id, {
    Duration? resumeAt,
    bool autoplay = true,
    bool? filterHlsAds,
  }) async {
    await _flushProgress();
    if (_isStale(id)) return;
    if (_failure != null) {
      _failure = null;
      _refresh();
    }
    _lastError = null;
    _castUrl = '';
    controller.setSkipContext(null);
    int? keepAlive;
    try {
      final media = await resolvePlaybackMedia(
        content,
        filterHlsAds: filterHlsAds,
        onNotice: (message) {
          if (!_isStale(id)) onNotice(message);
        },
      );
      keepAlive = media.keepAlive;
      if (_isStale(id)) return;
      controller.mediaInfo.value = content.currentMediaInfo;
      await (_playerReady ??= _initPlayer());
      if (_isStale(id)) return;
      _castUrl = media.castUrl;
      final bgmId = content.bgmInfo.subjectId;
      final episodeNumber = content.currentBgmEpisodeSort;
      final start =
          resumeAt ??
          (controller.preferences.value.rememberLastPosition
              ? content.history.getResumePosition(
                  videoKey: content.videoKey,
                  request: content.request,
                  episodeNumber: episodeNumber,
                  bgmId: bgmId,
                )
              : Duration.zero);
      final progress = PlaybackProgress(
        history: content.history,
        request: content.request,
        nsfw: content.isNsfw,
        videoKey: content.videoKey,
        start: start,
        bgmId: bgmId,
        cover: content.coverImageUrl,
        bgmEpisodeSort: episodeNumber,
      );
      await controller.open(
        media.url,
        autoplay: autoplay,
        httpHeaders: media.headers,
        start: start > Duration.zero ? start : null,
      );
      if (_isStale(id)) return;
      final error = controller.core.value.errorMessage;
      if (error != null) throw StateError(error);
      _progress = progress;
      // The active media now owns the keep-alive until replacement or close.
      keepAlive = null;
      final skip = content.buildSkipContext(media.timeline);
      controller.setSkipContext(skip);
      unawaited(_bindSkipEpisode(id, skip));
      if (!content.isLocalSource && content.videoList.isNotEmpty) {
        unawaited(
          content.history
              .rememberEpisode(
                request: content.request,
                bgmId: bgmId,
                episodeNumber: episodeNumber,
              )
              .catchError((Object error) => Log.w('Player', '记录选集失败: $error')),
        );
      }
      if (filterHlsAds == null) {
        unawaited(danmaku.load(content.fetchDanmakuData));
      }
      if (!_inited) {
        _inited = true;
        _refresh();
        party.attachPlayer(
          controller,
          content,
          onEpisodeRequested: switchEpisode,
        );
      }
    } catch (error) {
      if (_isStale(id) || SourceOperation.current?.isCancelled == true) return;
      Log.w('Player', '打开视频失败: $error');
      _lastError = error;
      if (_progress != null) return;
      content.request.prefetched = null;
      _scheduleRecovery(error);
    } finally {
      if (keepAlive != null) content.stopAdapterPlaybackKeepAlive(keepAlive);
    }
  }

  Future<void> _bindSkipEpisode(int id, SkipContext skip) async {
    final subjectId = skip.subjectId;
    if (subjectId == null || skip.bound) return;
    try {
      final episodeId = matchSkipEpisode(
        content.currentEpisodeTitle,
        content.bgmInfo.subjectId == subjectId && content.bgmEpisodes.isNotEmpty
            ? content.bgmEpisodes
            : await getBgmEpisodes(subjectId),
      );
      if (episodeId != null &&
          !_isStale(id) &&
          identical(skip, controller.skipContext)) {
        controller.setSkipContext(skip.bind(subjectId, episodeId));
      }
    } catch (_) {
      /* Local annotations remain available without metadata. */
    }
  }

  void _scheduleRecovery(Object error) {
    if (!_disposed && _recovery == null) {
      _zone.run(() => unawaited(_recover(error)));
    }
  }

  /// Refresh the signed URL once, then try the remaining lines of this
  /// episode, then other matched sources; only then surface the failure.
  Future<void> _recover(Object error) async {
    if (content.isLocalSource) {
      _fail(error);
      return;
    }
    _recovery = (opening: null);
    final tried = _failedRoutes;
    final search = manualSearch;
    bool current() => !_disposed && identical(tried, _failedRoutes);
    Future<bool> maySwitch() async =>
        await search.maySwitchAutomatically && current();
    bool playing() => _progress != null && !controller.core.value.failed;
    try {
      final stayOnSource =
          content.sources.catalog
              .sourceForKey(content.request.source)
              ?.rule
              .stayOnSource ??
          false;
      final refreshKey =
          '${content.request.source}|${content.currentEpisodeId}';
      if (content.isAdapter &&
          _castUrl.isNotEmpty &&
          _refreshedMediaKey != refreshKey) {
        if (!await maySwitch()) return;
        _refreshedMediaKey = refreshKey;
        content.sources
            .adapterFor(content.request.source)
            ?.invalidatePlaybackMedia(content.currentEpisodeId);
        content.request.prefetched = null;
        _recovery = (opening: content.request.copyWith());
        await _open(++_generation);
        if (!current() || playing()) return;
        _recovery = (opening: null);
      }
      // A remembered dead match or prefetch must not be hit again.
      content.request.prefetched = null;
      if (!stayOnSource && content.title.isNotEmpty) {
        await MatchMemoryService.remove(
          bgmId: content.bgmInfo.subjectId,
          title: content.title,
        );
      }

      if (!current()) return;
      tried.add((content.request.source, content.currentEpisodeId));
      search.targetEpisodeNumber = content.currentEpisodeNumber;
      await for (final (next, origin) in search.remainingPlaybackRoutes(
        content.request,
        tried,
        stayOnSource: stayOnSource,
        isCurrent: current,
      )) {
        if (!await maySwitch()) return;
        final sameCatalog =
            identical(next.episodes, content.videoList) &&
            next.source == content.request.source;
        onNotice(
          sameCatalog
              ? '当前线路播放异常，正在切换至线路 ${next.lineIndex}'
              : '当前视频源播放失败，正在切换至：${next.metadata['sourceDisplayName'] ?? next.source}',
        );
        _recovery = (opening: next);
        await _replacePlayback(() {
          if (sameCatalog) {
            content.applySelection((
              episodeIndex: next.episodeIndex!,
              lineIndex: next.lineIndex!,
            ));
          } else {
            content.adoptPlaybackRequest(next);
          }
        }, recovering: true);
        if (!current()) return;
        _recovery = (opening: null);
        if (playing()) {
          if (origin != null) search.rememberMatch(origin);
          return;
        }
      }
      if (!await maySwitch()) return;
      if (!stayOnSource) {
        onNotice('所有可用匹配源均播放失败，请点击源名称手动搜索选择', isError: true);
      }
      _fail(_lastError ?? error);
    } catch (e) {
      if (!await maySwitch()) return;
      Log.w('Player', '自动换源失败: $e');
      _fail(e);
    } finally {
      if (current()) _recovery = null;
    }
  }

  void _fail(Object error) {
    if (_disposed) return;
    final data = content.data;
    _failure = (
      message: error.toString(),
      title: content.title,
      sourceKey: content.request.source,
      seriesId: (data['seriesId'] ?? data['seriesUrl'])?.toString(),
      episodeId: content.currentEpisodeId,
    );
    _refresh();
  }

  void clearFailure() {
    _failure = null;
    _failedRoutes = {};
    _recovery = null;
    _refresh();
  }

  Future<void> reopen() => _open(++_generation);

  /// Every media replacement: save, swap the selection, stop, open, publish.
  Future<void> _replacePlayback(
    VoidCallback apply, {
    bool recovering = false,
    Duration? startAt,
  }) async {
    if (!recovering) {
      _failedRoutes = {};
      _recovery = null;
      _refreshedMediaKey = null;
    }
    _operation?.cancel();
    final id = ++_generation;
    _castUrl = '';
    await _flushProgress();
    if (_isStale(id)) return;
    danmaku.reset();
    apply();
    _refresh();
    await controller.stop();
    if (_isStale(id)) return;
    content.stopAdapterPlaybackKeepAlive();
    await content.torrent.stopStream();
    if (_isStale(id)) return;
    await _open(id, resumeAt: startAt);
    if (!_isStale(id)) party.publishCurrentMedia();
  }

  Future<void> switchEpisode(int episodeIndex, {int? lineIndex}) {
    final selection = content.normalizeSelection(episodeIndex, lineIndex);
    if (selection.episodeIndex == content.currPlayIndex &&
        selection.lineIndex == content.currUrl) {
      return Future<void>.value();
    }
    return _replacePlayback(() => content.applySelection(selection));
  }

  Future<void> changeLine(int line) =>
      switchEpisode(content.currPlayIndex, lineIndex: line);

  Future<void> _adopt(PlaybackRequest request) {
    // A manual choice wins over a still-running history match.
    _releaseAutoMatch();
    return _replacePlayback(() => content.adoptPlaybackRequest(request));
  }

  Future<void> selectSource(PlaybackRequest selection) async {
    if (_disposed) return;
    if (_recovery?.opening?.selectsSameLine(selection) == true) return;
    if (_progress != null &&
        _failure == null &&
        !controller.core.value.failed &&
        content.request.selectsSameLine(selection)) {
      return;
    }
    await _adopt(selection);
  }

  Future<void> seekFromComment(int? part, Duration target) async {
    if (!controller.canControlPlayback) return;
    final index = part == null ? content.currPlayIndex : part - 1;
    if (index < 0 || index >= content.videoList.length) {
      onNotice('无效的集数：$part');
      return;
    }
    final changing = index != content.currPlayIndex;
    final Future<void> jump;
    if (changing) {
      final selection = content.normalizeSelection(index, null);
      jump = _replacePlayback(
        () => content.applySelection(selection),
        startAt: target,
      );
    } else {
      if (_progress == null) return;
      jump = controller.seek(target);
    }
    final generation = _generation;
    await jump;
    if (_isStale(generation) || _progress == null) return;
    onNotice(
      changing
          ? '已跳转到第${index + 1}集 ${target.toTimeString()}'
          : '已跳转到 ${target.toTimeString()}',
    );
  }
}
