import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:baka/core/api_transport.dart';
import 'package:baka/playback/data/skip_segments.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/skip/skip_selection_editor.dart';

/// OP/ED editing, automatic skips and undo on a playback timeline.
mixin PlaybackSkipping {
  ValueListenable<PlaybackCoreState> get core;
  ValueListenable<PlaybackTimelineState> get timeline;
  ValueListenable<PlaybackPreferences> get preferences;
  ValueListenable<Duration?> get seekPreview;
  ValueNotifier<PlayerOverlayState> get overlay;
  bool get canControlPlayback;
  Future<void> play({bool remote = false});
  Future<void> pause({bool remote = false});
  Future<void> seek(Duration position, {bool remote = false});
  Future<void> updatePreferences(
    PlaybackPreferences next, {
    bool persist = true,
  });
  void setControlsVisible(bool visible);
  @protected
  Future<void> seekFromSkip(Duration target);

  static const _skipCancelVisibleDuration = Duration(seconds: 5);
  Timer? _skipCancelHideTimer;
  bool _disposed = false;
  final skipData = ValueNotifier<SkipData>(const SkipData());
  late final _skipEditor = SkipSelectionEditor(
    isPlaying: () => core.value.playing,
    pause: pause,
    seek: seek,
    onClosed: (resume) {
      setControlsVisible(true);
      if (resume) unawaited(play());
    },
  );
  ValueListenable<SkipSelection?> get skipSelection => _skipEditor;
  late final skipService = SkipSegmentsService(
    onSegmentsChanged: _refreshLocalSkipSegments,
  );
  final _skipSession = SkipSession();
  SkipSegment? _activeSkipSegment;
  Duration? _skipReturnPosition;
  int _skipGeneration = 0;
  PublicSkipSegments? _publicSkip;
  SkipContext? get skipContext => skipData.value.context;

  void setSkipContext(SkipContext? context) {
    if (_disposed) return;
    cancelSkipSelection(restorePlayback: false);
    _skipGeneration++;
    _publicSkip = null;
    _skipSession.reset();
    clearSkipPrompt();
    skipData.value = SkipData(
      context: context == null ? null : skipService.restoreBinding(context),
    );
    updateSkipSuggestion();
    if (context != null && timeline.value.duration > Duration.zero) {
      unawaited(refreshSkipSegments());
    }
  }

  @protected
  void updateSkipSuggestion() {
    final context = skipContext;
    final key = context?.suggestionKey;
    final visible =
        context?.episodeNumber == 2 &&
        key != null &&
        !preferences.value.enableSkipOpEd &&
        canControlPlayback &&
        !skipService.hasAnsweredSuggestion(key);
    if (overlay.value.showSkipSuggestion != visible) {
      overlay.value = overlay.value.copyWith(showSkipSuggestion: visible);
    }
  }

  Future<void> answerSkipSuggestion(bool enable) async {
    final key = skipContext?.suggestionKey;
    if (_disposed || !canControlPlayback || key == null) return;
    overlay.value = overlay.value.copyWith(showSkipSuggestion: false);
    await skipService.rememberSuggestion(key);
    if (_disposed) return;
    if (enable) {
      await updatePreferences(preferences.value.copyWith(enableSkipOpEd: true));
    }
  }

  Future<void> refreshSkipSegments() async {
    final generation = ++_skipGeneration;
    final context = skipContext;
    final duration = timeline.value.duration.inMilliseconds;
    if (_disposed || context == null) return;
    _refreshLocalSkipSegments();
    if (!context.bound || duration <= 0) return;
    final result = await skipService.query(context, duration);
    if (_disposed || generation != _skipGeneration) return;
    _publicSkip = result;
    _refreshLocalSkipSegments();
  }

  void _refreshLocalSkipSegments() {
    final context = skipContext;
    if (_disposed || context == null) return;
    final duration = timeline.value.duration.inMilliseconds;
    final data = duration <= 0
        ? SkipData(context: context)
        : skipService.mergeLocal(
            context,
            duration,
            _publicSkip?.segments ?? const [],
            message:
                _publicSkip?.message ??
                (context.bound ? '正在查询公共区间' : '绑定 Bangumi 剧集后可查询和共享'),
          );
    _skipSession.install(data.segments, timeline.value.position.inMilliseconds);
    skipData.value = data;
    if (overlay.value.skipState == SkipState.waiting) {
      handleSkipPosition(timeline.value.position);
    }
  }

  @protected
  void handleSkipPosition(Duration position) {
    if (skipSelection.value != null) return;
    if (overlay.value.skipState == SkipState.showingCancel ||
        overlay.value.skipState == SkipState.ending) {
      return;
    }
    final context = skipContext;
    if (context == null || context.isFirstEpisode) {
      if (overlay.value.skipState == SkipState.waiting) {
        _setSkipState(SkipState.idle);
      }
      return;
    }
    final result = _skipSession.observe(
      position.inMilliseconds,
      canAuto:
          preferences.value.enableSkipOpEd &&
          core.value.playing &&
          !core.value.loading &&
          !core.value.buffering &&
          seekPreview.value == null &&
          !overlay.value.showSkipSuggestion &&
          canControlPlayback,
    );
    if (result == null ||
        overlay.value.showSkipSuggestion ||
        !canControlPlayback) {
      _activeSkipSegment = null;
      _setSkipState(SkipState.idle);
      return;
    }
    if (result.automatic) {
      _skipToEnd(result.segment, automatic: true);
    } else {
      _activeSkipSegment = result.segment;
      _setSkipState(SkipState.waiting, label: result.segment.label);
    }
  }

  void _setSkipState(SkipState state, {String? label, bool automatic = false}) {
    final current = overlay.value;
    if (current.skipState == state &&
        (label == null || label == current.skipLabel) &&
        current.skipWasAutomatic == automatic) {
      return;
    }
    overlay.value = current.copyWith(
      skipState: state,
      skipLabel: label,
      skipWasAutomatic: automatic,
    );
  }

  void skipSegment([SkipSegment? segment]) =>
      _skipToEnd(segment ?? _activeSkipSegment, automatic: false);

  bool beginSkipSelection(String type) {
    if (_disposed || !canControlPlayback) return false;
    final starting = skipSelection.value == null;
    if (!_skipEditor.begin(type, skipData.value, timeline.value)) return false;
    if (starting) {
      clearSkipPrompt();
      overlay.value = overlay.value.copyWith(
        controlsLocked: false,
        showDanmakuInput: false,
        showSkipSuggestion: false,
      );
    }
    setControlsVisible(true);
    return true;
  }

  void updateSkipSelection(int startMs, int endMs) {
    if (canControlPlayback) _skipEditor.updateRange(startMs, endMs);
  }

  Future<bool> finishSkipSelection({bool allEpisodes = false}) async {
    if (_disposed || !canControlPlayback) return false;
    return _skipEditor.save(skipService, allEpisodes: allEpisodes);
  }

  void cancelSkipSelection({bool restorePlayback = true}) =>
      _skipEditor.cancel(restorePlayback: restorePlayback);

  void _skipToEnd(SkipSegment? segment, {required bool automatic}) {
    if (_disposed ||
        segment == null ||
        skipContext?.isFirstEpisode == true ||
        !canControlPlayback ||
        !(automatic
            ? segment.fits(timeline.value.duration.inMilliseconds)
            : segment.canPreview(timeline.value.duration.inMilliseconds))) {
      return;
    }
    _activeSkipSegment = segment;
    _skipSession.suppress(segment);
    _skipReturnPosition = timeline.value.position;
    _setSkipState(
      SkipState.showingCancel,
      label: segment.label,
      automatic: automatic,
    );
    unawaited(seekFromSkip(Duration(milliseconds: segment.endMs)));
    _skipCancelHideTimer?.cancel();
    _skipCancelHideTimer = Timer(_skipCancelVisibleDuration, () {
      if (_disposed) return;
      _skipReturnPosition = null;
      if (overlay.value.skipState == SkipState.showingCancel) {
        _setSkipState(
          segment.type == 'ed' ? SkipState.ending : SkipState.idle,
          label: segment.label,
          automatic: automatic,
        );
      }
    });
  }

  void userActionCancelSkip() {
    final segment = _activeSkipSegment;
    if (segment != null) _skipSession.dismiss(segment);
    clearSkipPrompt();
  }

  @protected
  void clearSkipPrompt() {
    _activeSkipSegment = null;
    _skipCancelHideTimer?.cancel();
    _skipReturnPosition = null;
    _setSkipState(SkipState.idle);
  }

  void cancelSkipOpEd() {
    final target = _skipReturnPosition;
    if (target == null || !canControlPlayback) return;
    userActionCancelSkip();
    unawaited(seekFromSkip(target));
  }

  @protected
  void handleSkipSeek(Duration position) {
    _skipSession.seek(position.inMilliseconds);
    clearSkipPrompt();
  }

  @protected
  void handleSkipDuration(Duration duration) {
    if (skipSelection.value case final selection?
        when selection.durationMs != duration.inMilliseconds) {
      cancelSkipSelection(restorePlayback: false);
    }
    _publicSkip = null;
    unawaited(refreshSkipSegments());
  }

  @protected
  void disposeSkipping() {
    _disposed = true;
    _skipEditor.dispose();
    _skipCancelHideTimer?.cancel();
    skipData.dispose();
  }

  Future<void> bindSkipEpisode(SkipContext original, SkipContext bound) async {
    if (_disposed || !identical(original, skipContext)) return;
    await skipService.bind(bound);
    if (!_disposed && identical(original, skipContext)) setSkipContext(bound);
  }

  Future<bool> saveSkipSegment(
    SkipContext current,
    SkipSegment segment, {
    required bool share,
    required bool allEpisodes,
  }) async {
    final duration = timeline.value.duration.inMilliseconds;
    if (_disposed ||
        !identical(current, skipContext) ||
        !segment.canPreview(duration)) {
      throw const FormatException('视频已切换，请重新选择区间');
    }
    final local = SkipSegment.local(
      type: segment.type,
      startMs: segment.startMs,
      endMs: segment.endMs,
      durationMs: duration,
      allEpisodes: allEpisodes,
    );
    await skipService.saveLocal(current, [local]);
    if (_disposed || !identical(current, skipContext)) return false;
    if (share) {
      if (!apiTransport.session.isLoggedIn) {
        throw const FormatException('已保存到本机；登录后可共享');
      }
      try {
        await skipService.submit(current, local);
      } catch (error) {
        throw FormatException('已保存到本机；共享失败：$error');
      }
    }
    return true;
  }

  Future<bool> rateSkipSegment(
    SkipContext current,
    SkipSegment segment,
    bool accurate,
  ) async {
    if (_disposed || !identical(current, skipContext)) return false;
    if (!apiTransport.session.isLoggedIn) {
      throw const FormatException('请先登录再反馈');
    }
    await skipService.feedback(current, segment, accurate);
    if (!_disposed && identical(current, skipContext)) {
      await refreshSkipSegments();
    }
    return true;
  }

  Future<void> previewSkipBoundary(
    SkipContext current,
    SkipSegment segment, {
    required bool end,
  }) async {
    if (_disposed || !canControlPlayback || !identical(current, skipContext)) {
      return;
    }
    final target = end
        ? (segment.endMs - 3000).clamp(segment.startMs, segment.endMs)
        : segment.startMs;
    await seek(Duration(milliseconds: target));
    if (!_disposed && identical(current, skipContext)) await play();
  }
}
