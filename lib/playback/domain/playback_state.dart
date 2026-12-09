import 'package:flutter/material.dart';

enum SkipState { idle, waiting, showingCancel, ending }

typedef PlaybackCoreState = ({
  bool loading,
  bool playing,
  bool buffering,
  String? errorMessage,
  bool hasSubtitleTracks,
  double playbackRate,
});

const PlaybackCoreState initialPlaybackCore = (
  loading: true,
  playing: false,
  buffering: false,
  errorMessage: null,
  hasSubtitleTracks: false,
  playbackRate: 1.0,
);

extension PlaybackCoreUpdates on PlaybackCoreState {
  bool get failed => errorMessage != null;

  PlaybackCoreState copyWith({
    bool? loading,
    bool? playing,
    bool? buffering,
    String? errorMessage,
    bool? hasSubtitleTracks,
    double? playbackRate,
  }) => (
    loading: loading ?? this.loading,
    playing: playing ?? this.playing,
    buffering: buffering ?? this.buffering,
    errorMessage: errorMessage ?? this.errorMessage,
    hasSubtitleTracks: hasSubtitleTracks ?? this.hasSubtitleTracks,
    playbackRate: playbackRate ?? this.playbackRate,
  );
}

typedef PlaybackTimelineState = ({
  Duration position,
  Duration duration,
  Duration buffered,
});

const emptyPlaybackTimeline = (
  position: Duration.zero,
  duration: Duration.zero,
  buffered: Duration.zero,
);

extension PlaybackTimelineUpdates on PlaybackTimelineState {
  PlaybackTimelineState copyWith({
    Duration? position,
    Duration? duration,
    Duration? buffered,
  }) => (
    position: position ?? this.position,
    duration: duration ?? this.duration,
    buffered: buffered ?? this.buffered,
  );
}

typedef PlayerOverlayState = ({
  bool controlsVisible,
  bool controlsLocked,
  bool doubleSpeed,
  double longPressRate,
  double volume,
  double brightness,
  bool showDanmaku,
  bool showDanmakuInput,
  SkipState skipState,
  String skipLabel,
  bool skipWasAutomatic,
  bool showSkipSuggestion,
});

const PlayerOverlayState initialPlayerOverlay = (
  controlsVisible: false,
  controlsLocked: false,
  doubleSpeed: false,
  longPressRate: 1.0,
  volume: 1.0,
  brightness: 0.0,
  showDanmaku: true,
  showDanmakuInput: false,
  skipState: SkipState.idle,
  skipLabel: '片头',
  skipWasAutomatic: false,
  showSkipSuggestion: false,
);

extension PlayerOverlayUpdates on PlayerOverlayState {
  PlayerOverlayState copyWith({
    bool? controlsVisible,
    bool? controlsLocked,
    bool? doubleSpeed,
    double? longPressRate,
    double? volume,
    double? brightness,
    bool? showDanmaku,
    bool? showDanmakuInput,
    SkipState? skipState,
    String? skipLabel,
    bool? skipWasAutomatic,
    bool? showSkipSuggestion,
  }) => (
    controlsVisible: controlsVisible ?? this.controlsVisible,
    controlsLocked: controlsLocked ?? this.controlsLocked,
    doubleSpeed: doubleSpeed ?? this.doubleSpeed,
    longPressRate: longPressRate ?? this.longPressRate,
    volume: volume ?? this.volume,
    brightness: brightness ?? this.brightness,
    showDanmaku: showDanmaku ?? this.showDanmaku,
    showDanmakuInput: showDanmakuInput ?? this.showDanmakuInput,
    skipState: skipState ?? this.skipState,
    skipLabel: skipLabel ?? this.skipLabel,
    skipWasAutomatic: skipWasAutomatic ?? this.skipWasAutomatic,
    showSkipSuggestion: showSkipSuggestion ?? this.showSkipSuggestion,
  );
}

enum VideoEnhancementMode {
  off,
  low,
  medium,
  high,
  ultra;

  static VideoEnhancementMode fromStorage(String? value) => switch (value) {
    'low' => low,
    'medium' => medium,
    'high' => high,
    'ultra' => ultra,
    'auto' || 'anime4kSoft' => medium,
    'anibakaClear' => low,
    'anime4kStrong' => high,
    _ => off,
  };

  String get label => switch (this) {
    off => '关闭',
    low => '低',
    medium => '中',
    high => '高',
    ultra => '超高',
  };
}

typedef PlaybackPreferences = ({
  bool rememberLastPosition,
  bool pauseInBackground,
  bool autoFullscreen,
  bool enableSkipOpEd,
  bool defaultDanmakuOff,
  double defaultPlaybackSpeed,
  double longPressSpeed,
  bool showNextEpisodeButton,
  bool enableDoubleTap,
  String doubleTapAction,
  int doubleTapSeekDuration,
  bool showSystemTime,
  VideoEnhancementMode videoEnhancementMode,
  VideoEnhancementMode lastVideoEnhancementMode,
  bool showSubtitle,
  SubtitleConfig subtitleConfig,
  BoxFit videoFit,
  String hwdecMode,
  String videoRenderer,
  bool filterHlsAds,
  bool wheelVolume,
});

const PlaybackPreferences defaultPlaybackPreferences = (
  rememberLastPosition: true,
  pauseInBackground: true,
  autoFullscreen: false,
  enableSkipOpEd: false,
  defaultDanmakuOff: false,
  defaultPlaybackSpeed: 1.0,
  longPressSpeed: 2.0,
  showNextEpisodeButton: true,
  enableDoubleTap: true,
  doubleTapAction: 'play_pause',
  doubleTapSeekDuration: 10,
  showSystemTime: false,
  videoEnhancementMode: VideoEnhancementMode.off,
  lastVideoEnhancementMode: VideoEnhancementMode.medium,
  showSubtitle: true,
  subtitleConfig: defaultSubtitleConfig,
  videoFit: BoxFit.contain,
  hwdecMode: 'auto',
  videoRenderer: 'gpu',
  filterHlsAds: false,
  wheelVolume: true,
);

const videoFitOptions = {
  BoxFit.contain: '画面',
  BoxFit.cover: '覆盖',
  BoxFit.fill: '填充',
  BoxFit.fitHeight: '高度适应',
  BoxFit.fitWidth: '宽度适应',
};

extension PlaybackPreferencesUpdates on PlaybackPreferences {
  String get videoFitDescription => videoFitOptions[videoFit] ?? '画面';

  PlaybackPreferences copyWith({
    bool? rememberLastPosition,
    bool? pauseInBackground,
    bool? autoFullscreen,
    bool? enableSkipOpEd,
    bool? defaultDanmakuOff,
    double? defaultPlaybackSpeed,
    double? longPressSpeed,
    bool? showNextEpisodeButton,
    bool? enableDoubleTap,
    String? doubleTapAction,
    int? doubleTapSeekDuration,
    bool? showSystemTime,
    VideoEnhancementMode? videoEnhancementMode,
    VideoEnhancementMode? lastVideoEnhancementMode,
    bool? showSubtitle,
    SubtitleConfig? subtitleConfig,
    BoxFit? videoFit,
    String? hwdecMode,
    String? videoRenderer,
    bool? filterHlsAds,
    bool? wheelVolume,
  }) => (
    rememberLastPosition: rememberLastPosition ?? this.rememberLastPosition,
    pauseInBackground: pauseInBackground ?? this.pauseInBackground,
    autoFullscreen: autoFullscreen ?? this.autoFullscreen,
    enableSkipOpEd: enableSkipOpEd ?? this.enableSkipOpEd,
    defaultDanmakuOff: defaultDanmakuOff ?? this.defaultDanmakuOff,
    defaultPlaybackSpeed: defaultPlaybackSpeed ?? this.defaultPlaybackSpeed,
    longPressSpeed: longPressSpeed ?? this.longPressSpeed,
    showNextEpisodeButton: showNextEpisodeButton ?? this.showNextEpisodeButton,
    enableDoubleTap: enableDoubleTap ?? this.enableDoubleTap,
    doubleTapAction: doubleTapAction ?? this.doubleTapAction,
    doubleTapSeekDuration: doubleTapSeekDuration ?? this.doubleTapSeekDuration,
    showSystemTime: showSystemTime ?? this.showSystemTime,
    videoEnhancementMode: videoEnhancementMode ?? this.videoEnhancementMode,
    lastVideoEnhancementMode:
        lastVideoEnhancementMode ?? this.lastVideoEnhancementMode,
    showSubtitle: showSubtitle ?? this.showSubtitle,
    subtitleConfig: subtitleConfig ?? this.subtitleConfig,
    videoFit: videoFit ?? this.videoFit,
    hwdecMode: hwdecMode ?? this.hwdecMode,
    videoRenderer: videoRenderer ?? this.videoRenderer,
    filterHlsAds: filterHlsAds ?? this.filterHlsAds,
    wheelVolume: wheelVolume ?? this.wheelVolume,
  );
}

typedef PlaybackMediaInfo = ({
  String title,
  String episode,
  String imageUrl,
  String logoUrl,
  int? episodeNumber,
  int totalEpisodes,
});

/// 字幕设置数据模型
typedef SubtitleConfig = ({
  double fontSize,
  double position,
  Color fontColor,
  Color backgroundColor,
  double borderWidth,
  Color borderColor,
  bool bold,
  double opacity,
  String fontFamily,
});

const SubtitleConfig defaultSubtitleConfig = (
  fontSize: 24.0,
  position: 95.0,
  fontColor: Colors.white,
  backgroundColor: Color(0x00000000),
  borderWidth: 2.0,
  borderColor: Colors.black,
  bold: false,
  opacity: 1.0,
  fontFamily: '',
);

const subtitleFonts = {
  '': '系统默认',
  'Microsoft YaHei': 'Microsoft YaHei',
  'SimHei': 'SimHei (黑体)',
  'SimSun': 'SimSun (宋体)',
  'KaiTi': 'KaiTi (楷体)',
  'FangSong': 'FangSong (仿宋)',
  'Noto Sans SC': 'Noto Sans SC',
  'Source Han Sans': 'Source Han Sans',
  'Arial': 'Arial',
  'Segoe UI': 'Segoe UI',
};

extension SubtitleConfigUpdates on SubtitleConfig {
  SubtitleConfig copyWith({
    double? fontSize,
    double? position,
    Color? fontColor,
    Color? backgroundColor,
    double? borderWidth,
    Color? borderColor,
    bool? bold,
    double? opacity,
    String? fontFamily,
  }) => (
    fontSize: fontSize ?? this.fontSize,
    position: position ?? this.position,
    fontColor: fontColor ?? this.fontColor,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    borderWidth: borderWidth ?? this.borderWidth,
    borderColor: borderColor ?? this.borderColor,
    bold: bold ?? this.bold,
    opacity: opacity ?? this.opacity,
    fontFamily: fontFamily ?? this.fontFamily,
  );

  static String _hex(Color color) =>
      color.toARGB32().toRadixString(16).padLeft(8, '0');

  Map<String, dynamic> toJson() => {
    'fontSize': fontSize,
    'position': position,
    'fontColor': _hex(fontColor),
    'backgroundColor': _hex(backgroundColor),
    'borderWidth': borderWidth,
    'borderColor': _hex(borderColor),
    'bold': bold,
    'opacity': opacity,
    'fontFamily': fontFamily,
  };
}

SubtitleConfig subtitleConfigFromJson(Map<String, dynamic> json) {
  const defaults = defaultSubtitleConfig;
  Color color(String key, Color fallback) => switch (json[key]) {
    final String hex => Color(int.parse(hex, radix: 16)),
    _ => fallback,
  };
  final font = json['fontFamily'];
  return (
    fontSize: (json['fontSize'] as num?)?.toDouble() ?? defaults.fontSize,
    position: (json['position'] as num?)?.toDouble() ?? defaults.position,
    fontColor: color('fontColor', defaults.fontColor),
    backgroundColor: color('backgroundColor', defaults.backgroundColor),
    borderWidth:
        (json['borderWidth'] as num?)?.toDouble() ?? defaults.borderWidth,
    borderColor: color('borderColor', defaults.borderColor),
    bold: json['bold'] as bool? ?? defaults.bold,
    opacity: (json['opacity'] as num?)?.toDouble() ?? defaults.opacity,
    fontFamily: subtitleFonts.containsKey(font)
        ? font as String
        : defaults.fontFamily,
  );
}
