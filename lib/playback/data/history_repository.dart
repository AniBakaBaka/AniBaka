import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:synchronized/synchronized.dart';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/utils/json_values.dart';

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

  static bool _finished(int position, int duration) =>
      duration > 0 && position / duration >= 0.9;
  static const _platform = 'app';

  final _decoded = Expando<List<HistoryRecord>>();
  final _remoteWrites = Lock();
  Future<void>? _lastDeletion;

  Future<void> _trackDeletion(Future<void> operation) {
    _lastDeletion = operation.then<void>(
      (_) {},
      onError: (Object error) => Log.w('History', '删除历史失败', error),
    );
    return operation;
  }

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

  Map<String, dynamic> _fromRemote(Map<String, dynamic> row) {
    final bgmId = row['bgm_id'] as int?;
    final ep = row['episode_id'] as int?;
    final progress = row['play_progress'] as int;
    final duration = row['video_duration'] as int;
    final updatedAt = row['updated_at'] as String?;
    return {
      'id': (row['video_id'] as int).toString(),
      // Cloud records have no adapter catalog or source identity. A Bangumi
      // subject can be matched again; its video_id is not a reliable post ID.
      'source': bgmId != null && bgmId > 0 ? 'bgm' : 'history',
      'title': row['video_title'] as String,
      'content': row['video_cover'] as String? ?? '',
      'index': ep == null ? null : (ep > 0 ? ep - 1 : 0),
      if (bgmId != null && bgmId > 0 && ep != null && ep > 0)
        'episodeNumber': ep,
      'position': progress * 1000,
      'duration': duration * 1000,
      'isFinished': _finished(progress, duration),
      'watchTime':
          (updatedAt == null ? DateTime.now() : DateTime.parse(updatedAt))
              .millisecondsSinceEpoch,
      'url': 1,
      if (bgmId != null && bgmId > 0) 'bgmId': bgmId,
    };
  }

  Map<String, dynamic>? _toRemote(Map local) {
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

    return {
      'video_id': videoId,
      'video_title': local['title']?.toString() ?? '未知标题',
      if (cover != null && cover.isNotEmpty) 'video_cover': cover,
      'video_duration': (duration / 1000).round(),
      'play_progress': (position / 1000).round(),
      'episode_id': ?episode,
      if (episode != null) 'episode_title': '第$episode集',
      'video_type': 2,
      'platform': _platform,
      'bgm_id': ?validBgm,
    };
  }

  Future<void> _writeHistory(
    List<HistoryRecord> list, {
    bool watchedChanged = true,
    int? bgmId,
  }) async {
    await AppStorage.playHistoryBox.put(_historyKey, list);
    if (watchedChanged) _invalidateWatchedCount(bgmId);
    revision.value++;
  }

  List<HistoryRecord> getHistoryList() => _readList(_historyKey);

  List<AnimeHistoryGroup> continueWatching({required int limit}) =>
      groupAnimeHistory(
        contentFilter.visibleItems(getHistoryList()),
        latestLimit: limit,
        include: (record) =>
            (toInt(record['index']) ?? -1) >= 0 &&
            (toInt(record['duration']) ?? 0) > 0 &&
            (record['isFinished'] == true ||
                (toInt(record['position']) ?? 0) >= _minPositionToSaveMs),
      );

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
    int? episodeNumber,
    int? bgmId,
  }) async {
    final episodeIndex = request.episodeIndex ?? 0;
    if (episodeIndex < 0 || !Hive.isBoxOpen(AppStorage.playHistoryBoxName)) {
      return;
    }
    final record = <String, dynamic>{
      'id': request.metadata['id'],
      'title': request.metadata['title'],
      'seriesUrl': ?request.metadata['seriesUrl'],
      'bgmId': bgmId ?? request.metadata['bgmId'],
      'source': request.source,
      'index': episodeIndex,
      'episodeNumber': ?episodeNumber,
      'url': request.lineIndex ?? 1,
      'watchTime': DateTime.now().millisecondsSinceEpoch,
    };

    final previous = _readList(
      _resumeKey,
    ).where((item) => !_sameAnime(request, item, bgmId));
    await AppStorage.playHistoryBox.put(_resumeKey, [
      record,
      ...previous.take(_maxHistoryCount - 1),
    ]);
  }

  Future<void> syncRemoteToLocal() async {
    if (session.token.isEmpty) return;
    final clearing = _lastDeletion;
    final account = session.generation;
    try {
      if (clearing != null) await clearing;
      if (clearing != _lastDeletion || account != session.generation) return;
      final response = await AniBakaApi.getPlayHistory(
        pageSize: _maxHistoryCount,
      );
      if (response.isEmpty ||
          clearing != _lastDeletion ||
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
        final remoteTime = remote['updated_at'] == null
            ? 0
            : incoming['watchTime'] as int;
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
    required int positionMs,
    required int durationMs,
    String? cover,
    int? bgmId,
    int? bgmEpisodeSort,
  }) async {
    if (durationMs <= 0 || positionMs < 0) return;
    final episodeIndex = request.episodeIndex ?? 0;
    final finished = _finished(positionMs, durationMs);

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
      'url': request.lineIndex ?? 1,
      'isFinished': finished,
    };

    final key = _localKey(record);
    final list = _readList(_historyKey);
    bool matches(Map item) =>
        _localKey(item) == key ||
        (item['episodeNumber'] == null &&
            _sameRoute(item, request) &&
            _sameAnime(request, item, bgmId) &&
            toInt(item['index']) == episodeIndex);
    var existing = false;
    final next = <Map<String, dynamic>>[record];
    var wasFinished = false;
    for (final item in list) {
      if (matches(item)) {
        existing = true;
        if (item['isFinished'] == true) wasFinished = true;
      } else if (next.length < _maxHistoryCount) {
        next.add(item);
      } else if (item['isFinished'] == true) {
        _invalidateWatchedCount(toInt(item['bgmId']));
      }
    }
    if (!existing && !finished && positionMs <= _minPositionToSaveMs) return;
    final subjectId = toInt(record['bgmId']);
    final saved = _writeHistory(
      next,
      watchedChanged: finished != wasFinished,
      bgmId: subjectId,
    );

    final remote = session.token.isEmpty ? null : _toRemote(record);
    if (remote != null) {
      final account = session.generation;
      unawaited(
        _remoteWrites
            .synchronized<void>(() async {
              await saved;
              if (account == session.generation) {
                await AniBakaApi.savePlayHistory(remote, notifyOnError: false);
              }
            })
            .catchError(_logUploadFailure),
      );
    }
    await saved;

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

  static bool _completed(Map item) =>
      _finished(toInt(item['positionMs']) ?? 0, toInt(item['durationMs']) ?? 0);

  bool isEpisodeWatched(
    String videoId,
    int index, {
    int? bgmId,
    int? episodeNumber,
  }) {
    if (!Hive.isBoxOpen(AppStorage.videoProgressBoxName)) return false;
    final box = AppStorage.videoProgressBox;
    final route = '${videoId}_$index';
    if (bgmId != null && bgmId > 0 && episodeNumber != null) {
      final mark = box.get(_markKey(videoId, index, bgmId, episodeNumber));
      if (mark?['watched'] case final bool watched) return watched;
    }
    final routeMark = box.get('${route}_watched');
    if (routeMark != null &&
        (bgmId == null ||
            routeMark['bgmId'] == null ||
            routeMark['bgmId'] == bgmId)) {
      return routeMark['watched'] as bool;
    }
    if (bgmId != null && bgmId > 0) {
      final watched = _watchedFor(bgmId)!;
      if (watched.episodes[episodeNumber] == true ||
          watched.routes.contains(route)) {
        return true;
      }
    }
    // Old records may predate the source-to-subject mapping.
    final firstLine = box.get('${route}_1');
    return firstLine != null &&
        (bgmId == null ||
            firstLine['bgmId'] == null ||
            firstLine['bgmId'] == bgmId) &&
        (firstLine['episodeNumber'] == null ||
            firstLine['episodeNumber'] == episodeNumber) &&
        _completed(firstLine);
  }

  final _watchedIndex = <int, _WatchedEpisodes>{};
  _WatchedEpisodes? _watchedFor(int bgmId) {
    if (!_watchedIndex.containsKey(bgmId)) prefetchWatchedCounts([bgmId]);
    return _watchedIndex[bgmId];
  }

  int watchedCountForBgm(int bgmId) => _watchedFor(bgmId)?.episodes.length ?? 0;

  void _invalidateWatchedCount([int? bgmId]) {
    if (bgmId == null) {
      _watchedIndex.clear();
    } else {
      _watchedIndex.remove(bgmId);
    }
  }

  void prefetchWatchedCounts(Iterable<int> bgmIds) {
    if (!Hive.isBoxOpen(AppStorage.videoProgressBoxName)) return;
    final missing = {
      for (final id in bgmIds)
        if (id > 0 && !_watchedIndex.containsKey(id)) id: _WatchedEpisodes(),
    };
    if (missing.isEmpty) return;
    // Old progress keys omit the source. Infer their owner only for an unambiguous ID.
    final owners = <String, int>{};
    if (Hive.isBoxOpen(AppStorage.playHistoryBoxName)) {
      for (final key in [_historyKey, _resumeKey]) {
        final list = AppStorage.playHistoryBox.get(key);
        if (list == null) continue;
        for (final item in list.whereType<Map>()) {
          final id = toInt(item['bgmId']);
          if (id == null || id <= 0) continue;
          final videoId = item['id']?.toString();
          if (videoId == null) continue;
          final owner = owners[videoId];
          owners[videoId] = owner == null || owner == id ? id : 0;
          final index = toInt(item['index']);
          if (key == _historyKey &&
              index != null &&
              item['isFinished'] == true) {
            missing[id]?.complete(videoId, index, toInt(item['episodeNumber']));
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
    if (bgmId == null) {
      _watchedIndex.clear();
    } else {
      _watchedIndex[bgmId]?.mark(episodeNumber ?? index + 1, watched);
    }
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
    bgmId ??= toInt(request.metadata['bgmId']);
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
    final updated = toInt(progress?['updateTime']) ?? 0;
    if (request.source != '_local') {
      for (final record in getHistoryList()) {
        if (!_sameAnime(request, record, bgmId)) continue;
        final number = toInt(record['episodeNumber']);
        final sameEpisode = number != null
            ? number == episodeNumber &&
                  (_sameRoute(record, request) ||
                      (bgmId != null && bgmId == toInt(record['bgmId'])))
            : _sameRoute(record, request) &&
                  toInt(record['index']) == (request.episodeIndex ?? 0);
        if (!sameEpisode) continue;
        final time = toInt(record['watchTime']) ?? 0;
        if (progress == null || time > updated) {
          position = toInt(record['position']) ?? 0;
          duration = toInt(record['duration']) ?? 0;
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
    required Duration duration,
    int? bgmId,
    int? episodeNumber,
  }) async {
    final box = AppStorage.videoProgressBox;
    final previous = box.get(key);
    final record = {
      'bgmId': ?bgmId,
      'episodeNumber': ?episodeNumber,
      'positionMs': position.inMilliseconds,
      'durationMs': duration.inMilliseconds,
      'updateTime': DateTime.now().millisecondsSinceEpoch,
    };
    await box.put(key, record);
    if (_watchedIndex.isEmpty) return;
    if (previous != null && _completed(previous)) {
      if (_completed(record) &&
          previous['bgmId'] == bgmId &&
          previous['episodeNumber'] == episodeNumber) {
        return;
      }
      _invalidateWatchedCount(toInt(previous['bgmId']));
    }
    if (_completed(record)) _invalidateWatchedCount(bgmId);
  }

  Future<void> deleteHistory(List<HistoryRecord> selected) {
    if (selected.isEmpty) return Future.value();
    final account = session.generation;
    final history = getHistoryList();
    final resume = _readList(_resumeKey);
    void checkAccount() {
      if (account != session.generation) throw StateError('账号已切换，请重试');
    }

    return _trackDeletion(
      _remoteWrites.synchronized(() async {
        checkAccount();
        final cloud = <HistoryRecord, int?>{};
        if (session.token.isNotEmpty) {
          final seen = <int>{};
          for (var page = 1; ; page++) {
            final rows = await AniBakaApi.getPlayHistory(
              page: page,
              pageSize: _maxHistoryCount,
            );
            checkAccount();
            final before = seen.length;
            for (final row in rows) {
              final id = row['id'] as int?;
              if (id == null || seen.add(id)) {
                cloud[_fromRemote(row)] = id;
              }
            }
            if (rows.length < _maxHistoryCount || seen.length == before) break;
          }
        }
        // Resolve against fresh cloud rows as legacy local records have no
        // server row ID. Never send a video or Bangumi ID as a deletion ID.
        final anchors = selected.toSet();
        final removed = <HistoryRecord>{};
        for (final group in groupAnimeHistory([
          ...history,
          ...resume,
          ...selected,
          ...cloud.keys,
        ])) {
          if (group.records.any(anchors.contains)) {
            removed.addAll(group.records);
          }
        }
        final ids = <int>{};
        for (final entry in cloud.entries) {
          if (!removed.contains(entry.key)) continue;
          final id = entry.value;
          if (id == null || id <= 0) throw const FormatException('云端历史缺少记录编号');
          ids.add(id);
        }
        if (ids.isNotEmpty) await AniBakaApi.deletePlayHistory(ids);
        checkAccount();
        // Keep new watches saved while the server was processing this deletion.
        await AppStorage.playHistoryBox.putAll({
          _historyKey: getHistoryList()
              .where((row) => !removed.contains(row))
              .toList(),
          _resumeKey: _readList(
            _resumeKey,
          ).where((row) => !removed.contains(row)).toList(),
        });
        _invalidateWatchedCount();
        revision.value++;
      }),
    );
  }

  Future<void> clearHistory() {
    final account = session.generation;
    final clear = Future.wait<void>([
      if (session.token.isNotEmpty)
        _remoteWrites.synchronized(() async {
          if (account == session.generation) {
            await AniBakaApi.clearPlayHistory();
          }
        }),
      _writeHistory(const []),
      AppStorage.playHistoryBox.put(_resumeKey, const []),
    ]);
    return _trackDeletion(clear.then<void>((_) {}));
  }
}

class _WatchedEpisodes {
  // Legacy positions count towards the total. Only confirmed numbers match across sources.
  final episodes = <int, bool>{};
  final routes = <String>{};

  void complete(String videoId, int index, int? number) {
    if (number != null) {
      episodes[number] = true;
    } else {
      routes.add('${videoId}_$index');
      episodes.putIfAbsent(index + 1, () => false);
    }
  }

  void mark(int number, bool watched) {
    if (watched) {
      episodes.putIfAbsent(number, () => false);
    } else {
      episodes.remove(number);
    }
  }
}
