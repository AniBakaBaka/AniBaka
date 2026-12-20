import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/playback_state.dart';

/// 播放器设置持久化服务
class PlaybackSettingsService {
  PlaybackSettingsService._();

  static const _subtitleSettingsKey = 'subtitle_settings';

  static const _defaultDanmakuOffKey = 'player_defaultDanmakuOff';
  static const _defaultPlaybackSpeedKey = 'player_defaultPlaybackSpeed';
  static const _clearCacheOnExitKey = 'app_clearCacheOnExit';
  static const _lowMemoryModeKey = 'app_lowMemoryMode';
  static const _rememberLastPositionKey = 'player_rememberLastPosition';
  static const _pauseInBackgroundKey = 'player_pauseInBackground';
  static const _autoFullscreenKey = 'player_autoFullscreen';
  static const _enableSkipOpEdKey = 'player_enableSkipOpEd';
  static const _longPressSpeedKey = 'player_longPressSpeed';
  static const _showNextEpisodeButtonKey = 'player_showNextEpisodeButton';
  static const _enableDoubleTapKey = 'player_enableDoubleTap';
  static const _doubleTapActionKey = 'player_doubleTapAction';
  static const _doubleTapSeekDurationKey = 'player_doubleTapSeekDuration';
  static const _showSystemTimeKey = 'player_showSystemTime';
  static const _videoEnhancementModeKey = 'player_videoEnhancementMode';
  static const _lastVideoEnhancementModeKey = 'player_lastVideoEnhancementMode';
  static const _showSubtitleKey = 'player_showSubtitle';
  static const _hwdecModeKey = 'player_hwdecMode';
  static const _videoRendererKey = 'player_videoRenderer';
  static const _filterHlsAdsKey = 'player_filterHlsAds';
  static const _wheelVolumeKey = 'player_wheelVolume';

  static const _tvHwdecModeLabels = <String, String>{
    'auto-safe': '安全模式',
    'mediacodec-copy': '硬解复制',
    'no': '软件解码',
  };

  static const hwdecModeLabels = {'auto': '自动', ..._tvHwdecModeLabels};

  static const doubleTapActionLabels = <String, String>{
    'seek': '快进快退',
    'play_pause': '播放暂停',
  };

  static Map<String, String> get hwdecModeLabelsForPlatform =>
      Instances.isTV ? _tvHwdecModeLabels : hwdecModeLabels;

  static final videoRendererLabelsForPlatform =
      Map<String, String>.unmodifiable({
        'gpu': 'gpu',
        'gpu-next': 'gpu-next',
        if (Platform.isAndroid) 'mediacodec_embed': 'mediacodec_embed',
      });

  static const _defaults = defaultPlaybackPreferences;
  static const playerSpeedOptions = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
    2.5,
    3.0,
  ];
  static const playbackSpeedOptions = [...playerSpeedOptions, 4.0];

  static final playerSpeedOptionLabels = Map<double, String>.unmodifiable({
    for (final speed in playerSpeedOptions) speed: formatPlaybackSpeed(speed),
  });

  static final playbackSpeedOptionLabels = Map<double, String>.unmodifiable({
    for (final speed in playbackSpeedOptions) speed: formatPlaybackSpeed(speed),
  });

  static final _speedLabelTrim = RegExp(r'\.?0+$');

  static String normalizeHwdecMode(String? mode) {
    if (mode != null && hwdecModeLabelsForPlatform.containsKey(mode)) {
      return mode;
    }
    return Instances.isTV ? 'mediacodec-copy' : 'auto';
  }

  static String normalizeVideoRenderer(String? renderer, {bool? android}) {
    final isAndroid = android ?? Platform.isAndroid;
    return switch (renderer) {
      'quality' || 'gpu-next' => 'gpu-next',
      'mediacodec_embed' when isAndroid => 'mediacodec_embed',
      _ => 'gpu',
    };
  }

  static double normalizePlaybackSpeed(double? speed) =>
      (speed != null && playbackSpeedOptions.contains(speed))
      ? speed
      : _defaults.defaultPlaybackSpeed;

  static String formatPlaybackSpeed(double speed) =>
      '${speed.toStringAsFixed(2).replaceFirst(_speedLabelTrim, '')}x';

  static bool getClearCacheOnExit() =>
      Instances.sp.getBool(_clearCacheOnExitKey) ?? false;

  static Future<void> setClearCacheOnExit(bool value) =>
      Instances.sp.setBool(_clearCacheOnExitKey, value);

  static bool getLowMemoryMode() =>
      Instances.sp.getBool(_lowMemoryModeKey) ?? false;

  /// 未设置时遵循视频源默认值；用户明确关闭时覆盖规则的自动开启。
  static bool? getFilterHlsAdsOverride() =>
      Instances.sp.getBool(_filterHlsAdsKey);

  static const lowMemoryImageCount = 80;
  static const lowMemoryImageBytes = 32 * 1024 * 1024;
  static int? _normalImageCount;
  static int? _normalImageBytes;

  static void applyLowMemoryMode(bool enabled) {
    final cache = PaintingBinding.instance.imageCache;
    _normalImageCount ??= cache.maximumSize;
    _normalImageBytes ??= cache.maximumSizeBytes;
    cache.maximumSize = enabled ? lowMemoryImageCount : _normalImageCount!;
    cache.maximumSizeBytes = enabled ? lowMemoryImageBytes : _normalImageBytes!;
  }

  static Future<void> setLowMemoryMode(bool value) async {
    await Instances.sp.setBool(_lowMemoryModeKey, value);
    applyLowMemoryMode(value);
  }

  static PlaybackPreferences loadAll() {
    final sp = Instances.sp;
    var subtitles = defaultSubtitleConfig;
    if (sp.get(_subtitleSettingsKey) case final String raw) {
      try {
        subtitles = subtitleConfigFromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      } catch (error) {
        Log.w('Playback', '字幕设置无法读取，已使用默认值', error);
      }
    }
    final storedMode = sp.getString(_videoEnhancementModeKey);
    final lastEnhancementMode =
        [
              sp.getString(_lastVideoEnhancementModeKey),
              storedMode,
              sp.getString('player_anime4KLevel'),
            ]
            .map(VideoEnhancementMode.fromStorage)
            .firstWhere(
              (mode) => mode != VideoEnhancementMode.off,
              orElse: () => _defaults.lastVideoEnhancementMode,
            );
    final enhancementMode =
        storedMode == null && sp.getBool('player_enableAnime4K') == true
        ? lastEnhancementMode
        : VideoEnhancementMode.fromStorage(storedMode);

    return _defaults.copyWith(
      rememberLastPosition: sp.getBool(_rememberLastPositionKey),
      pauseInBackground: sp.getBool(_pauseInBackgroundKey),
      autoFullscreen: sp.getBool(_autoFullscreenKey),
      enableSkipOpEd: sp.getBool(_enableSkipOpEdKey),
      defaultDanmakuOff: sp.getBool(_defaultDanmakuOffKey),
      defaultPlaybackSpeed: normalizePlaybackSpeed(
        sp.getDouble(_defaultPlaybackSpeedKey),
      ),
      longPressSpeed: sp.getDouble(_longPressSpeedKey),
      showNextEpisodeButton: sp.getBool(_showNextEpisodeButtonKey),
      enableDoubleTap: sp.getBool(_enableDoubleTapKey),
      doubleTapAction: sp.getString(_doubleTapActionKey),
      doubleTapSeekDuration: sp.getInt(_doubleTapSeekDurationKey),
      showSystemTime: sp.getBool(_showSystemTimeKey),
      videoEnhancementMode: enhancementMode,
      lastVideoEnhancementMode: lastEnhancementMode,
      showSubtitle: sp.getBool(_showSubtitleKey),
      subtitleConfig: subtitles,
      hwdecMode: normalizeHwdecMode(sp.getString(_hwdecModeKey)),
      videoRenderer: normalizeVideoRenderer(sp.getString(_videoRendererKey)),
      filterHlsAds: sp.getBool(_filterHlsAdsKey),
      wheelVolume: sp.getBool(_wheelVolumeKey) ?? Instances.isDesktopPlatform,
    );
  }

  static Map<String, Object> _storedValues(PlaybackPreferences settings) => {
    _rememberLastPositionKey: settings.rememberLastPosition,
    _autoFullscreenKey: settings.autoFullscreen,
    _pauseInBackgroundKey: settings.pauseInBackground,
    _enableSkipOpEdKey: settings.enableSkipOpEd,
    _defaultDanmakuOffKey: settings.defaultDanmakuOff,
    _defaultPlaybackSpeedKey: settings.defaultPlaybackSpeed,
    _longPressSpeedKey: settings.longPressSpeed,
    _showNextEpisodeButtonKey: settings.showNextEpisodeButton,
    _enableDoubleTapKey: settings.enableDoubleTap,
    _doubleTapActionKey: settings.doubleTapAction,
    _doubleTapSeekDurationKey: settings.doubleTapSeekDuration,
    _showSystemTimeKey: settings.showSystemTime,
    _videoEnhancementModeKey: settings.videoEnhancementMode.name,
    _showSubtitleKey: settings.showSubtitle,
    _hwdecModeKey: settings.hwdecMode,
    _videoRendererKey: settings.videoRenderer,
    _filterHlsAdsKey: settings.filterHlsAds,
    _wheelVolumeKey: settings.wheelVolume,
    _subtitleSettingsKey: settings.subtitleConfig,
  };

  static Future<void> saveChanges(
    PlaybackPreferences previous,
    PlaybackPreferences next,
  ) async {
    if (previous == next) return;
    final sp = Instances.sp;
    final before = _storedValues(previous);
    await Future.wait([
      // The previous level may exist only in legacy settings or in the active mode.
      if (previous.videoEnhancementMode != next.videoEnhancementMode ||
          previous.lastVideoEnhancementMode != next.lastVideoEnhancementMode)
        sp.setString(
          _lastVideoEnhancementModeKey,
          next.lastVideoEnhancementMode.name,
        ),
      for (final MapEntry(:key, :value) in _storedValues(next).entries)
        if (before[key] != value)
          switch (value) {
            final bool v => sp.setBool(key, v),
            final int v => sp.setInt(key, v),
            final double v => sp.setDouble(key, v),
            final String v => sp.setString(key, v),
            final SubtitleConfig v => sp.setString(key, jsonEncode(v.toJson())),
            _ => throw StateError('Unsupported playback setting: $key'),
          },
    ]);
  }
}
