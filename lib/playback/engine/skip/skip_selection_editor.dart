import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:baka/playback/data/skip_segments.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';

/// Owns one editing session, including draft ranges and queued preview seeks.
class SkipSelectionEditor extends ValueNotifier<SkipSelection?> {
  SkipSelectionEditor({
    required this.isPlaying,
    required this.pause,
    required this.seek,
    required this.onClosed,
  }) : super(null);

  final bool Function() isPlaying;
  final Future<void> Function() pause;
  final Future<void> Function(Duration) seek;
  final void Function(bool resumePlayback) onClosed;

  bool _wasPlaying = false;
  int? _pendingSelectionSeek;
  bool _selectionSeeking = false;
  int _selectionGeneration = 0;
  bool _disposed = false;

  bool begin(String type, SkipData data, PlaybackTimelineState timeline) {
    final context = data.context;
    final duration = timeline.duration.inMilliseconds;
    if (_disposed ||
        context == null ||
        duration <= 0 ||
        (type != 'op' && type != 'ed') ||
        value?.saving == true) {
      return false;
    }
    final previous = value;
    var range = type == 'op' ? previous?.ranges.op : previous?.ranges.ed;
    if (range == null) {
      final segment = data.editableFor(type);
      if (segment != null && segment.canPreview(duration)) {
        range = (startMs: segment.startMs, endMs: segment.endMs);
      } else {
        // A new ending starts near the tail, independent of the current playhead.
        // Switching back to a new opening must not reuse that ending position.
        final position = type == 'ed'
            ? duration - 90000
            : previous?.type == 'ed'
            ? 0
            : timeline.position.inMilliseconds;
        final start = position.clamp(0, duration - 1);
        range = (
          startMs: start,
          endMs: (start + 90000).clamp(start + 1, duration),
        );
      }
    }
    if (previous == null) {
      _selectionGeneration++;
      _wasPlaying = isPlaying();
    }
    value = SkipSelection(
      context: context,
      durationMs: duration,
      type: type,
      ranges: (
        op: type == 'op' ? range : previous?.ranges.op,
        ed: type == 'ed' ? range : previous?.ranges.ed,
      ),
      changed: previous?.changed ?? (op: false, ed: false),
    );
    if (previous?.type != type) {
      unawaited(_seekSelectionBoundary(range.startMs, pauseFirst: true));
    }
    return true;
  }

  void updateRange(int startMs, int endMs) {
    final selection = value;
    if (_disposed || selection == null || selection.saving) {
      return;
    }
    final start = startMs.clamp(0, selection.durationMs - 1);
    final end = endMs.clamp(start + 1, selection.durationMs);
    final old = selection.range;
    if (old.startMs == start && old.endMs == end) return;
    value = selection.copyWith(
      ranges: (
        op: selection.type == 'op'
            ? (startMs: start, endMs: end)
            : selection.ranges.op,
        ed: selection.type == 'ed'
            ? (startMs: start, endMs: end)
            : selection.ranges.ed,
      ),
      changed: (
        op: selection.changed.op || selection.type == 'op',
        ed: selection.changed.ed || selection.type == 'ed',
      ),
    );
    unawaited(_seekSelectionBoundary(old.startMs != start ? start : end));
  }

  Future<void> _seekSelectionBoundary(
    int target, {
    bool pauseFirst = false,
  }) async {
    _pendingSelectionSeek = target;
    if (_selectionSeeking) return;
    _selectionSeeking = true;
    try {
      while (!_disposed && _pendingSelectionSeek != null) {
        final generation = _selectionGeneration;
        if (pauseFirst || isPlaying()) await pause();
        if (_disposed || generation != _selectionGeneration) {
          pauseFirst = true;
          continue;
        }
        pauseFirst = false;
        final target = _pendingSelectionSeek!;
        _pendingSelectionSeek = null;
        await seek(Duration(milliseconds: target));
        pauseFirst = generation != _selectionGeneration;
      }
    } finally {
      _selectionSeeking = false;
    }
  }

  Future<bool> save(
    SkipSegmentsService service, {
    required bool allEpisodes,
  }) async {
    final selection = value;
    if (_disposed || selection == null || selection.saving) {
      return false;
    }
    final saving = selection.copyWith(saving: true);
    value = saving;
    try {
      await service.saveLocal(
        selection.context,
        selection.edits(allEpisodes: allEpisodes),
      );
      if (_disposed || !identical(value, saving)) return false;
      cancel();
      return true;
    } catch (_) {
      if (!_disposed && identical(value, saving)) {
        value = selection;
      }
      rethrow;
    }
  }

  void cancel({bool restorePlayback = true}) {
    if (_disposed || value == null) return;
    _selectionGeneration++;
    _pendingSelectionSeek = null;
    value = null;
    final resume = restorePlayback && _wasPlaying;
    _wasPlaying = false;
    onClosed(resume);
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingSelectionSeek = null;
    super.dispose();
  }
}
