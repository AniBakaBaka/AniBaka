import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

import 'package:baka/core/app_logger.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_settings.dart';
import 'package:baka/utils/format_utils.dart';

typedef PlayerOverlayState = ({
  bool controlsVisible,
  bool controlsLocked,
  bool doubleSpeed,
  double longPressRate,
  double brightness,
  bool showDanmaku,
  bool showDanmakuInput,
});

const PlayerOverlayState initialPlayerOverlay = (
  controlsVisible: false,
  controlsLocked: false,
  doubleSpeed: false,
  longPressRate: 1.0,
  brightness: 0.0,
  showDanmaku: true,
  showDanmakuInput: false,
);

extension PlayerOverlayUpdates on PlayerOverlayState {
  PlayerOverlayState copyWith({
    bool? controlsVisible,
    bool? controlsLocked,
    bool? doubleSpeed,
    double? longPressRate,
    double? brightness,
    bool? showDanmaku,
    bool? showDanmakuInput,
  }) => (
    controlsVisible: controlsVisible ?? this.controlsVisible,
    controlsLocked: controlsLocked ?? this.controlsLocked,
    doubleSpeed: doubleSpeed ?? this.doubleSpeed,
    longPressRate: longPressRate ?? this.longPressRate,
    brightness: brightness ?? this.brightness,
    showDanmaku: showDanmaku ?? this.showDanmaku,
    showDanmakuInput: showDanmakuInput ?? this.showDanmakuInput,
  );
}

/// Owns pure player UI interaction state (controls auto-hide, screen lock,
/// seek preview, long-press speed / reverse scrub, screen brightness, and
/// danmaku visibility/input) so the media engine stays UI-agnostic.
class PlayerOverlayController {
  PlayerOverlayController(this.engine, {bool? initialShowDanmaku})
    : state = ValueNotifier<PlayerOverlayState>(
        initialPlayerOverlay.copyWith(
          showDanmaku:
              initialShowDanmaku ??
              !PlaybackSettingsService.loadAll().defaultDanmakuOff,
        ),
      ) {
    engine.controlPolicy.addListener(_onControlPolicyChanged);
    _resetSubscription = engine.mediaResets.listen((_) => _onMediaReset());
  }

  static const _reverseTickInterval = Duration(milliseconds: 100);
  static const _longPressPixelsPerRate = 32.0;
  static const _maxLongPressRate = 5.0;

  final PlaybackController engine;
  final ValueNotifier<PlayerOverlayState> state;
  final ValueNotifier<Duration?> seekPreview = ValueNotifier(null);

  Timer? _hideControlsTimer;
  StreamSubscription<void>? _reversePlayback;
  StreamSubscription<void>? _resetSubscription;

  double _longPressStartRate = 1.0;
  bool _playingBeforeLongPress = false;
  bool _controlsPinned = false;
  bool _disposed = false;
  int _gestureGeneration = 0;

  PlayerOverlayState get value => state.value;
  bool get isReverseSeeking => _reversePlayback != null;
  bool get controlsPinned => _controlsPinned;
  ValueListenable<Duration?> get preview => seekPreview;

  void _onControlPolicyChanged() {
    if (_disposed) return;
    final policy = engine.controlPolicy.value;
    if (policy.rateLocked && value.doubleSpeed) {
      _stopReversePlayback();
      state.value = value.copyWith(doubleSpeed: false);
    }
    if (!policy.canControl) {
      seekPreview.value = null;
    }
  }

  void _onMediaReset() {
    if (_disposed) return;
    _gestureGeneration++;
    _stopReversePlayback();
    seekPreview.value = null;
    if (value.doubleSpeed) {
      state.value = value.copyWith(doubleSpeed: false);
    }
  }

  void setControlsVisible(bool visible) {
    if (_disposed) return;
    if (_controlsPinned) visible = true;
    if (value.controlsLocked && visible) return;
    if (value.controlsVisible != visible) {
      state.value = value.copyWith(controlsVisible: visible);
    }
    _hideControlsTimer?.cancel();
    if (visible && !_controlsPinned) {
      _hideControlsTimer = Timer(const Duration(seconds: 3), () {
        if (_disposed || seekPreview.value != null || _controlsPinned) return;
        state.value = value.copyWith(controlsVisible: false);
      });
    }
  }

  void toggleControls() => setControlsVisible(!value.controlsVisible);

  void setControlsLocked(bool locked) {
    if (_disposed || value.controlsLocked == locked) return;
    if (locked && _controlsPinned) return;
    if (locked) {
      setDoubleSpeed(false);
      seekPreview.value = null;
    }
    state.value = value.copyWith(
      controlsLocked: locked,
      controlsVisible: !locked,
    );
    setControlsVisible(!locked);
  }

  void setBrightness(double brightness) {
    final next = brightness.clamp(0.0, 1.0).toDouble();
    if (_disposed || value.brightness == next) return;
    state.value = value.copyWith(brightness: next);
  }

  void setDanmakuVisible(bool visible) {
    if (_disposed || value.showDanmaku == visible) return;
    state.value = value.copyWith(showDanmaku: visible);
  }

  void setDanmakuInputVisible(bool visible) {
    if (_disposed || value.showDanmakuInput == visible) return;
    state.value = value.copyWith(showDanmakuInput: visible);
    if (visible) setControlsVisible(false);
  }

  void resetUiDefaults() {
    if (_disposed) return;
    state.value = value.copyWith(showDanmaku: true);
  }

  /// Pins controls open for modal timeline editing (e.g. skip-segment range
  /// selection) and returns whether playback was active prior to entering edit.
  bool beginPinnedEdit() {
    final wasPlaying = value.doubleSpeed
        ? _playingBeforeLongPress
        : engine.core.value.playing;
    setDoubleSpeed(false);
    _controlsPinned = true;
    state.value = value.copyWith(controlsLocked: false, showDanmakuInput: false);
    setControlsVisible(true);
    return wasPlaying;
  }

  void endPinnedEdit() {
    if (!_controlsPinned) return;
    _controlsPinned = false;
    setControlsVisible(true);
  }

  void previewSeek(Duration? position) {
    if (_disposed || !engine.canControlPlayback || value.controlsLocked) {
      return;
    }
    if (position == null && seekPreview.value != null) setControlsVisible(true);
    seekPreview.value = position?.clamp(
      Duration.zero,
      engine.timeline.value.duration,
    );
  }

  void commitSeekPreview() {
    final target = seekPreview.value;
    if (target == null) return;
    previewSeek(null);
    unawaited(engine.seek(target));
  }

  void setDoubleSpeed(bool enabled) {
    if (_disposed ||
        engine.isRateLocked ||
        value.controlsLocked ||
        (enabled && _controlsPinned) ||
        value.doubleSpeed == enabled) {
      return;
    }
    if (enabled) {
      _gestureGeneration++;
      _longPressStartRate = engine.preferences.value.longPressSpeed.clamp(
        0.0,
        _maxLongPressRate,
      );
      _playingBeforeLongPress = engine.core.value.playing;
      state.value = value.copyWith(
        doubleSpeed: true,
        longPressRate: _longPressStartRate,
      );
      unawaited(_applyLongPressRate(_longPressStartRate));
      return;
    }

    _stopReversePlayback();
    state.value = value.copyWith(doubleSpeed: false);
    unawaited(_endLongPress(_gestureGeneration));
  }

  void updateDoubleSpeedOffset(double horizontalOffset) {
    if (_disposed || engine.isRateLocked || !value.doubleSpeed) return;
    final rate =
        (_longPressStartRate + horizontalOffset / _longPressPixelsPerRate)
            .clamp(-_maxLongPressRate, _maxLongPressRate)
            .toDouble();
    final steppedRate = (rate * 10).round() / 10;
    if (value.longPressRate == steppedRate) return;
    state.value = value.copyWith(longPressRate: steppedRate);
    unawaited(_applyLongPressRate(steppedRate));
  }

  Future<void> _applyLongPressRate(double rate) async {
    if (_disposed || !value.doubleSpeed) return;
    if (rate > 0) {
      _stopReversePlayback();
      await engine.setRate(rate, temporary: true);
      if (_playingBeforeLongPress &&
          !_disposed &&
          value.doubleSpeed &&
          value.longPressRate == rate &&
          !engine.core.value.playing) {
        await engine.play();
      }
      return;
    }

    if (rate == 0) _stopReversePlayback();
    if (engine.core.value.playing) await engine.pause();
    if (rate < 0 &&
        engine.hasPlayer &&
        _reversePlayback == null &&
        !_disposed &&
        value.doubleSpeed &&
        value.longPressRate == rate) {
      // A slow seek also consumes gesture time. Start each step at mpv's confirmed position.
      final elapsed = Stopwatch()..start();
      _reversePlayback = Stream<void>.periodic(_reverseTickInterval)
          .asyncMap((_) {
            final target =
                engine.nativePosition + elapsed.elapsed * value.longPressRate;
            elapsed.reset();
            if (target <= Duration.zero) _stopReversePlayback();
            return engine.seekRaw(target.isNegative ? Duration.zero : target);
          })
          .listen(
            null,
            cancelOnError: true,
            onError: (Object error) {
              _stopReversePlayback();
              Log.w(
                'Playback',
                'Reverse seek: ${sanitizePlaybackError(error)}',
              );
            },
          );
    }
  }

  void _stopReversePlayback() {
    _reversePlayback?.cancel();
    _reversePlayback = null;
  }

  Future<void> _endLongPress(int generation) async {
    await engine.setRate(engine.normalPlaybackRate);
    if (_disposed ||
        generation != _gestureGeneration ||
        value.doubleSpeed ||
        _controlsPinned ||
        engine.isRateLocked) {
      return;
    }
    if (_playingBeforeLongPress) {
      if (!engine.core.value.playing) await engine.play();
    } else if (engine.core.value.playing) {
      await engine.pause();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    engine.controlPolicy.removeListener(_onControlPolicyChanged);
    unawaited(_resetSubscription?.cancel());
    _hideControlsTimer?.cancel();
    _stopReversePlayback();
    seekPreview.dispose();
    state.dispose();
  }
}
