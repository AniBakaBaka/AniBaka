import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show VideoController;
import 'package:synchronized/synchronized.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/playback/engine/native_player_hook.dart';
import 'package:baka/playback/engine/playback_settings.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/utils/format_utils.dart';

/// Pure media playback engine wrapping `media_kit` / `libmpv`.
///
/// Owns decoder lifecycle, transport controls, audio volume output, technical
/// preferences and backend hooks. UI overlay state, danmaku, skip segments,
/// watch party and OS media sessions attach unidirectionally from outside.
class PlaybackController {
  PlaybackController({this.nativeHook});

  final NativePlayerHook? nativeHook;
  static const _timelineIntervalMs = 250;
  static const _systemVolumeEchoWindow = Duration(milliseconds: 300);

  Player? _player;
  final _playerLock = Lock();
  int _mediaGeneration = 0;

  bool get hasPlayer => _player != null;
  bool get isDisposed => _disposed;
  Duration get nativePosition =>
      _player?.state.position ?? timeline.value.position;
  bool get canControlPlayback => controlPolicy.value.canControl;
  bool get isRateLocked => controlPolicy.value.rateLocked;
  double get normalPlaybackRate => _normalPlaybackRate;
  bool get _usesSystemVolume => Platform.isAndroid || Platform.isIOS;

  final ValueNotifier<PlaybackCoreState> core = ValueNotifier(
    initialPlaybackCore,
  );
  final ValueNotifier<PlaybackTimelineState> timeline = ValueNotifier(
    emptyPlaybackTimeline,
  );
  final ValueNotifier<double> volume = ValueNotifier(1.0);
  final ValueNotifier<PlaybackControlPolicy> controlPolicy = ValueNotifier(
    defaultPlaybackControlPolicy,
  );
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
  double? _lastSystemVolume;
  double _lastMpvVolume = 100.0;
  int _systemVolumeWritesInFlight = 0;
  Timer? _systemVolumeEchoTimer;

  VoidCallback? onCompleted;

  /// 切换去广告时由播放会话重新准备当前媒体。
  Future<void> Function(bool enabled)? onHlsAdFilterChanged;

  final StreamController<Duration> _seekEvents =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _seekStarted =
      StreamController<Duration>.broadcast(sync: true);
  final StreamController<void> _mediaResets =
      StreamController<void>.broadcast(sync: true);

  Completer<void>? _closing;
  bool get _disposed => _closing != null;
  final _settingsLock = Lock();
  PlaybackPreferences _persistedPreferences = defaultPlaybackPreferences;

  double _normalPlaybackRate = 1.0;
  bool _inBackground = false;
  bool get _shouldPauseInBackground =>
      _inBackground && preferences.value.pauseInBackground;

  /// Fires after a user-facing seek completes (for progress persistence / sync).
  Stream<Duration> get seekEvents => _seekEvents.stream;

  /// Fires synchronously right before a seek moves the timeline.
  Stream<Duration> get seekStarted => _seekStarted.stream;

  /// Fires synchronously when media state is reset for a new open or stop.
  Stream<void> get mediaResets => _mediaResets.stream;

  Future<void> initialize() => _playerLock.synchronized(_ensureInitialized);

  Future<void> _ensureInitialized() async {
    if (_disposed || _player != null) return;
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
    if (_usesSystemVolume) {
      _systemVolume ??= FlutterVolumeController.addListener(_onSystemVolume);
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
        nativeHook?.onAttach(player);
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
          nativeHook?.onNativeLog(log.prefix, log.level, log.text);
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
      _lastMpvVolume = 100.0;
      final initialMpvVolume = resolvePlayerVolume(
        volume.value,
        usesSystemVolume: _usesSystemVolume,
      ).mpvVolume;
      if (initialMpvVolume != 100.0) {
        await _applyMpvVolume(initialMpvVolume, player: player);
      }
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
    nativeHook?.hwdecOverride ??
        effectiveHwdec(
          preferences.value.hwdecMode,
          preferences.value.videoRenderer,
        ),
  );

  void _onPlaying(bool playing) {
    nativeHook?.onPlayingChanged(playing);
    if (playing && _shouldPauseInBackground) {
      unawaited(pause(remote: true));
      return;
    }
    final current = core.value;
    if (current.playing == playing) return;
    if (!playing) _syncPosition(nativePosition);
    core.value = current.copyWith(playing: playing);
  }

  void _onPosition(Duration position) {
    final current = timeline.value;
    final elapsed = position.inMilliseconds - current.position.inMilliseconds;
    // Only the moving progress bar and synced overlays need sampling.
    if (!core.value.playing ||
        elapsed < 0 ||
        position == current.duration ||
        elapsed >= _timelineIntervalMs) {
      _syncPosition(position);
    }
  }

  void _syncPosition(Duration position) {
    timeline.value = timeline.value.copyWith(position: position);
  }

  void _onDuration(Duration duration) {
    if (duration == timeline.value.duration) return;
    timeline.value = timeline.value.copyWith(duration: duration);
  }

  void _onBuffering(bool buffering) {
    if (core.value.buffering == buffering) return;
    core.value = core.value.copyWith(buffering: buffering);
  }

  void _onError(String error) {
    if (nativeHook?.ownsError(error) == true) return;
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
    nativeHook?.onUserPause();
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
    if (player.state.playing) nativeHook?.onUserPause();
    unawaited(player.playOrPause());
  }

  Future<void> seekBy(Duration delta) => seek(timeline.value.position + delta);

  Future<void> seek(
    Duration target, {
    bool remote = false,
    bool recordProgress = true,
  }) async {
    if (_disposed || (!remote && !canControlPlayback)) return;
    final generation = _mediaGeneration;
    final position = target.clamp(Duration.zero, timeline.value.duration);
    _seekStarted.add(position);
    final resumeAfterSeek = _player?.state.completed == true;
    _syncPosition(position);
    await _player?.seek(position);
    if (_disposed || generation != _mediaGeneration) return;
    if (resumeAfterSeek && recordProgress) {
      await play(remote: remote);
    }
    if (recordProgress && !_disposed && generation == _mediaGeneration) {
      _seekEvents.add(position);
    }
  }

  /// Low-level seek for continuous gesture scrubbing (e.g. reverse playback).
  Future<void> seekRaw(Duration target) async {
    if (_disposed || !canControlPlayback) return;
    await _player?.seek(target.isNegative ? Duration.zero : target);
  }

  Future<void> setRate(
    double rate, {
    bool force = false,
    bool temporary = false,
  }) async {
    if (_disposed || (isRateLocked && !force)) return;
    final normalized = rate.isFinite && rate > 0 ? rate : 1.0;
    if (!temporary && !isRateLocked) {
      _normalPlaybackRate = normalized;
    }
    if (core.value.playbackRate == normalized &&
        (_player == null || _player!.state.rate == normalized)) {
      return;
    }
    core.value = core.value.copyWith(playbackRate: normalized);
    await _player?.setRate(normalized);
  }

  /// Applies external control/rate restrictions (e.g. synchronized watch rooms)
  /// without coupling the media engine to the caller's domain.
  Future<void> setControlPolicy({
    required bool canControl,
    bool rateLocked = false,
  }) async {
    if (_disposed) return;
    final previous = controlPolicy.value;
    final next = (canControl: canControl, rateLocked: rateLocked);
    if (previous == next && (!rateLocked || core.value.playbackRate == 1.0)) {
      return;
    }
    controlPolicy.value = next;
    final targetRate = rateLocked ? 1.0 : _normalPlaybackRate;
    if ((rateLocked || previous.rateLocked) &&
        core.value.playbackRate != targetRate) {
      await setRate(targetRate, force: true, temporary: true);
    }
  }

  void _onSystemVolume(double systemLevel) {
    if (_disposed) return;
    final system = systemLevel.clamp(0.0, 1.0).toDouble();
    if (_systemVolumeWritesInFlight > 0 || _systemVolumeEchoTimer != null) {
      return;
    }
    _lastSystemVolume = system;
    final current = volume.value;
    if (current > 1.0) {
      // 系统音量仍处于满格时保留软件增益；用户按实体音量减键时退出增益。
      if (system >= 1.0 - 1e-6) return;
      volume.value = system;
      unawaited(_applyMpvVolume(100.0));
      return;
    }
    if (current != system) {
      volume.value = system;
    }
  }

  Future<void> setVolume(double value) async {
    final next = value.clamp(0.0, maxPlayerVolume).toDouble();
    if (_disposed || volume.value == next) return;
    volume.value = next;
    final resolved = resolvePlayerVolume(
      next,
      usesSystemVolume: _usesSystemVolume,
    );
    await Future.wait([
      if (resolved.systemVolume case final system?
          when _lastSystemVolume != system)
        _applySystemVolume(system),
      _applyMpvVolume(resolved.mpvVolume),
    ]);
  }

  Future<void> _applySystemVolume(double system) async {
    _lastSystemVolume = system;
    _systemVolumeWritesInFlight++;
    _systemVolumeEchoTimer?.cancel();
    _systemVolumeEchoTimer = null;
    try {
      await Future.wait([
        if (FlutterVolumeController.showSystemUI)
          FlutterVolumeController.updateShowSystemUI(false),
        FlutterVolumeController.setVolume(system),
      ]);
    } on PlatformException catch (error) {
      _lastSystemVolume = null;
      Log.w('Player', '调整系统音量失败: ${error.message ?? error}');
    } finally {
      _systemVolumeWritesInFlight--;
      if (!_disposed && _systemVolumeWritesInFlight == 0) {
        _systemVolumeEchoTimer = Timer(_systemVolumeEchoWindow, () {
          _systemVolumeEchoTimer = null;
        });
      }
    }
  }

  Future<void> _applyMpvVolume(double mpvLevel, {Player? player}) async {
    final target = player ?? _player;
    if (_disposed || target == null) return;
    if (player == null && _lastMpvVolume == mpvLevel) return;
    _lastMpvVolume = mpvLevel;
    await target.setVolume(mpvLevel);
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

  Future<void> resetPreferences() =>
      updatePreferences(defaultPlaybackPreferences);

  Future<void> _configurePlayer(String? mediaUri, double rate) async {
    await _syncProperties(
      buildMediaProperties(
        mediaUri,
        lowMemoryMode: PlaybackSettingsService.getLowMemoryMode(),
      ),
    );
    await _syncVideoEnhancement();
    if (Platform.isWindows) {
      await nativeHook?.onConfigure();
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

      await _releasePlayer();
      if (_disposed) return;
      await _createPlayer(renderer);
      if (_disposed || generation != _mediaGeneration) return;
      final newPlayer = _player!;
      _resetPlaybackState(loading: media != null, notifyReset: false);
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

  void _resetPlaybackState({bool loading = true, bool notifyReset = true}) {
    nativeHook?.onBeginMedia();
    enhancement.value = VideoEnhancementMode.off;
    core.value = initialPlaybackCore.copyWith(
      loading: loading,
      playbackRate: core.value.playbackRate,
    );
    if (notifyReset) _mediaResets.add(null);
    timeline.value = emptyPlaybackTimeline;
  }

  Future<void> _releasePlayer() async {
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
    _systemVolumeEchoTimer?.cancel();
    _systemVolumeEchoTimer = null;
    try {
      await Future.wait<void>([
        ?_systemVolume?.cancel(),
        _playerLock
            .synchronized(_releasePlayer)
            .whenComplete(() => nativeHook?.dispose()),
        if (_usesSystemVolume && !FlutterVolumeController.showSystemUI)
          FlutterVolumeController.updateShowSystemUI(true),
        _seekEvents.close(),
        _seekStarted.close(),
        _mediaResets.close(),
      ]);
    } finally {
      core.dispose();
      timeline.dispose();
      volume.dispose();
      controlPolicy.dispose();
      await _settingsLock.synchronized(preferences.dispose);
      mediaInfo.dispose();
      enhancement.dispose();
      videoOutput.dispose();
    }
  }
}
