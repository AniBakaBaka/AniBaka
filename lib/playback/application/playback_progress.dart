import 'package:synchronized/synchronized.dart';

import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_state.dart';

/// Belongs to the opened media, independently of a pending episode selection.
class PlaybackProgress {
  PlaybackProgress({
    required this.history,
    required PlaybackRequest request,
    required this.videoKey,
    required bool nsfw,
    required Duration start,
    this.bgmId,
    this.cover,
    this.bgmEpisodeSort,
  }) : request = request.copyWith(
         metadataUpdates: nsfw && request.metadata['nsfw'] != true
             ? const {'nsfw': true}
             : null,
       ),
       _pendingStart = start;

  final HistoryRepository history;
  final PlaybackRequest request;
  final String videoKey;
  final int? bgmId;
  final String? cover;

  final int? bgmEpisodeSort;
  Duration _pendingStart;
  ({Duration position, Duration duration, bool rememberPosition})? _lastSave;
  final _writes = Lock();

  Future<void> save(
    PlaybackTimelineState timeline, {
    required bool rememberPosition,
    bool seeked = false,
  }) => _writes.synchronized(() async {
    if (timeline.duration <= Duration.zero) return;
    final position = timeline.position;
    if (position < Duration.zero ||
        (!seeked && (position == Duration.zero || position < _pendingStart))) {
      return;
    }
    _pendingStart = Duration.zero;
    final snapshot = (
      position: position,
      duration: timeline.duration,
      rememberPosition: rememberPosition,
    );
    if (_lastSave == snapshot) return;
    // Either repository write can commit before the other fails.
    _lastSave = null;
    await Future.wait([
      if (rememberPosition && videoKey.isNotEmpty)
        history.saveProgress(
          videoKey,
          position,
          duration: timeline.duration,
          bgmId: bgmId,
          episodeNumber: bgmEpisodeSort,
        ),
      if (request.source != '_local')
        history.saveHistory(
          request: request,
          positionMs: position.inMilliseconds,
          durationMs: timeline.duration.inMilliseconds,
          bgmId: bgmId,
          cover: cover,
          bgmEpisodeSort: bgmEpisodeSort,
        ),
    ]);
    _lastSave = snapshot;
  });
}
