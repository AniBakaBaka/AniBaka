part of '../playback_controller.dart';

/// OP/ED editing, automatic skips and undo on a playback timeline.
class PlaybackSkipping {
  PlaybackSkipping._(this._player);

  final PlaybackController _player;
  static const _undoDuration = Duration(seconds: 5);
  Timer? _undoTimer;
  final data = ValueNotifier<SkipData>(const SkipData());
  final _selection = ValueNotifier<SkipSelection?>(null);
  ValueListenable<SkipSelection?> get selection => _selection;
  bool _wasPlaying = false;
  bool _previewing = false;
  ({int target, bool pauseFirst})? _pendingPreview;
  late final service = SkipSegmentsService(
    api: _player._api,
    onSegmentsChanged: _mergeSegments,
  );
  bool get _isLoggedIn => (_player._api ?? apiTransport).session.isLoggedIn;
  final _session = SkipSession();
  SkipSegment? _active;
  Duration? _returnPosition;
  SourceOperation? _query;
  PublicSkipSegments? _remote;
  SkipContext? get context => data.value.context;

  bool _isCurrent(SkipContext current) =>
      !_player._disposed && identical(current, context);

  void setContext(SkipContext? context) {
    if (_player._disposed) return;
    cancelEdit(restorePlayback: false);
    _query?.cancel();
    _remote = null;
    _session.reset();
    _clearPrompt();
    data.value = SkipData(
      context: context == null ? null : service.restoreBinding(context),
    );
    _updateSuggestion();
    if (context != null && _player.timeline.value.duration > Duration.zero) {
      unawaited(refresh());
    }
  }

  void _updateSuggestion() {
    final context = this.context;
    final key = context?.suggestionKey;
    final visible =
        context?.episodeNumber == 2 &&
        key != null &&
        !_player.preferences.value.enableSkipOpEd &&
        _player.canControlPlayback &&
        !service.hasAnsweredSuggestion(key);
    if (_player.overlay.value.showSkipSuggestion != visible) {
      _player.overlay.value = _player.overlay.value.copyWith(
        showSkipSuggestion: visible,
      );
    }
  }

  Future<void> setAuto(bool enabled) => _player.updatePreferences(
    _player.preferences.value.copyWith(enableSkipOpEd: enabled),
  );

  Future<void> answerSuggestion(bool enable) async {
    final key = context?.suggestionKey;
    if (_player._disposed || !_player.canControlPlayback || key == null) return;
    _player.overlay.value = _player.overlay.value.copyWith(
      showSkipSuggestion: false,
    );
    await service.rememberSuggestion(key);
    if (_player._disposed) return;
    if (enable) await setAuto(true);
  }

  Future<void> refresh() async {
    _query?.cancel();
    final context = this.context;
    final duration = _player.timeline.value.duration.inMilliseconds;
    if (_player._disposed || context == null) return;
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
    final context = this.context;
    if (_player._disposed || context == null) return;
    final duration = _player.timeline.value.duration.inMilliseconds;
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
    final position = _player._nativePosition;
    _session.install(merged.segments, position.inMilliseconds);
    data.value = merged;
    if (_player.overlay.value.skipState == SkipState.waiting) {
      _onPosition(position);
    }
  }

  void _onPosition(Duration position) {
    if (selection.value != null) return;
    if (_player.overlay.value.skipState == SkipState.showingCancel ||
        _player.overlay.value.skipState == SkipState.ending) {
      return;
    }
    final context = this.context;
    if (context == null ||
        context.isFirstEpisode ||
        _session.segments.isEmpty) {
      _active = null;
      if (_player.overlay.value.skipState == SkipState.waiting) {
        _setState(SkipState.idle);
      }
      return;
    }
    final core = _player.core.value;
    final overlay = _player.overlay.value;
    final result = _session.observe(
      position.inMilliseconds,
      canAuto:
          _player.preferences.value.enableSkipOpEd &&
          core.playing &&
          !core.loading &&
          !core.buffering &&
          _player.seekPreview.value == null &&
          !overlay.showSkipSuggestion &&
          _player.canControlPlayback,
    );
    if (result == null ||
        overlay.showSkipSuggestion ||
        !_player.canControlPlayback) {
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
    final current = _player.overlay.value;
    if (current.skipState == state &&
        (label == null || label == current.skipLabel) &&
        current.skipWasAutomatic == automatic) {
      return;
    }
    _player.overlay.value = current.copyWith(
      skipState: state,
      skipLabel: label,
      skipWasAutomatic: automatic,
    );
  }

  void jump([SkipSegment? segment]) =>
      _jump(segment ?? _active, _player._nativePosition);

  bool beginEdit(String type) {
    final current = context;
    final timeline = _player.timeline.value;
    final duration = timeline.duration.inMilliseconds;
    final previous = _selection.value;
    if (_player._disposed ||
        !_player.canControlPlayback ||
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
          _ => timeline.position.inMilliseconds,
        };
        final start = position.clamp(0, duration - 1);
        range = (
          startMs: start,
          endMs: (start + length).clamp(start + 1, duration),
        );
      }
    }
    if (previous == null) {
      _wasPlaying = _player.overlay.value.doubleSpeed
          ? _player._playingBeforeLongPress
          : _player.core.value.playing;
      _player.setDoubleSpeed(false);
      _clearPrompt();
      _player.overlay.value = _player.overlay.value.copyWith(
        controlsLocked: false,
        showDanmakuInput: false,
        showSkipSuggestion: false,
      );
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
    _player.setControlsVisible(true);
    unawaited(_previewBoundary(range.startMs, pauseFirst: true));
    return true;
  }

  void updateRange(int startMs, int endMs) {
    final draft = _selection.value;
    if (_player._disposed ||
        !_player.canControlPlayback ||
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
        final draft = _selection.value;
        if (draft == null || draft.saving) continue;
        try {
          if (next.pauseFirst || _player.core.value.playing) {
            await _player.pause();
          }
          if (_player._disposed || !identical(draft, _selection.value)) {
            continue;
          }
          await _player.seek(Duration(milliseconds: next.target));
        } catch (error) {
          if (!_player._disposed && identical(draft, _selection.value)) {
            Log.w('Playback', '区间预览失败：${sanitizePlaybackError(error)}');
          }
        }
      }
    } finally {
      _previewing = false;
    }
  }

  Future<bool> finishEdit({bool allEpisodes = false}) async {
    final draft = _selection.value;
    if (_player._disposed ||
        !_player.canControlPlayback ||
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
      if (_player._disposed || !identical(_selection.value, saving)) {
        return false;
      }
      cancelEdit();
      return true;
    } catch (_) {
      if (!_player._disposed && identical(_selection.value, saving)) {
        _selection.value = draft;
      }
      rethrow;
    }
  }

  void cancelEdit({bool restorePlayback = true}) {
    if (_player._disposed || _selection.value == null) return;
    _pendingPreview = null;
    _selection.value = null;
    _player.setControlsVisible(true);
    if (restorePlayback && _wasPlaying) unawaited(_player.play());
  }

  void _jump(
    SkipSegment? segment,
    Duration position, {
    bool automatic = false,
  }) {
    final duration = _player.timeline.value.duration.inMilliseconds;
    if (_player._disposed ||
        segment == null ||
        context?.isFirstEpisode == true ||
        !_player.canControlPlayback ||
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
    unawaited(
      _player._seek(Duration(milliseconds: segment.endMs), fromSkip: true),
    );
    _undoTimer?.cancel();
    _undoTimer = Timer(_undoDuration, () {
      if (_player._disposed) return;
      _returnPosition = null;
      if (_player.overlay.value.skipState == SkipState.showingCancel) {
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
    final target = _returnPosition;
    if (target == null || !_player.canControlPlayback) return;
    dismiss();
    unawaited(_player._seek(target, fromSkip: true));
  }

  void _onSeek(Duration position) {
    _session.seek(position.inMilliseconds);
    _clearPrompt();
  }

  void _onDuration(Duration duration) {
    if (selection.value case final draft?
        when draft.durationMs != duration.inMilliseconds) {
      cancelEdit(restorePlayback: false);
    }
    _remote = null;
    unawaited(refresh());
  }

  void _dispose() {
    _query?.cancel();
    _pendingPreview = null;
    _selection.dispose();
    _undoTimer?.cancel();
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
    final duration = _player.timeline.value.duration.inMilliseconds;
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
    if (!_isCurrent(current) || !_player.canControlPlayback) {
      return;
    }
    final target = end
        ? (segment.endMs - 3000).clamp(segment.startMs, segment.endMs)
        : segment.startMs;
    await _player.seek(Duration(milliseconds: target));
    if (_isCurrent(current)) await _player.play();
  }
}
