import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'package:baka/core/api_transport.dart' show decodeJson;
import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/features/danmaku/danmaku_item.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/utils/substring_matcher.dart';

/// 弹幕设置项的统一取值范围（持久化校验、移动端/桌面端面板及 TV 面板共用）。
abstract final class DanmakuSettingBounds {
  static const double minFontSize = 10;
  static const double maxFontSize = 36;
  static const double minOpacity = 0.1;
  static const double maxOpacity = 1.0;
  static const double minArea = 0.1;
  static const double maxArea = 1.0;
  static const double minDuration = 5;
  static const double maxDuration = 15;
  static const double minStrokeWidth = 0;
  static const double maxStrokeWidth = 5;
}

/// 当前播放器的弹幕时间轴、显示选项和视图订阅。
class DanmakuController extends ChangeNotifier {
  DanmakuController({Stopwatch? clock}) : _elapsed = clock ?? Stopwatch();

  static const String _settingsKey = 'danmaku_settings';
  static const String _blockWordsKey = 'danmaku_block_words';
  static const String _blockRepeatKey = 'danmaku_block_repeat';
  static const String _blockColorKey = 'danmaku_block_color';

  Future<void> saveOption() => Instances.sp.setString(
    _settingsKey,
    jsonEncode({
      'fontSize': option.fontSize,
      'fontFamily': option.fontFamily,
      'area': option.area,
      'opacity': option.opacity,
      'duration': option.duration,
      'hideTop': option.hideTop,
      'hideBottom': option.hideBottom,
      'hideScroll': option.hideScroll,
      'strokeWidth': option.strokeWidth,
    }),
  );

  Future<void> editSettings(VoidCallback edit) {
    final before = option;
    final words = blockWords;
    final repeat = blockRepeat;
    final color = blockColor;
    edit();
    final sp = Instances.sp;
    return Future.wait<void>([
      if (option != before) saveOption(),
      if (blockWords != words)
        sp.setString(_blockWordsKey, jsonEncode(blockWords)),
      if (blockRepeat != repeat) sp.setBool(_blockRepeatKey, blockRepeat),
      if (blockColor != color) sp.setBool(_blockColorKey, blockColor),
    ]);
  }

  Future<void> resetSettings() => editSettings(() {
    updateOption(DanmakuOption(fontSize: DanmakuOption.defaultFontSize));
    blockWords = const [];
    blockRepeat = false;
    blockColor = false;
  });

  void loadSettings() {
    final preferences = Instances.sp;
    T read<T>(String key, T fallback) {
      if (preferences.get(key) case final String raw) {
        try {
          return decodeJson<T>(raw);
        } on FormatException {
          Log.w('Danmaku', '无法读取弹幕设置 $key');
        }
      }
      return fallback;
    }

    final settings = read(_settingsKey, const <String, dynamic>{});
    double number(String key, double fallback, double min, double max) {
      final value = toDouble(settings[key]);
      return value != null && value.isFinite ? value.clamp(min, max) : fallback;
    }

    blockWords = read(_blockWordsKey, const <dynamic>[]).whereType<String>();
    blockRepeat = preferences.get(_blockRepeatKey) == true;
    blockColor = preferences.get(_blockColorKey) == true;
    final font = settings['fontFamily'];
    updateOption(
      DanmakuOption(
        fontSize: number(
          'fontSize',
          DanmakuOption.defaultFontSize,
          DanmakuSettingBounds.minFontSize,
          DanmakuSettingBounds.maxFontSize,
        ),
        fontFamily: AppFonts.normalizeFont(font is String ? font : null),
        area: number('area', 1, 0, DanmakuSettingBounds.maxArea),
        opacity: number('opacity', 1, 0, DanmakuSettingBounds.maxOpacity),
        duration: number(
          'duration',
          8,
          DanmakuSettingBounds.minDuration,
          DanmakuSettingBounds.maxDuration,
        ),
        hideTop: settings['hideTop'] == true,
        hideBottom: settings['hideBottom'] == true,
        hideScroll: settings['hideScroll'] == true,
        strokeWidth: number(
          'strokeWidth',
          2,
          DanmakuSettingBounds.minStrokeWidth,
          DanmakuSettingBounds.maxStrokeWidth,
        ),
      ),
    );
  }

  // Copy only when views attach/detach. Dispatch keeps its snapshot even if a
  // listener changes membership during a callback.
  List<DanmakuListener> _listeners = const [];

  final Stopwatch _elapsed;
  Duration _anchor = Duration.zero;
  Duration _offset = Duration.zero;
  double _playbackRate = 1.0;
  bool blockRepeat = false;
  bool blockColor = false;
  List<String> _blockWords = const [];
  SubstringMatcher? _blockMatcher;

  List<String> get blockWords => _blockWords;
  set blockWords(Iterable<String> words) {
    _blockWords = List.unmodifiable(words.where((word) => word.isNotEmpty));
    _blockMatcher = _blockWords.isEmpty ? null : SubstringMatcher(_blockWords);
  }

  void addBlockWord(String word) {
    if (_blockWords.contains(word)) return;
    blockWords = _blockWords.followedBy([word]);
  }

  void removeBlockWord(String word) {
    blockWords = _blockWords.where((value) => value != word);
  }

  List<DanmakuItem> _items = const [];
  bool _disposed = false;
  SourceOperation? _load;
  PlaybackController? _player;
  Duration _lastSyncedPosition = Duration.zero;
  StreamSubscription<Duration>? _seekStartedSub;
  StreamSubscription<void>? _mediaResetSub;

  void attachPlayer(PlaybackController controller) {
    if (identical(_player, controller)) return;
    detachPlayer();
    loadSettings();
    _player = controller;
    _lastSyncedPosition = controller.timeline.value.position;
    controller.core.addListener(_onPlayerCoreChanged);
    controller.timeline.addListener(_onPlayerTimelineChanged);
    _seekStartedSub = controller.seekStarted.listen(_onPlayerSeekStarted);
    _mediaResetSub = controller.mediaResets.listen((_) => _onPlayerMediaReset());
    _onPlayerCoreChanged();
    syncTime(_lastSyncedPosition, reposition: true);
  }

  void detachPlayer([PlaybackController? owner]) {
    final controller = _player;
    if (controller == null ||
        (owner != null && !identical(owner, controller))) {
      return;
    }
    controller.core.removeListener(_onPlayerCoreChanged);
    controller.timeline.removeListener(_onPlayerTimelineChanged);
    unawaited(_seekStartedSub?.cancel());
    unawaited(_mediaResetSub?.cancel());
    _seekStartedSub = null;
    _mediaResetSub = null;
    _player = null;
    pause();
  }

  void _onPlayerCoreChanged() {
    final controller = _player;
    if (_disposed || controller == null) return;
    final core = controller.core.value;
    playbackRate = core.playbackRate;
    if (core.playing && !core.buffering && !core.failed) {
      resume();
    } else {
      pause();
    }
  }

  void _onPlayerTimelineChanged() {
    final controller = _player;
    if (_disposed || controller == null) return;
    final pos = controller.timeline.value.position;
    if (pos == _lastSyncedPosition) return;
    _lastSyncedPosition = pos;
    syncTime(pos);
  }

  void _onPlayerSeekStarted(Duration position) {
    if (_disposed) return;
    _lastSyncedPosition = position;
    syncTime(position, reposition: true);
  }

  void _onPlayerMediaReset() {
    if (_disposed) return;
    _lastSyncedPosition = Duration.zero;
    pause();
    syncTime(Duration.zero, reposition: true);
  }

  bool get loading => _load != null;
  String get loadStatus => loading ? '正在加载弹幕…' : '${items.length} 条弹幕';

  /// Discard results after a media replacement, manual association or disposal.
  /// Background failures stay quiet and do not interrupt playback.
  Future<bool> load(
    Future<List<DanmakuItem>> Function(SourceOperation token) fetch, {
    SourceOperation? cancelToken,
  }) async {
    if (_disposed) return false;
    final wasLoading = loading;
    _load?.cancel();
    final token = _load = SourceOperation(parent: cancelToken);
    final detach = SourceOperation.current?.onCancel(token.cancel);
    if (!wasLoading) notifyListeners();
    try {
      final items = await token.run(() => fetch(token));
      if (token.isCancelled) return false;
      _items = items;
      _notifyTime(position, reposition: true);
      return true;
    } catch (error) {
      if (!token.isCancelled && error is! http.RequestAbortedException) {
        Log.w('Danmaku', '获取弹幕失败: $error');
      }
      return false;
    } finally {
      detach?.call();
      token.close();
      if (identical(_load, token)) {
        _load = null;
        notifyListeners();
      }
    }
  }

  final _options = ValueNotifier(
    DanmakuOption(fontSize: DanmakuOption.defaultFontSize),
  );

  double get timeOffset =>
      _offset.inMicroseconds / Duration.microsecondsPerSecond;
  Duration get _mediaPosition => _anchor + _elapsed.elapsed * _playbackRate;
  Duration get position => _mediaPosition - _offset;
  bool get running => _elapsed.isRunning;
  double get playbackRate => _playbackRate;
  ValueListenable<DanmakuOption> get options => _options;
  DanmakuOption get option => _options.value;
  List<DanmakuItem> get items => _items;

  void setTimeOffset(double offsetInSeconds) {
    final offset = Duration(
      microseconds: (offsetInSeconds * Duration.microsecondsPerSecond).round(),
    );
    if (_offset == offset) return;
    _offset = offset;
    _notifyTime(position, reposition: true);
    notifyListeners();
  }

  set playbackRate(double value) {
    final rate = value.isFinite && value > 0 ? value : 1.0;
    if (_playbackRate == rate) return;
    _anchor = _mediaPosition;
    _elapsed.reset();
    _playbackRate = rate;
    _notifyTime(_anchor - _offset);
  }

  void syncTime(Duration mediaPosition, {bool reposition = false}) {
    final backwards = mediaPosition < _anchor;
    _anchor = mediaPosition;
    _elapsed.reset();
    _notifyTime(mediaPosition - _offset, reposition: reposition || backwards);
  }

  void _notifyTime(Duration position, {bool reposition = false}) {
    for (final listener in _listeners) {
      listener.onDanmakuTimeSync(position, reposition: reposition);
    }
  }

  void addItem(DanmakuItem item) {
    for (final listener in _listeners) {
      listener.onDanmakuInject(item);
    }
  }

  void pause() {
    if (!running) return;
    _elapsed.stop();
    _notifyTime(position);
  }

  void resume() {
    if (running) return;
    _elapsed.start();
    _notifyTime(position);
  }

  void reset() {
    _load?.cancel();
    _load = null;
    _items = const [];
    _notifyTime(position, reposition: true);
    notifyListeners();
  }

  void updateOption(DanmakuOption option) {
    final old = _options.value;
    _options.value = option;
    for (final listener in _listeners) {
      listener.onDanmakuOptionChanged(option, old);
    }
  }

  bool isBlocked(String text) => _blockMatcher?.matches(text) ?? false;

  bool isColorBlocked(Color color) =>
      blockColor && color.toARGB32() != Colors.white.toARGB32();

  void attach(DanmakuListener listener) {
    if (_listeners.contains(listener)) return;
    _listeners = [..._listeners, listener];
    listener.onDanmakuTimeSync(position, reposition: true);
  }

  void detach(DanmakuListener listener) {
    _listeners = [..._listeners]..remove(listener);
  }

  @override
  void dispose() {
    _disposed = true;
    detachPlayer();
    _elapsed.stop();
    _load?.cancel();
    _load = null;
    _listeners = const [];
    _items = const [];
    _blockWords = const [];
    _blockMatcher = null;
    _options.dispose();
    super.dispose();
  }
}

abstract interface class DanmakuListener {
  void onDanmakuTimeSync(Duration position, {bool reposition = false});
  void onDanmakuInject(DanmakuItem item);
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous);
}

class DanmakuOption {
  final double fontSize;
  final String fontFamily;
  final double area;
  final double duration;
  final double opacity;
  final bool hideTop;
  final bool hideBottom;
  final bool hideScroll;
  final double strokeWidth;

  static double get defaultFontSize {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
        return 14.0;
      default:
        return 22.0;
    }
  }

  const DanmakuOption({
    this.fontSize = 14,
    this.fontFamily = AppFonts.defaultFont,
    this.area = 1.0,
    this.duration = 8,
    this.opacity = 1.0,
    this.hideBottom = false,
    this.hideScroll = false,
    this.hideTop = false,
    this.strokeWidth = 2.0,
  });

  DanmakuOption copyWith({
    double? fontSize,
    String? fontFamily,
    double? area,
    double? duration,
    double? opacity,
    bool? hideTop,
    bool? hideBottom,
    bool? hideScroll,
    double? strokeWidth,
  }) {
    return DanmakuOption(
      area: area ?? this.area,
      fontSize: fontSize ?? this.fontSize,
      fontFamily: fontFamily ?? this.fontFamily,
      duration: duration ?? this.duration,
      opacity: opacity ?? this.opacity,
      hideTop: hideTop ?? this.hideTop,
      hideBottom: hideBottom ?? this.hideBottom,
      hideScroll: hideScroll ?? this.hideScroll,
      strokeWidth: strokeWidth ?? this.strokeWidth,
    );
  }
}
