import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/features/skip/skip_segment.dart';
import 'package:baka/features/skip/skip_segments_service.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/source/runtime/source_operation.dart';

/// OP/ED editing, automatic skips and undo attached unidirectionally to a
/// [PlaybackController] and [PlayerOverlayController].
class SkipCoordinator {
  SkipCoordinator({this.api});

  static const _undoDuration = Duration(seconds: 5);

  final ApiTransport? api;
  PlaybackController? _engine;
  PlayerOverlayController? _overlay;

  Timer? _undoTimer;
  final data = ValueNotifier<SkipData>(const SkipData());
  final prompt = ValueNotifier<SkipPromptState>(initialSkipPrompt);
  final _selection = ValueNotifier<SkipSelection?>(null);
  ValueListenable<SkipSelection?> get selection => _selection;
  bool get isEditing => _selection.value != null;

  bool _wasPlaying = false;
  bool _previewing = false;
  bool _disposed = false;
  bool _internalSeek = false;
  bool _lastAutoSkipEnabled = false;
  int _lastDurationMs = 0;
  Duration _lastPosition = Duration.zero;
  ({int target, bool pauseFirst})? _pendingPreview;

  StreamSubscription<Duration>? _seekStartedSub;
  StreamSubscription<void>? _mediaResetSub;

  late final service = SkipSegmentsService(
    api: api,
    onSegmentsChanged: _mergeSegments,
  );

  bool get _isLoggedIn => (api ?? apiTransport).session.isLoggedIn;
  final _session = SkipSession();
  SkipSegment? _active;
  Duration? _returnPosition;
  SourceOperation? _query;
  PublicSkipSegments? _remote;
  SkipContext? get context => data.value.context;

  void attach(PlaybackController engine, PlayerOverlayController overlay) {
    if (identical(_engine, engine) && identical(_overlay, overlay)) return;
    detach();
    _engine = engine;
    _overlay = overlay;
    _lastAutoSkipEnabled = engine.preferences.value.enableSkipOpEd;
    _lastDurationMs = engine.timeline.value.duration.inMilliseconds;
    _lastPosition = engine.timeline.value.position;
    engine.timeline.addListener(_onTimelineChanged);
    engine.preferences.addListener(_onPreferencesChanged);
    engine.controlPolicy.addListener(_onControlPolicyChanged);
    _seekStartedSub = engine.seekStarted.listen(_onSeekStarted);
    _mediaResetSub = engine.mediaResets.listen((_) => setContext(null));
    _updateSuggestion();
  }

  void detach() {
    final engine = _engine;
    if (engine != null) {
      engine.timeline.removeListener(_onTimelineChanged);
      engine.preferences.removeListener(_onPreferencesChanged);
      engine.controlPolicy.removeListener(_onControlPolicyChanged);
    }
    unawaited(_seekStartedSub?.cancel());
    unawaited(_mediaResetSub?.cancel());
    _seekStartedSub = null;
    _mediaResetSub = null;
    _engine = null;
    _overlay = null;
  }

  bool _isCurrent(SkipContext current) =>
      !_disposed && identical(current, context);

  void _onTimelineChanged() {
    final engine = _engine;
    if (_disposed || engine == null) return;
    final timeline = engine.timeline.value;
    final durationMs = timeline.duration.inMilliseconds;
    if (durationMs != _lastDurationMs) {
      _lastDurationMs = durationMs;
      _onDuration(timeline.duration);
    }
    if (timeline.position != _lastPosition) {
      _lastPosition = timeline.position;
      if (_overlay?.isReverseSeeking != true) {
        _onPosition(timeline.position);
      }
    }
  }

  void _onPreferencesChanged() {
    final engine = _engine;
    if (_disposed || engine == null) return;
    final autoEnabled = engine.preferences.value.enableSkipOpEd;
    _updateSuggestion();
    if (_lastAutoSkipEnabled && !autoEnabled) {
      _clearPrompt();
    }
    _lastAutoSkipEnabled = autoEnabled;
  }

  void _onControlPolicyChanged() {
    final engine = _engine;
    if (_disposed || engine == null) return;
    _updateSuggestion();
    if (!engine.canControlPlayback) {
      cancelEdit(restorePlayback: false);
      dismiss();
    }
  }

  void _onSeekStarted(Duration position) {
    if (_disposed || _internalSeek) return;
    _session.seek(position.inMilliseconds);
    _clearPrompt();
  }

  void setContext(SkipContext? context) {
    if (_disposed) return;
    cancelEdit(restorePlayback: false);
    _query?.cancel();
    _remote = null;
    _session.reset();
    _clearPrompt();
    data.value = SkipData(
      context: context == null ? null : service.restoreBinding(context),
    );
    _updateSuggestion();
    final engine = _engine;
    if (context != null &&
        engine != null &&
        engine.timeline.value.duration > Duration.zero) {
      unawaited(refresh());
    }
  }

  void _updateSuggestion() {
    final engine = _engine;
    if (_disposed || engine == null) return;
    final context = this.context;
    final key = context?.suggestionKey;
    final visible =
        context?.episodeNumber == 2 &&
        key != null &&
        !engine.preferences.value.enableSkipOpEd &&
        engine.canControlPlayback &&
        !service.hasAnsweredSuggestion(key);
    if (prompt.value.showSuggestion != visible) {
      prompt.value = prompt.value.copyWith(showSuggestion: visible);
    }
  }

  Future<void> setAuto(bool enabled) {
    final engine = _engine;
    if (_disposed || engine == null) return Future<void>.value();
    return engine.updatePreferences(
      engine.preferences.value.copyWith(enableSkipOpEd: enabled),
    );
  }

  Future<void> answerSuggestion(bool enable) async {
    final engine = _engine;
    final key = context?.suggestionKey;
    if (_disposed || engine == null || !engine.canControlPlayback || key == null) {
      return;
    }
    prompt.value = prompt.value.copyWith(showSuggestion: false);
    await service.rememberSuggestion(key);
    if (_disposed) return;
    if (enable) await setAuto(true);
  }

  Future<void> refresh() async {
    _query?.cancel();
    final engine = _engine;
    final context = this.context;
    final duration = engine?.timeline.value.duration.inMilliseconds ?? 0;
    if (_disposed || engine == null || context == null) return;
    final query = _query = context.bound && duration > 0
        ? SourceOperation()
        : null;
    _mergeSegments();
    if (query == null || query.isCancelled) return;
    final result = await service.query(
      context,
      duration,
      abortTrigger: query.whenCancelled,
    );
    if (query.isCancelled) return;
    _query = null;
    _remote = result;
    _mergeSegments();
  }

  void _mergeSegments() {
    final engine = _engine;
    final context = this.context;
    if (_disposed || engine == null || context == null) return;
    final duration = engine.timeline.value.duration.inMilliseconds;
    final merged = duration <= 0
        ? SkipData(context: context)
        : service.mergeLocal(
            context,
            duration,
            _remote?.segments ?? const [],
            message:
                _remote?.message ??
                (context.bound ? '正在查询公共区间' : '绑定 Bangumi 剧集后可查询和共享'),
          );
    final position = engine.nativePosition;
    _session.install(merged.segments, position.inMilliseconds);
    data.value = merged;
    if (prompt.value.state == SkipState.waiting) {
      _onPosition(position);
    }
  }

  void _onPosition(Duration position) {
    final engine = _engine;
    if (_disposed || engine == null || selection.value != null) return;
    if (prompt.value.state == SkipState.showingCancel ||
        prompt.value.state == SkipState.ending) {
      return;
    }
    final context = this.context;
    if (context == null ||
        context.isFirstEpisode ||
        _session.segments.isEmpty) {
      _active = null;
      if (prompt.value.state == SkipState.waiting) {
        _setState(SkipState.idle);
      }
      return;
    }
    final core = engine.core.value;
    final showSuggestion = prompt.value.showSuggestion;
    final result = _session.observe(
      position.inMilliseconds,
      canAuto:
          engine.preferences.value.enableSkipOpEd &&
          core.playing &&
          !core.loading &&
          !core.buffering &&
          _overlay?.seekPreview.value == null &&
          !showSuggestion &&
          engine.canControlPlayback,
    );
    if (result == null || showSuggestion || !engine.canControlPlayback) {
      _active = null;
      _setState(SkipState.idle);
      return;
    }
    if (result.automatic) {
      _jump(result.segment, position, automatic: true);
    } else {
      _active = result.segment;
      _setState(SkipState.waiting, label: result.segment.label);
    }
  }

  void _setState(SkipState state, {String? label, bool automatic = false}) {
    final current = prompt.value;
    if (current.state == state &&
        (label == null || label == current.label) &&
        current.automatic == automatic) {
      return;
    }
    prompt.value = current.copyWith(
      state: state,
      label: label,
      automatic: automatic,
    );
  }

  void jump([SkipSegment? segment]) {
    final engine = _engine;
    if (engine == null) return;
    _jump(segment ?? _active, engine.nativePosition);
  }

  bool beginEdit(String type) {
    final engine = _engine;
    final overlay = _overlay;
    final current = context;
    final timeline = engine?.timeline.value;
    final duration = timeline?.duration.inMilliseconds ?? 0;
    final previous = _selection.value;
    if (_disposed ||
        engine == null ||
        overlay == null ||
        !engine.canControlPlayback ||
        current == null ||
        duration <= 0 ||
        (type != 'op' && type != 'ed') ||
        previous?.saving == true) {
      return false;
    }
    if (previous?.type == type) return true;

    var range = type == 'op' ? previous?.ranges.op : previous?.ranges.ed;
    if (range == null) {
      final saved = data.value.editableFor(type);
      if (saved != null && saved.canPreview(duration)) {
        range = (startMs: saved.startMs, endMs: saved.endMs);
      } else {
        const length = 90000;
        final position = switch (type) {
          'ed' => duration - length,
          _ when previous != null => 0,
          _ => timeline!.position.inMilliseconds,
        };
        final start = position.clamp(0, duration - 1);
        range = (
          startMs: start,
          endMs: (start + length).clamp(start + 1, duration),
        );
      }
    }
    if (previous == null) {
      _wasPlaying = overlay.beginPinnedEdit();
      _clearPrompt();
      prompt.value = prompt.value.copyWith(showSuggestion: false);
    }
    _selection.value = SkipSelection(
      context: current,
      durationMs: duration,
      type: type,
      ranges: (
        op: type == 'op' ? range : previous?.ranges.op,
        ed: type == 'ed' ? range : previous?.ranges.ed,
      ),
      changed: previous?.changed ?? (op: false, ed: false),
    );
    overlay.setControlsVisible(true);
    unawaited(_previewBoundary(range.startMs, pauseFirst: true));
    return true;
  }

  void updateRange(int startMs, int endMs) {
    final engine = _engine;
    final draft = _selection.value;
    if (_disposed ||
        engine == null ||
        !engine.canControlPlayback ||
        draft == null ||
        draft.saving) {
      return;
    }
    final start = startMs.clamp(0, draft.durationMs - 1);
    final range = (
      startMs: start,
      endMs: endMs.clamp(start + 1, draft.durationMs),
    );
    if (range == draft.range) return;
    final opening = draft.type == 'op';
    _selection.value = draft.copyWith(
      ranges: (
        op: opening ? range : draft.ranges.op,
        ed: opening ? draft.ranges.ed : range,
      ),
      changed: (
        op: draft.changed.op || opening,
        ed: draft.changed.ed || !opening,
      ),
    );
    unawaited(
      _previewBoundary(start != draft.range.startMs ? start : range.endMs),
    );
  }

  Future<void> _previewBoundary(int target, {bool pauseFirst = false}) async {
    _pendingPreview = (
      target: target,
      pauseFirst: pauseFirst || (_pendingPreview?.pauseFirst ?? false),
    );
    if (_previewing) return;
    _previewing = true;
    try {
      while (_pendingPreview != null) {
        final next = _pendingPreview!;
        _pendingPreview = null;
        final engine = _engine;
        final draft = _selection.value;
        if (engine == null || draft == null || draft.saving) continue;
        try {
          if (next.pauseFirst || engine.core.value.playing) {
            await engine.pause();
          }
          if (_disposed || !identical(draft, _selection.value)) {
            continue;
          }
          await engine.seek(
            Duration(milliseconds: next.target),
            recordProgress: false,
          );
        } catch (error) {
          if (!_disposed && identical(draft, _selection.value)) {
            Log.w('Playback', '区间预览失败：${sanitizePlaybackError(error)}');
          }
        }
      }
    } finally {
      _previewing = false;
    }
  }

  Future<bool> finishEdit({bool allEpisodes = false}) async {
    final engine = _engine;
    final draft = _selection.value;
    if (_disposed ||
        engine == null ||
        !engine.canControlPlayback ||
        draft == null ||
        draft.saving) {
      return false;
    }
    final saving = draft.copyWith(saving: true);
    _selection.value = saving;
    try {
      await service.saveLocal(
        draft.context,
        draft.edits(allEpisodes: allEpisodes),
      );
      if (_disposed || !identical(_selection.value, saving)) {
        return false;
      }
      cancelEdit();
      return true;
    } catch (_) {
      if (!_disposed && identical(_selection.value, saving)) {
        _selection.value = draft;
      }
      rethrow;
    }
  }

  void cancelEdit({bool restorePlayback = true}) {
    if (_disposed || _selection.value == null) return;
    _pendingPreview = null;
    _selection.value = null;
    _overlay?.endPinnedEdit();
    if (restorePlayback && _wasPlaying) {
      final engine = _engine;
      if (engine != null) unawaited(engine.play());
    }
  }

  void _seekInternal(Duration target) {
    final engine = _engine;
    if (engine == null) return;
    _internalSeek = true;
    try {
      unawaited(engine.seek(target));
    } finally {
      _internalSeek = false;
    }
  }

  void _jump(
    SkipSegment? segment,
    Duration position, {
    bool automatic = false,
  }) {
    final engine = _engine;
    final duration = engine?.timeline.value.duration.inMilliseconds ?? 0;
    if (_disposed ||
        engine == null ||
        segment == null ||
        context?.isFirstEpisode == true ||
        !engine.canControlPlayback ||
        !(automatic ? segment.fits(duration) : segment.canPreview(duration))) {
      return;
    }
    _active = segment;
    _session.suppress(segment);
    _returnPosition = position;
    _setState(
      SkipState.showingCancel,
      label: segment.label,
      automatic: automatic,
    );
    _seekInternal(Duration(milliseconds: segment.endMs));
    _undoTimer?.cancel();
    _undoTimer = Timer(_undoDuration, () {
      if (_disposed) return;
      _returnPosition = null;
      if (prompt.value.state == SkipState.showingCancel) {
        _setState(
          segment.type == 'ed' ? SkipState.ending : SkipState.idle,
          label: segment.label,
          automatic: automatic,
        );
      }
    });
  }

  void dismiss() {
    final segment = _active;
    if (segment != null) _session.dismiss(segment);
    _clearPrompt();
  }

  void _clearPrompt() {
    _active = null;
    _undoTimer?.cancel();
    _returnPosition = null;
    _setState(SkipState.idle);
  }

  void undo() {
    final engine = _engine;
    final target = _returnPosition;
    if (target == null || engine == null || !engine.canControlPlayback) return;
    dismiss();
    _seekInternal(target);
  }

  void _onDuration(Duration duration) {
    if (selection.value case final draft?
        when draft.durationMs != duration.inMilliseconds) {
      cancelEdit(restorePlayback: false);
    }
    _remote = null;
    unawaited(refresh());
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    detach();
    _query?.cancel();
    _pendingPreview = null;
    _undoTimer?.cancel();
    _selection.dispose();
    prompt.dispose();
    data.dispose();
  }

  Future<void> bind(SkipContext original, SkipContext bound) async {
    if (!_isCurrent(original)) return;
    await service.bind(bound);
    if (_isCurrent(original)) setContext(bound);
  }

  Future<bool> save(
    SkipContext current,
    SkipSegment segment, {
    required bool share,
    required bool allEpisodes,
  }) async {
    final engine = _engine;
    final duration = engine?.timeline.value.duration.inMilliseconds ?? 0;
    if (!_isCurrent(current) || !segment.canPreview(duration)) {
      throw const FormatException('视频已切换，请重新选择区间');
    }
    final local = SkipSegment.local(
      type: segment.type,
      startMs: segment.startMs,
      endMs: segment.endMs,
      durationMs: duration,
      allEpisodes: allEpisodes,
    );
    await service.saveLocal(current, [local]);
    if (!_isCurrent(current)) return false;
    if (share) {
      if (!_isLoggedIn) {
        throw const FormatException('已保存到本机；登录后可共享');
      }
      try {
        await service.submit(current, local);
      } catch (error) {
        throw FormatException('已保存到本机；共享失败：$error');
      }
    }
    return true;
  }

  Future<bool> rate(
    SkipContext current,
    SkipSegment segment,
    bool accurate,
  ) async {
    if (!_isCurrent(current)) return false;
    if (!_isLoggedIn) {
      throw const FormatException('请先登录再反馈');
    }
    await service.feedback(current, segment, accurate);
    if (_isCurrent(current)) {
      await refresh();
    }
    return true;
  }

  Future<void> preview(
    SkipContext current,
    SkipSegment segment, {
    required bool end,
  }) async {
    final engine = _engine;
    if (!_isCurrent(current) || engine == null || !engine.canControlPlayback) {
      return;
    }
    final target = end
        ? (segment.endMs - 3000).clamp(segment.startMs, segment.endMs)
        : segment.startMs;
    await engine.seek(Duration(milliseconds: target));
    if (_isCurrent(current)) await engine.play();
  }
}
