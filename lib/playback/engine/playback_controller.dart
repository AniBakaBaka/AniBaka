import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show VideoController;
import 'package:synchronized/synchronized.dart';

import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/data/playback_settings.dart';
import 'package:baka/playback/data/skip_segments.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/engine/enhancement/animejanai_playback.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/utils/format_utils.dart';

part 'skip/playback_skipping.dart';

class PlaybackController {
  PlaybackController({this.animeJaNai, Stopwatch? danmakuClock, this._api})
    : danmaku = DanmakuController(clock: danmakuClock);

  final ApiTransport? _api;
  final AnimeJaNaiPlayback? animeJaNai;
  final DanmakuController danmaku;
  late final skips = PlaybackSkipping._(this);
  static const _timelineIntervalMs = 250;
  static const _reverseTickInterval = Duration(milliseconds: 100);
  static const _longPressPixelsPerRate = 32.0;
  static const _maxLongPressRate = 5.0;

  Player? _player;
  Duration get _nativePosition =>
      _player?.state.position ?? timeline.value.position;
  final _playerLock = Lock();
  int _mediaGeneration = 0;
  bool get canControlPlayback => !_roomConnected || _roomCanControl;
  bool get _usesSystemVolume => Platform.isAndroid || Platform.isIOS;

  final ValueNotifier<PlaybackCoreState> core = ValueNotifier(
    initialPlaybackCore,
  );
  final ValueNotifier<PlaybackTimelineState> timeline = ValueNotifier(
    emptyPlaybackTimeline,
  );
  final ValueNotifier<Duration?> seekPreview = ValueNotifier(null);
  final overlay = ValueNotifier<PlayerOverlayState>(initialPlayerOverlay);
  final ValueNotifier<PlaybackPreferences> preferences = ValueNotifier(
    defaultPlaybackPreferences,
  );
  final mediaInfo = ValueNotifier<PlaybackMediaInfo>(const (
    title: '',
    episode: '',
    imageUrl: '',
    logoUrl: '',
    episodeNumber: null,
    totalEpisodes: 0,
  ));
  final enhancement = ValueNotifier(VideoEnhancementMode.off);
  final videoOutput = ValueNotifier<VideoController?>(null);

  StreamSubscription<double>? _systemVolume;
  VoidCallback? onCompleted;
  final StreamController<Duration> _seekEvents =
      StreamController<Duration>.broadcast();

  Timer? _hideControlsTimer;
  StreamSubscription<void>? _reversePlayback;

  Completer<void>? _closing;
  bool get _disposed => _closing != null;
  final _settingsLock = Lock();
  PlaybackPreferences _persistedPreferences = defaultPlaybackPreferences;

  double _lastPlaybackRate = 1.0;
  double _longPressStartRate = 1.0;
  bool _playingBeforeLongPress = false;
  bool _inBackground = false;
  bool get _shouldPauseInBackground =>
      _inBackground && preferences.value.pauseInBackground;
  bool _roomConnected = false;
  bool _roomCanControl = true;

  Stream<Duration> get seekEvents => _seekEvents.stream;

  Future<void> initialize() => _playerLock.synchronized(_ensureInitialized);

  Future<void> _ensureInitialized() async {
    if (_disposed || _player != null) return;
    danmaku.loadSettings();
    final stored = PlaybackSettingsService.loadAll();
    var loaded = stored;
    if (Platform.isAndroid &&
        loaded.videoRenderer == mediacodecEmbedRenderer &&
        loaded.videoEnhancementMode != VideoEnhancementMode.off) {
      loaded = loaded.copyWith(videoEnhancementMode: VideoEnhancementMode.off);
      await PlaybackSettingsService.saveChanges(stored, loaded);
    }
    if (_disposed) return;
    _persistedPreferences = loaded;
    if (preferences.value == defaultPlaybackPreferences) {
      preferences.value = loaded;
    }
    overlay.value = overlay.value.copyWith(
      showDanmaku: !preferences.value.defaultDanmakuOff,
    );
    if (_usesSystemVolume) {
      _systemVolume ??= FlutterVolumeController.addListener((volume) {
        if (!_disposed) overlay.value = overlay.value.copyWith(volume: volume);
      });
    }
    if (!_disposed) await _createPlayer(preferences.value.videoRenderer);
  }

  Future<void> _createPlayer(String renderer) async {
    MediaKit.ensureInitialized();
    final player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 8 * 1024 * 1024,
        title: 'BAKA Player',
      ),
    );
    _player = player;
    try {
      if (Platform.isWindows) {
        final native = player.platform as NativePlayer;
        final shaderCache = await Instances.desktopDataDirectory(
          'cache/gpu-shaders',
        );
        if (_disposed) return;
        await native.command(['set', 'gpu-shader-cache', 'yes']);
        await native.command(['set', 'gpu-shader-cache-dir', shaderCache.path]);
        if (animeJaNai case final effects?) {
          effects.attach(NativeAnimeJaNaiPlayer(player));
          native.onLoadHooks.add(() async => effects.opened());
          native.release.add(effects.detach);
        }
      }
      if (_disposed) return;

      videoOutput.value = VideoController(
        player,
        configuration: videoControllerConfiguration(
          renderer,
          hwdecMode: preferences.value.hwdecMode,
        ),
      );
      // media_kit closes these streams in Player.dispose(). Queued events
      // from a renderer being replaced must not change the new player's state.
      void listen<T>(Stream<T> stream, void Function(T) onData) {
        stream.listen((value) {
          if (!_disposed && identical(_player, player)) onData(value);
        });
      }

      final streams = player.stream;
      listen(streams.playing, _onPlaying);
      listen(streams.position, _onPosition);
      listen(streams.duration, _onDuration);
      listen(streams.buffer, (buffered) {
        timeline.value = timeline.value.copyWith(buffered: buffered);
      });
      listen(streams.buffering, _onBuffering);
      listen(streams.error, _onError);
      listen(streams.tracks, (tracks) {
        core.value = core.value.copyWith(
          hasSubtitleTracks: tracks.subtitle.any(
            (track) => track.id != 'auto' && track.id != 'no',
          ),
        );
      });
      listen(streams.completed, (completed) {
        if (completed) onCompleted?.call();
      });
      if (Platform.isWindows) {
        listen(streams.log, (log) {
          animeJaNai?.nativeLog(log.prefix, log.level, log.text);
          if (log.prefix.startsWith('libmpv_render') &&
              (log.level == 'error' || log.level == 'fatal')) {
            Log.w(
              'VideoRenderer',
              '[${log.prefix}] ${sanitizePlaybackError(log.text)}',
            );
          }
        });
      }
      if (Platform.isAndroid) {
        await (player.platform as NativePlayer).command([
          'apply-profile',
          'fast',
        ]);
      }
      await _syncProperties(buildPlayerProperties(videoRenderer: renderer));
    } catch (_) {
      await _releasePlayer();
      rethrow;
    }
  }

  Future<void> open(
    String uri, {
    bool autoplay = true,
    Map<String, String>? httpHeaders,
    Duration? start,
  }) {
    final generation = ++_mediaGeneration;
    return _playerLock.synchronized(() async {
      if (_disposed || generation != _mediaGeneration) return;
      try {
        _resetPlaybackState();
        await _ensureInitialized();
        final player = _player;
        if (_disposed || generation != _mediaGeneration || player == null) {
          return;
        }
        // Quiesce the old pipeline while applying the new media's filters.
        // Player.open itself stops the file and clears the playlist.
        if (player.state.playing) await player.pause();
        await _configurePlayer(uri, preferences.value.defaultPlaybackSpeed);
        if (_disposed || generation != _mediaGeneration) return;
        await player.open(
          Media(uri, httpHeaders: httpHeaders, start: start),
          play: autoplay && !_shouldPauseInBackground,
        );
        if (_disposed || generation != _mediaGeneration) return;
        core.value = core.value.copyWith(loading: false);
      } catch (error) {
        if (_disposed || generation != _mediaGeneration) return;
        final safeError = sanitizePlaybackError(error);
        _setPlaybackFailed(safeError);
        throw Exception(safeError);
      }
    });
  }

  Future<void> _setNativeProperty(String name, String value) async {
    final platform = _player?.platform;
    if (platform is NativePlayer) {
      try {
        // setProperty wraps synchronous FFI even though it returns a Future.
        // Shader compilation / inference must never block Flutter's UI isolate.
        await platform.command(['set', name, value]);
      } catch (e) {
        Log.w('Player', 'setNativeProperty $name failed: $e');
      }
    }
  }

  Future<void> _applyHwdec() => _setNativeProperty(
    'hwdec',
    animeJaNai?.hwdec ??
        effectiveHwdec(
          preferences.value.hwdecMode,
          preferences.value.videoRenderer,
        ),
  );

  void _syncDanmakuActivity() {
    final state = core.value;
    if (state.playing && !state.buffering && !state.failed) {
      danmaku.resume();
    } else {
      danmaku.pause();
    }
  }

  void _onPlaying(bool playing) {
    animeJaNai?.playingChanged(playing);
    if (playing && _shouldPauseInBackground) {
      unawaited(pause(remote: true));
      return;
    }
    final current = core.value;
    if (current.playing == playing) return;
    if (!playing) _syncPosition(_nativePosition);
    core.value = current.copyWith(playing: playing);
    _syncDanmakuActivity();
  }

  void _onPosition(Duration position) {
    final current = timeline.value;
    final elapsed = position.inMilliseconds - current.position.inMilliseconds;
    // Only the moving progress bar and danmaku clock need sampling.
    if (!core.value.playing ||
        elapsed < 0 ||
        position == current.duration ||
        elapsed >= _timelineIntervalMs) {
      _syncPosition(position);
    }
    if (_reversePlayback == null) skips._onPosition(position);
  }

  void _syncPosition(Duration position, {bool reposition = false}) {
    timeline.value = timeline.value.copyWith(position: position);
    danmaku.syncTime(position, reposition: reposition);
  }

  void _onDuration(Duration duration) {
    final previous = timeline.value.duration;
    if (duration == previous) return;
    timeline.value = timeline.value.copyWith(duration: duration);
    if (duration.inMilliseconds != previous.inMilliseconds) {
      skips._onDuration(duration);
    }
  }

  void _onBuffering(bool buffering) {
    if (core.value.buffering == buffering) return;
    core.value = core.value.copyWith(buffering: buffering);
    _syncDanmakuActivity();
  }

  void _onError(String error) {
    if (animeJaNai?.ownsError(error) == true) return;
    final safeError = sanitizePlaybackError(error);
    Log.w('Playback', 'Playback error: $safeError');
    if ((_player?.state.playing ?? false) && !isFatalPlaybackError(safeError)) {
      return;
    }
    _setPlaybackFailed(safeError);
  }

  void _setPlaybackFailed(String error) {
    if (_disposed) return;
    core.value = core.value.copyWith(
      loading: false,
      buffering: false,
      errorMessage: error,
    );
    unawaited(_player?.pause());
    _syncDanmakuActivity();
  }

  void onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    final background = state != AppLifecycleState.resumed;
    if (_inBackground == background) return;
    _inBackground = background;
    if (_shouldPauseInBackground && core.value.playing) {
      unawaited(pause(remote: true));
    }
  }

  Future<void> play({bool remote = false}) async {
    if (_disposed ||
        _shouldPauseInBackground ||
        (!remote && !canControlPlayback)) {
      return;
    }
    await _player?.play();
  }

  Future<void> pause({bool remote = false}) async {
    if (_disposed || (!remote && !canControlPlayback)) return;
    animeJaNai?.userPaused();
    await _player?.pause();
  }

  Future<void> stop() {
    final generation = ++_mediaGeneration;
    return _playerLock.synchronized(() async {
      if (_disposed || generation != _mediaGeneration) return;
      _resetPlaybackState(loading: false);
      await _player?.stop();
    });
  }

  void togglePlayback() {
    final player = _player;
    if (_disposed || !canControlPlayback || player == null) return;
    if (_shouldPauseInBackground) {
      if (player.state.playing) unawaited(pause());
      return;
    }
    if (player.state.playing) animeJaNai?.userPaused();
    unawaited(player.playOrPause());
  }

  Future<void> seekBy(Duration delta) => seek(timeline.value.position + delta);

  Future<void> seek(Duration target, {bool remote = false}) =>
      _seek(target, remote: remote);

  Future<void> _seek(
    Duration target, {
    bool remote = false,
    bool fromSkip = false,
  }) async {
    if (_disposed || (!remote && !canControlPlayback)) return;
    final generation = _mediaGeneration;
    // Calibration seeks move the video for inspection, not watch progress.
    // Capture this before awaiting the native seek: editing can end meanwhile.
    final previewingSelection = skips.selection.value != null;
    final position = target.clamp(Duration.zero, timeline.value.duration);
    if (!fromSkip) {
      skips._onSeek(position);
    }
    final resumeAfterSeek = _player?.state.completed == true;
    _syncPosition(position, reposition: true);
    await _player?.seek(position);
    if (_disposed || generation != _mediaGeneration) return;
    if (resumeAfterSeek && !previewingSelection) {
      await play(remote: remote);
    }
    if (!previewingSelection && !_disposed && generation == _mediaGeneration) {
      _seekEvents.add(position);
    }
  }

  Future<void> setRate(double rate, {bool roomCorrection = false}) async {
    if (_disposed || (_roomConnected && !roomCorrection)) return;
    final normalized = rate.isFinite && rate > 0 ? rate : 1.0;
    if (core.value.playbackRate == normalized &&
        (_player == null || _player!.state.rate == normalized)) {
      return;
    }
    core.value = core.value.copyWith(playbackRate: normalized);
    danmaku.playbackRate = normalized;
    await _player?.setRate(normalized);
  }

  void setDoubleSpeed(bool enabled) {
    if (_disposed ||
        _roomConnected ||
        overlay.value.controlsLocked ||
        (enabled && skips.selection.value != null) ||
        overlay.value.doubleSpeed == enabled) {
      return;
    }
    if (enabled) {
      _lastPlaybackRate = core.value.playbackRate;
      _longPressStartRate = preferences.value.longPressSpeed.clamp(
        0.0,
        _maxLongPressRate,
      );
      _playingBeforeLongPress = core.value.playing;
      overlay.value = overlay.value.copyWith(
        doubleSpeed: true,
        longPressRate: _longPressStartRate,
      );
      _applyLongPressRate(_longPressStartRate);
      return;
    }

    _stopReversePlayback();
    overlay.value = overlay.value.copyWith(doubleSpeed: false);
    _endLongPress();
  }

  void updateDoubleSpeedOffset(double horizontalOffset) {
    if (_disposed || _roomConnected || !overlay.value.doubleSpeed) return;
    final rate =
        (_longPressStartRate + horizontalOffset / _longPressPixelsPerRate)
            .clamp(-_maxLongPressRate, _maxLongPressRate)
            .toDouble();
    final steppedRate = (rate * 10).round() / 10;
    if (overlay.value.longPressRate == steppedRate) return;
    overlay.value = overlay.value.copyWith(longPressRate: steppedRate);
    _applyLongPressRate(steppedRate);
  }

  Future<void> configureWatchParty({
    required bool connected,
    required bool canControl,
  }) async {
    if (_disposed || (!connected && !_roomConnected)) return;
    if (connected && !_roomConnected && !overlay.value.doubleSpeed) {
      _lastPlaybackRate = core.value.playbackRate;
    }
    final rate = connected ? 1.0 : _lastPlaybackRate;
    _roomConnected = connected;
    _roomCanControl = canControl;
    if (connected && overlay.value.doubleSpeed) {
      _stopReversePlayback();
      overlay.value = overlay.value.copyWith(doubleSpeed: false);
    }
    skips._updateSuggestion();
    if (!canControlPlayback) {
      seekPreview.value = null;
      skips.cancelEdit(restorePlayback: false);
      skips.dismiss();
    }
    if (core.value.playbackRate != rate) {
      await setRate(rate, roomCorrection: true);
    }
  }

  Future<void> _applyLongPressRate(double rate) async {
    if (_disposed || !overlay.value.doubleSpeed) return;
    if (rate > 0) {
      _stopReversePlayback();
      await setRate(rate);
      if (_playingBeforeLongPress &&
          overlay.value.doubleSpeed &&
          overlay.value.longPressRate == rate &&
          !core.value.playing) {
        await play();
      }
      return;
    }

    if (rate == 0) _stopReversePlayback();
    if (core.value.playing) await pause();
    final player = _player;
    if (rate < 0 &&
        player != null &&
        _reversePlayback == null &&
        !_disposed &&
        overlay.value.doubleSpeed &&
        overlay.value.longPressRate == rate) {
      // A slow seek also consumes gesture time. Start each step at mpv's confirmed position.
      final elapsed = Stopwatch()..start();
      _reversePlayback = Stream<void>.periodic(_reverseTickInterval)
          .asyncMap((_) {
            final target =
                player.state.position +
                elapsed.elapsed * overlay.value.longPressRate;
            elapsed.reset();
            if (target <= Duration.zero) _stopReversePlayback();
            return player.seek(target.isNegative ? Duration.zero : target);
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

  Future<void> _endLongPress() async {
    final generation = _mediaGeneration;
    await setRate(_lastPlaybackRate);
    if (_disposed ||
        generation != _mediaGeneration ||
        overlay.value.doubleSpeed ||
        skips.selection.value != null ||
        _roomConnected) {
      return;
    }
    if (_playingBeforeLongPress) {
      if (!core.value.playing) await play();
    } else if (core.value.playing) {
      await pause();
    }
  }

  void previewSeek(Duration? position) {
    if (_disposed || !canControlPlayback || overlay.value.controlsLocked) {
      return;
    }
    if (position == null && seekPreview.value != null) setControlsVisible(true);
    seekPreview.value = position?.clamp(Duration.zero, timeline.value.duration);
  }

  void commitSeekPreview() {
    final target = seekPreview.value;
    if (target == null) return;
    previewSeek(null);
    unawaited(seek(target));
  }

  void setControlsVisible(bool visible) {
    if (_disposed) return;
    if (skips.selection.value != null) visible = true;
    if (overlay.value.controlsLocked && visible) return;
    if (overlay.value.controlsVisible != visible) {
      overlay.value = overlay.value.copyWith(controlsVisible: visible);
    }
    _hideControlsTimer?.cancel();
    if (visible && skips.selection.value == null) {
      _hideControlsTimer = Timer(const Duration(seconds: 3), () {
        if (_disposed || seekPreview.value != null) return;
        overlay.value = overlay.value.copyWith(controlsVisible: false);
      });
    }
  }

  void toggleControls() => setControlsVisible(!overlay.value.controlsVisible);

  void setControlsLocked(bool locked) {
    if (_disposed || overlay.value.controlsLocked == locked) return;
    if (locked && skips.selection.value != null) return;
    if (locked) {
      setDoubleSpeed(false);
      seekPreview.value = null;
    }
    overlay.value = overlay.value.copyWith(
      controlsLocked: locked,
      controlsVisible: !locked,
    );
    setControlsVisible(!locked);
  }

  Future<void> setVolume(double value) async {
    final next = value.clamp(0.0, 1.0);
    if (_disposed || overlay.value.volume == next) return;
    overlay.value = overlay.value.copyWith(volume: next);
    if (_usesSystemVolume) {
      await Future.wait([
        if (FlutterVolumeController.showSystemUI)
          FlutterVolumeController.updateShowSystemUI(false),
        FlutterVolumeController.setVolume(next),
      ]);
    } else {
      await _player?.setVolume(next * 100);
    }
  }

  void setBrightness(double value) {
    final next = value.clamp(0.0, 1.0);
    if (_disposed || overlay.value.brightness == next) return;
    overlay.value = overlay.value.copyWith(brightness: next);
  }

  void setDanmakuVisible(bool visible) {
    if (overlay.value.showDanmaku == visible) return;
    overlay.value = overlay.value.copyWith(showDanmaku: visible);
  }

  void setDanmakuInputVisible(bool visible) {
    if (overlay.value.showDanmakuInput == visible) return;
    overlay.value = overlay.value.copyWith(showDanmakuInput: visible);
    if (visible) setControlsVisible(false);
  }

  Future<void> updatePreferences(
    PlaybackPreferences next, {
    bool persist = true,
  }) async {
    if (_disposed) return;
    final previous = preferences.value;
    final hwdec = PlaybackSettingsService.normalizeHwdecMode(next.hwdecMode);
    if (hwdec != next.hwdecMode) next = next.copyWith(hwdecMode: hwdec);
    if (Platform.isAndroid) {
      final rendererChanged = previous.videoRenderer != next.videoRenderer;
      final enhancementChanged =
          previous.videoEnhancementMode != next.videoEnhancementMode;
      if (rendererChanged &&
          next.videoRenderer == mediacodecEmbedRenderer &&
          next.videoEnhancementMode != VideoEnhancementMode.off) {
        next = next.copyWith(videoEnhancementMode: VideoEnhancementMode.off);
      } else if (enhancementChanged &&
          next.videoEnhancementMode != VideoEnhancementMode.off &&
          next.videoRenderer == mediacodecEmbedRenderer) {
        next = next.copyWith(videoRenderer: 'gpu');
      }
    }
    await Future.wait<void>([
      if (persist)
        _settingsLock.synchronized(() async {
          await PlaybackSettingsService.saveChanges(
            _persistedPreferences,
            next,
          );
          _persistedPreferences = next;
        }),
      if (previous != next) _applyPreferences(previous, next),
    ]);
    if (!_disposed && previous.filterHlsAds != next.filterHlsAds) {
      await onHlsAdFilterChanged?.call(next.filterHlsAds);
    }
  }

  Future<void> _applyPreferences(
    PlaybackPreferences previous,
    PlaybackPreferences next,
  ) async {
    preferences.value = next;
    skips._updateSuggestion();
    if (previous.enableSkipOpEd && !next.enableSkipOpEd) {
      skips._clearPrompt();
    }

    final rendererChanged = previous.videoRenderer != next.videoRenderer;
    if (Platform.isAndroid && rendererChanged) {
      await _rebuildForRenderer(next.videoRenderer);
    } else {
      if (previous.videoEnhancementMode != next.videoEnhancementMode) {
        await _playerLock.synchronized(_syncVideoEnhancement);
      }
      if (previous.hwdecMode != next.hwdecMode) await _applyHwdec();
      if (rendererChanged) {
        await _syncProperties(
          buildRendererSwitchProperties(renderer: next.videoRenderer),
        );
      }
    }
  }

  /// 切换去广告时由播放会话重新准备当前媒体。
  Future<void> Function(bool enabled)? onHlsAdFilterChanged;

  Future<bool> toggleVideoEnhancement() async {
    final current = preferences.value;
    final enabling = current.videoEnhancementMode == VideoEnhancementMode.off;
    await setVideoEnhancementMode(
      enabling ? current.lastVideoEnhancementMode : VideoEnhancementMode.off,
    );
    return enabling;
  }

  Future<void> setVideoEnhancementMode(VideoEnhancementMode mode) async {
    final current = preferences.value;
    if (current.videoEnhancementMode == mode) return;
    await updatePreferences(
      current.copyWith(
        videoEnhancementMode: mode,
        lastVideoEnhancementMode: mode == VideoEnhancementMode.off
            ? current.videoEnhancementMode
            : mode,
      ),
    );
  }

  Future<void> updateSubtitleConfig(SubtitleConfig config) =>
      updatePreferences(preferences.value.copyWith(subtitleConfig: config));

  Future<void> toggleSubtitle() => updatePreferences(
    preferences.value.copyWith(showSubtitle: !preferences.value.showSubtitle),
  );

  Future<Map<String, String>> loadTechnicalInfo() async {
    final player = _player;
    if (player == null || _disposed) return const {};
    final properties = await readNativePlaybackProperties(player);
    if (_disposed || !identical(player, _player)) return const {};
    final state = player.state;
    return {
      ...properties,
      'width': ?state.videoParams.w?.toString(),
      'height': ?state.videoParams.h?.toString(),
      'audio-channels': ?state.audioParams.channelCount?.toString(),
      'renderer-profile': preferences.value.videoRenderer,
      'enhancement': enhancement.value == VideoEnhancementMode.off
          ? '关闭'
          : 'Anime4K · ${enhancement.value.label}',
    };
  }

  Future<void> resetPreferences() {
    const defaults = defaultPlaybackPreferences;
    overlay.value = overlay.value.copyWith(showDanmaku: true);
    return updatePreferences(defaults);
  }

  Future<void> _configurePlayer(String? mediaUri, double rate) async {
    await _syncProperties(
      buildMediaProperties(
        mediaUri,
        lowMemoryMode: PlaybackSettingsService.getLowMemoryMode(),
      ),
    );
    await _syncVideoEnhancement();
    if (Platform.isWindows) {
      await animeJaNai?.configure();
      await _applyHwdec();
    }
    await setRate(rate);
  }

  Future<void> _syncProperties(Map<String, String> properties) async {
    for (final entry in properties.entries) {
      await _setNativeProperty(entry.key, entry.value);
    }
  }

  Future<void> _rebuildForRenderer(String renderer) {
    final generation = _mediaGeneration;
    return _playerLock.synchronized(() async {
      final player = _player;
      if (_disposed ||
          player == null ||
          renderer != preferences.value.videoRenderer) {
        return;
      }
      final wasPlaying = player.state.playing;
      final position = player.state.position;
      final media = player.state.playlist.medias.firstOrNull;
      final subtitleTrack = player.state.track.subtitle;
      final audioTrack = player.state.track.audio;
      final rate = core.value.playbackRate;
      final context = skips.context;

      await _releasePlayer();
      if (_disposed) return;
      await _createPlayer(renderer);
      if (_disposed || generation != _mediaGeneration) return;
      final newPlayer = _player!;
      _resetPlaybackState(loading: media != null);
      await _configurePlayer(media?.uri, rate);
      if (_disposed || generation != _mediaGeneration) return;

      if (media != null) {
        await newPlayer.open(
          media.copyWith(start: position),
          play: wasPlaying && !_shouldPauseInBackground,
        );
        if (_disposed || generation != _mediaGeneration) return;
        if (audioTrack.id != 'auto') {
          try {
            await newPlayer.setAudioTrack(audioTrack);
          } catch (_) {}
        }
        skips.setContext(context);
        if (subtitleTrack.id != 'auto') {
          try {
            await newPlayer.setSubtitleTrack(subtitleTrack);
          } catch (_) {}
        }
        if (_disposed || generation != _mediaGeneration) return;
        core.value = core.value.copyWith(loading: false);
      }
    });
  }

  Future<void> _syncVideoEnhancement() async {
    if (_disposed || _player == null) return;
    final settings = preferences.value;
    final directOutput =
        Platform.isAndroid && settings.videoRenderer == mediacodecEmbedRenderer;
    final mode = directOutput
        ? VideoEnhancementMode.off
        : settings.videoEnhancementMode;
    await _syncProperties({
      if (Platform.isAndroid && mode != VideoEnhancementMode.off)
        'fbo-format': 'rgba16f',
      'glsl-shaders': anime4kShaderPath(mode),
      if (Platform.isAndroid && mode == VideoEnhancementMode.off)
        'fbo-format': 'rgba8',
    });
    if (!_disposed) enhancement.value = mode;
  }

  void _resetPlaybackState({bool loading = true}) {
    animeJaNai?.beginMedia();
    skips.setContext(null);
    _stopReversePlayback();
    enhancement.value = VideoEnhancementMode.off;
    core.value = initialPlaybackCore.copyWith(
      loading: loading,
      playbackRate: core.value.playbackRate,
    );
    danmaku.pause();
    timeline.value = emptyPlaybackTimeline;
    danmaku.syncTime(Duration.zero, reposition: true);
    seekPreview.value = null;
    if (overlay.value.doubleSpeed) {
      overlay.value = overlay.value.copyWith(doubleSpeed: false);
    }
  }

  Future<void> _releasePlayer() async {
    _stopReversePlayback();
    final player = _player;
    _player = null;
    videoOutput.value = null;
    await player?.dispose();
  }

  Future<void> dispose() {
    if (_closing case final closing?) return closing.future;
    final closing = _closing = Completer<void>();
    closing.complete(_dispose());
    return closing.future;
  }

  Future<void> _dispose() async {
    danmaku.dispose();
    skips._dispose();
    _hideControlsTimer?.cancel();
    _stopReversePlayback();
    try {
      await Future.wait<void>([
        ?_systemVolume?.cancel(),
        _playerLock
            .synchronized(_releasePlayer)
            .whenComplete(() => animeJaNai?.dispose()),
        if (_usesSystemVolume && !FlutterVolumeController.showSystemUI)
          FlutterVolumeController.updateShowSystemUI(true),
        _seekEvents.close(),
      ]);
    } finally {
      core.dispose();
      timeline.dispose();
      seekPreview.dispose();
      overlay.dispose();
      await _settingsLock.synchronized(preferences.dispose);
      mediaInfo.dispose();
      enhancement.dispose();
      videoOutput.dispose();
    }
  }
}
