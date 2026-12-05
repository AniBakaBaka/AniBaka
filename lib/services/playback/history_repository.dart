import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/utils/json_values.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/models/play_history.dart';
import 'package:baka/services/account/bangumi_session.dart';

/// 播放历史同步服务
late HistoryRepository historyRepository;

class HistoryRepository {
  HistoryRepository(this.session, this.bangumi);

  final AccountSession session;
  final BangumiSession bangumi;

  static const _historyKey = 'history';
  static const _resumeKey = 'resume';
  static const _maxHistoryCount = 50;
  static const _minPositionToSaveMs = 10000;

  /// 正片播完即算看完。
  static const _completionThreshold = 0.90;
  static const _platform = 'app';

  final _decoded = Expando<List<HistoryRecord>>();
  Future<void>? _lastClear;

  /// 每次落盘后自增，供首页「继续观看」刷新。
  final ValueNotifier<int> revision = ValueNotifier(0);

  void _logUploadFailure(Object error) =>
      Log.w('History', '上传播放历史失败（本地已保存）', error);

  Object _localKey(Map record) {
    final bgm = toInt(record['bgmId']);
    final number = toInt(record['episodeNumber']);
    if (bgm != null && bgm > 0 && number != null) return (bgm, number);
    final route = historyRoute(record);
    return route == null ? record : (route, toInt(record['index']));
  }

  static bool _sameRoute(Map record, PlaybackRequest request) {
    final route = historyRoute(record);
    return route != null &&
        route == historyRoute(request.metadata, source: request.source);
  }

  List<HistoryRecord> _readList(String key) {
    if (!Hive.isBoxOpen(AppStorage.playHistoryBoxName)) return const [];
    final stored = AppStorage.playHistoryBox.get(key);
    if (stored == null) return const [];
    if (stored is List<HistoryRecord>) return stored;
    // Hive deserializes old rows as Map<dynamic, dynamic>.
    return _decoded[stored] ??= [
      for (final row in stored.whereType<Map>())
        row is HistoryRecord ? row : row.cast<String, dynamic>(),
    ];
  }

  bool _sameAnime(PlaybackRequest request, Map record, int? bgmId) {
    final subject = bgmId ?? toInt(request.metadata['bgmId']);
    final other = toInt(record['bgmId']);
    return subject != null && subject > 0 && other != null && other > 0
        ? subject == other
        : _sameRoute(record, request);
  }

  Map<String, dynamic> _fromRemote(PlayHistory r) {
    final bgmId = r.bgmId;
    final ep = r.episodeId;
    return {
      'id': r.videoId.toString(),
      // Cloud records have no adapter catalog or source identity. A Bangumi
      // subject can be matched again; its video_id is not a reliable post ID.
      'source': bgmId != null && bgmId > 0 ? 'bgm' : 'history',
      'title': r.videoTitle,
      'content': r.videoCover ?? '',
      'index': ep == null ? null : (ep > 0 ? ep - 1 : 0),
      if (bgmId != null && bgmId > 0 && ep != null && ep > 0)
        'episodeNumber': ep,
      'position': r.playProgress * 1000,
      'duration': r.videoDuration * 1000,
      'isFinished':
          r.videoDuration > 0 &&
          r.playProgress / r.videoDuration >= _completionThreshold,
      'watchTime':
          r.updatedAt?.millisecondsSinceEpoch ??
          DateTime.now().millisecondsSinceEpoch,
      'url': 1,
      if (bgmId != null && bgmId > 0) 'bgmId': bgmId,
    };
  }

  PlayHistory? _toRemote(Map local) {
    final bgmId = toInt(local['bgmId']);
    final validBgm = (bgmId != null && bgmId > 0) ? bgmId : null;
    final videoId = validBgm ?? toInt(local['id']);
    if (videoId == null) return null;

    final index = toInt(local['index']);
    final episode = validBgm == null
        ? (index == null ? null : index + 1)
        : toInt(local['episodeNumber']);
    if (validBgm != null && episode == null) return null;
    final cover = resolveCoverImage(local);
    final position = local['position'] as num? ?? 0;
    final duration = local['duration'] as num? ?? 0;

    return PlayHistory(
      videoId: videoId,
      videoTitle: local['title']?.toString() ?? '未知标题',
      videoCover: (cover == null || cover.isEmpty) ? null : cover,
      videoDuration: (duration / 1000).round(),
      playProgress: (position / 1000).round(),
      episodeId: episode,
      episodeTitle: episode != null ? '第$episode集' : null,
      videoType: 2,
      platform: _platform,
      bgmId: validBgm,
    );
  }

  Future<void> _writeHistory(
    List<HistoryRecord> list, {
    bool watchedChanged = true,
    int? bgmId,
  }) async {
    await AppStorage.playHistoryBox.put(_historyKey, list);
    if (watchedChanged) invalidateWatchedCount(bgmId);
    revision.value++;
  }

  List<HistoryRecord> getHistoryList() => _readList(_historyKey);

  ({int episodeIndex, int? episodeNumber, int lineIndex, int watchTime})?
  _findResumeSelection(
    PlaybackRequest request,
    Iterable<Map> records,
    int? bgmId,
  ) {
    for (final record in records) {
      if (!_sameAnime(request, record, bgmId)) continue;
      final episodeIndex = toInt(record['index']);
      if (episodeIndex == null || episodeIndex < 0) continue;
      final sameSource = _sameRoute(record, request);
      final number = toInt(record['episodeNumber']);
      if (!sameSource && number == null) continue;
      final lineIndex = sameSource ? (toInt(record['url']) ?? 1) : 1;
      return (
        episodeIndex: episodeIndex,
        episodeNumber: number,
        lineIndex: lineIndex > 0 ? lineIndex : 1,
        watchTime: toInt(record['watchTime']) ?? 0,
      );
    }
    return null;
  }

  ({int episodeIndex, int? episodeNumber, int lineIndex, int watchTime})?
  getResumeSelection(PlaybackRequest request, {int? bgmId}) {
    final remembered = _findResumeSelection(
      request,
      _readList(_resumeKey),
      bgmId,
    );
    final watched = _findResumeSelection(
      request,
      _readList(_historyKey),
      bgmId,
    );
    return remembered == null ||
            (watched != null && watched.watchTime > remembered.watchTime)
        ? watched
        : remembered;
  }

  Future<void> rememberEpisode({
    required PlaybackRequest request,
    required int episodeIndex,
    required int urlIndex,
    int? episodeNumber,
    int? bgmId,
  }) async {
    if (episodeIndex < 0 || !Hive.isBoxOpen(AppStorage.playHistoryBoxName)) {
      return;
    }
    final record = <String, dynamic>{
      'id': request.metadata['id'],
      'title': request.metadata['title'],
      'bgmId': bgmId ?? request.metadata['bgmId'],
      'source': request.source,
      'index': episodeIndex,
      'episodeNumber': ?episodeNumber,
      'url': urlIndex > 0 ? urlIndex : 1,
      'watchTime': DateTime.now().millisecondsSinceEpoch,
    };

    final list = _readList(_resumeKey);
    final next = <Map<String, dynamic>>[record];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (_sameAnime(request, item, bgmId)) continue;
      next.add(item);
      if (next.length >= _maxHistoryCount) break;
    }
    await AppStorage.playHistoryBox.put(_resumeKey, next);
  }

  Future<void> syncRemoteToLocal() async {
    if (session.token.isEmpty) return;
    final clearing = _lastClear;
    final account = session.generation;
    try {
      if (clearing != null) await clearing;
      if (clearing != _lastClear || account != session.generation) return;
      final response = await AniBakaApi.getPlayHistory(
        pageSize: _maxHistoryCount,
      );
      if (response.isEmpty ||
          clearing != _lastClear ||
          account != session.generation) {
        return;
      }

      final map = <Object, Map<String, dynamic>>{};
      for (final item in getHistoryList()) {
        map.putIfAbsent(_localKey(item), () => item);
      }

      for (final remote in response) {
        final incoming = _fromRemote(remote);
        final key = _localKey(incoming);
        final local = map[key];
        if (local == null) {
          map[key] = incoming;
          continue;
        }
        final remoteTime = remote.updatedAt?.millisecondsSinceEpoch ?? 0;
        if (remoteTime >= (local['watchTime'] as int? ?? 0)) {
          map[key] = {
            ...local,
            ...incoming,
            'id': local['id'],
            'index': local['index'],
            'source': PlaybackRequest.historySource(local),
            'url': local['url'] ?? 1,
          };
        }
      }

      final ordered = map.values.toList()
        ..sort(
          (a, b) => ((b['watchTime'] as int?) ?? 0).compareTo(
            (a['watchTime'] as int?) ?? 0,
          ),
        );
      if (ordered.length > _maxHistoryCount) ordered.length = _maxHistoryCount;
      await _writeHistory(ordered);
    } catch (e) {
      Log.w('History', '同步远程历史失败: $e');
    }
  }

  Future<void> saveHistory({
    required PlaybackRequest request,
    required int episodeIndex,
    required int positionMs,
    required int durationMs,
    required int urlIndex,
    String? cover,
    int? bgmId,
    int? bgmEpisodeSort,
  }) async {
    if (durationMs <= 0 || positionMs < 0) return;

    final record = <String, dynamic>{
      'id': request.metadata['id'],
      'title': request.metadata['title'],
      'content': request.metadata['content'],
      'image': request.metadata['image'],
      'bgmImageUrl': cover ?? request.metadata['bgmImageUrl'],
      'bgmId': bgmId ?? request.metadata['bgmId'],
      'source': request.source,
      'seriesUrl': request.metadata['seriesUrl'],
      'sourceUrl': request.metadata['sourceUrl'],
      'sourceDisplayName': request.metadata['sourceDisplayName'],
      'tag': request.metadata['tag'],
      'score': request.metadata['score'],
      'nsfw': ContentFilter.isNsfw(request.metadata),
      'info': request.metadata['info'],
      'index': episodeIndex,
      'episodeNumber': ?bgmEpisodeSort,
      'position': positionMs,
      'duration': durationMs,
      'watchTime': DateTime.now().millisecondsSinceEpoch,
      'url': urlIndex,
      'isFinished': positionMs / durationMs >= _completionThreshold,
    };

    final key = _localKey(record);
    final list = _readList(_historyKey);
    bool matches(Map item) =>
        _localKey(item) == key ||
        (item['episodeNumber'] == null &&
            _sameRoute(item, request) &&
            _sameAnime(request, item, bgmId) &&
            toInt(item['index']) == episodeIndex);
    if (positionMs <= _minPositionToSaveMs && !list.any(matches)) {
      return;
    }
    final next = <Map<String, dynamic>>[record];
    var wasFinished = false;
    for (final item in list) {
      if (matches(item)) {
        if (item['isFinished'] == true) wasFinished = true;
      } else if (next.length < _maxHistoryCount) {
        next.add(item);
      }
    }
    final subjectId = toInt(record['bgmId']);
    final finished = record['isFinished'] == true;
    await _writeHistory(
      next,
      watchedChanged: finished != wasFinished,
      bgmId: subjectId,
    );

    final remote = session.token.isEmpty ? null : _toRemote(record);
    if (remote != null) {
      unawaited(
        AniBakaApi.savePlayHistory(
          remote,
          notifyOnError: false,
        ).catchError(_logUploadFailure),
      );
    }

    // 认不出集号时不上报。
    final sort = bgmEpisodeSort;
    if (finished &&
        subjectId != null &&
        sort != null &&
        _readProgress(
              _markKey(record['id'].toString(), episodeIndex, subjectId, sort),
            )?['watched'] !=
            false &&
        bangumi.isConnected &&
        bangumi.autoMarkEpisode) {
      unawaited(
        bangumi
            .setEpisodeWatched(
              subjectId: subjectId,
              episodeNumber: sort,
              watched: true,
              automatic: true,
            )
            .then<void>((_) {})
            .catchError((Object error, StackTrace stackTrace) {
              Log.w('History', '更新 Bangumi 集数失败: $error');
            }),
      );
    }
  }

  static String _markKey(String videoId, int index, int? bgmId, int? number) =>
      bgmId != null && bgmId > 0 && number != null
      ? 'bgm_${bgmId}_ep_${number}_watched'
      : '${videoId}_${index}_watched';

  static bool _completed(Map item) {
    final position = toInt(item['positionMs']) ?? 0;
    final duration = toInt(item['durationMs']) ?? 0;
    return duration > 0
        ? position / duration >= _completionThreshold
        : position >= 30000;
  }

  static bool isEpisodeWatched(
    String videoId,
    int index, {
    int? bgmId,
    int? episodeNumber,
  }) {
    if (!Hive.isBoxOpen(AppStorage.videoProgressBoxName)) return false;
    final box = AppStorage.videoProgressBox;
    final flag =
        box.get(_markKey(videoId, index, bgmId, episodeNumber))?['watched'] ??
        box.get(_markKey(videoId, index, null, null))?['watched'];
    if (flag is bool) return flag;
    final route = '${videoId}_$index';
    if (bgmId != null && bgmId > 0) {
      prefetchWatchedCounts([bgmId]);
      final index = _watchedIndex[bgmId]!;
      if (index.numbered.contains(episodeNumber) ||
          index.routes.contains(route)) {
        return true;
      }
    }
    // Old records may predate the source-to-subject mapping.
    final firstLine = box.get('${route}_1');
    return firstLine != null &&
        (firstLine['episodeNumber'] == null ||
            firstLine['episodeNumber'] == episodeNumber) &&
        _completed(firstLine);
  }

  static final _watchedIndex = <int, _WatchedEpisodes>{};
  static int watchedCountForBgm(int bgmId) {
    prefetchWatchedCounts([bgmId]);
    return _watchedIndex[bgmId]?.counted.length ?? 0;
  }

  static void invalidateWatchedCount([int? bgmId]) {
    if (bgmId == null) {
      _watchedIndex.clear();
    } else {
      _watchedIndex.remove(bgmId);
    }
  }

  static void prefetchWatchedCounts(Iterable<int> bgmIds) {
    if (!Hive.isBoxOpen(AppStorage.videoProgressBoxName)) return;
    final missing = {
      for (final id in bgmIds)
        if (id > 0 && !_watchedIndex.containsKey(id)) id: _WatchedEpisodes(),
    };
    if (missing.isEmpty) return;
    final owners = <String, int>{};
    if (Hive.isBoxOpen(AppStorage.playHistoryBoxName)) {
      for (final key in [_historyKey, _resumeKey]) {
        final list = AppStorage.playHistoryBox.get(key);
        if (list == null) continue;
        for (final item in list.whereType<Map>()) {
          final id = toInt(item['bgmId']);
          if (id == null || !missing.containsKey(id)) continue;
          final videoId = item['id']?.toString();
          if (videoId == null) continue;
          owners[videoId] = id;
          final index = toInt(item['index']);
          if (key == _historyKey &&
              index != null &&
              item['isFinished'] == true) {
            missing[id]!.complete(videoId, index, toInt(item['episodeNumber']));
          }
        }
      }
    }
    final box = AppStorage.videoProgressBox;
    final marks = <(_WatchedEpisodes, int, bool)>[];
    for (final key in box.keys.whereType<String>()) {
      final end = key.lastIndexOf('_');
      if (end <= 0) continue;
      final start = key.lastIndexOf('_', end - 1);
      if (start < 0) continue;
      final index = int.tryParse(key.substring(start + 1, end));
      if (index == null) continue;
      final videoId = key.substring(0, start);
      final item = box.get(key);
      if (item == null) continue;
      final state = missing[toInt(item['bgmId']) ?? owners[videoId]];
      if (state == null) continue;
      final number = toInt(item['episodeNumber']);
      final flag = item['watched'];
      if (flag is bool) {
        marks.add((state, number ?? index + 1, flag));
      } else if (_completed(item)) {
        state.complete(videoId, index, number);
      }
    }
    for (final (state, number, watched) in marks) {
      state.mark(number, watched);
    }
    _watchedIndex.addAll(missing);
  }

  Future<void> setEpisodeWatched(
    String videoId,
    int index,
    bool watched, {
    int? bgmId,
    int? episodeNumber,
  }) async {
    await AppStorage.videoProgressBox.put(
      _markKey(videoId, index, bgmId, episodeNumber),
      {'watched': watched, 'bgmId': ?bgmId, 'episodeNumber': ?episodeNumber},
    );
    _watchedIndex[bgmId]?.mark(episodeNumber ?? index + 1, watched);
    revision.value++;
  }

  static Map? _readProgress(String key) =>
      Hive.isBoxOpen(AppStorage.videoProgressBoxName)
      ? AppStorage.videoProgressBox.get(key)
      : null;

  /// Use the latest record for this episode, including history from another
  /// matched source or a synced device. A newer rewind must win over old progress.
  Duration getResumePosition({
    required String videoKey,
    required PlaybackRequest request,
    required int? episodeNumber,
    int? bgmId,
  }) {
    var progress = _readProgress(videoKey);
    if ((progress?['episodeNumber'] != null &&
            progress?['episodeNumber'] != episodeNumber) ||
        (bgmId != null &&
            progress?['bgmId'] != null &&
            progress?['bgmId'] != bgmId)) {
      progress = null;
    }
    var position = toInt(progress?['positionMs']) ?? 0;
    var duration = toInt(progress?['durationMs']) ?? 0;
    var updated = toInt(progress?['updateTime']) ?? 0;
    if (request.source != '_local') {
      for (final record in getHistoryList()) {
        if (!_sameAnime(request, record, bgmId)) continue;
        final number = toInt(record['episodeNumber']);
        final sameEpisode = number != null
            ? number == episodeNumber &&
                  (_sameRoute(record, request) ||
                      (bgmId != null && bgmId == toInt(record['bgmId'])))
            : _sameRoute(record, request) &&
                  toInt(record['index']) == request.episodeIndex;
        if (!sameEpisode) continue;
        final time = toInt(record['watchTime']) ?? 0;
        if (progress == null || time > updated) {
          position = toInt(record['position']) ?? 0;
          duration = toInt(record['duration']) ?? 0;
          updated = time;
        }
        break;
      }
    }
    if (position <= 0 || (duration > 0 && position >= duration)) {
      return Duration.zero;
    }
    return Duration(milliseconds: position);
  }

  Future<void> saveProgress(
    String key,
    Duration position, {
    Duration? duration,
    int? bgmId,
    int? episodeNumber,
  }) => AppStorage.videoProgressBox.put(key, {
    'bgmId': ?bgmId,
    'episodeNumber': ?episodeNumber,
    'positionMs': position.inMilliseconds,
    if (duration != null) 'durationMs': duration.inMilliseconds,
    'updateTime': DateTime.now().millisecondsSinceEpoch,
  });

  Future<void> clearHistory() {
    final clear = Future.wait<void>([
      if (session.token.isNotEmpty) AniBakaApi.clearPlayHistory(),
      _writeHistory(const []),
      AppStorage.playHistoryBox.put(_resumeKey, const []),
    ]);
    _lastClear = clear.then<void>(
      (_) {},
      onError: (Object error) => Log.w('History', '清空历史失败', error),
    );
    return clear;
  }
}

class _WatchedEpisodes {
  final counted = <int>{};
  final numbered = <int>{};
  final routes = <String>{};

  void complete(String videoId, int index, int? number) {
    if (number != null) {
      numbered.add(number);
    } else {
      routes.add('${videoId}_$index');
    }
    counted.add(number ?? index + 1);
  }

  void mark(int number, bool watched) {
    if (watched) {
      counted.add(number);
    } else {
      counted.remove(number);
      numbered.remove(number);
    }
  }
}
