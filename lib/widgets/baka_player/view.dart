import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:baka/widgets/settings/video_enhancement_settings.dart';
import 'package:baka/services/playback/animejanai_playback.dart';
import 'package:baka/services/playback/dlss_global_playback.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/playback_state.dart';
import 'package:baka/models/skip_selection.dart';
import 'package:baka/models/subtitle_config.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:flutter/services.dart';
import 'package:fullscreen_window/fullscreen_window.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/widgets/danmaku/view.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/player/skip_selection_controls.dart';
import 'controller.dart';
import 'package:ios_orientation/ios_orientation.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'widgets/bottom_control.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/pages/setting/danmaku_settings_page.dart';
import 'package:baka/pages/setting/subtitle_settings_page.dart';
import 'widgets/danmaku_input_overlay.dart';
import 'widgets/player_dialogs.dart';
import 'widgets/player_indicators.dart';
import 'widgets/player_info_hud.dart';
import 'widgets/player_prompts.dart';

const _seekStep = Duration(seconds: 10);
const _indicatorDuration = Duration(milliseconds: 800);
const _volumeStep = 0.05;
const _verticalGestureSensitivity = 2.0;

enum _VerticalControl { none, brightness, volume }

class BakaPlayer extends StatefulWidget {
  const BakaPlayer({
    required this.controller,
    this.full = false,
    this.canSearchSource = false,
    this.headerControl,
    this.onPickEpisode,
    this.danmakuEnabled = false,
    this.hasNextEpisode = false,
    this.onNextEpisode,
    this.onFullScreenChanged,
    this.showPlaybackError = true,
    this.showPrompts = true,
    this.onAiRepair,
    super.key,
  });

  final PlaybackController controller;
  final Widget? headerControl;
  final VoidCallback? onPickEpisode;
  final bool danmakuEnabled;
  final bool full;
  final bool canSearchSource;
  final bool hasNextEpisode;
  final VoidCallback? onNextEpisode;
  final ValueChanged<bool>? onFullScreenChanged;
  final bool showPlaybackError;
  final bool showPrompts;
  final VoidCallback? onAiRepair;

  @override
  State<BakaPlayer> createState() => _BakaPlayerState();
}

class _BakaPlayerState extends State<BakaPlayer> {
  final _videoCaptureKey = GlobalKey();

  Future<Uint8List?> _captureVideoFrame() async {
    // Capture Flutter's video texture. mpv's software screenshot fallback can
    // omit GPU shaders and color adjustments and cannot serve as a visual A/B.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) throw StateError('播放器已关闭');
    final boundary = _videoCaptureKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) throw StateError('当前视频画面不可用');
    final frame = await boundary.toImage(
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    try {
      final data = await frame.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      frame.dispose();
    }
  }

  final _feedback = ValueNotifier((
    control: _VerticalControl.none,
    seekSeconds: 0,
  ));
  Timer? _feedbackTimer;
  Timer? _doubleSpeedTimer;
  bool _fullscreenRouteActive = false;
  double _doubleTapX = 0;
  double _horizontalSeekScale = 0;
  double _verticalLevel = 0;
  double _verticalScale = 0;
  _VerticalControl _verticalControl = _VerticalControl.none;
  bool _verticalFrameScheduled = false;
  bool _autoFullscreenTriggered = false;
  bool _showPlayerInfoHud = false;
  bool _cursorHidden = false;
  Timer? _cursorHideTimer;
  DateTime? _lastCursorWake;

  // 设备类型判断 - 在 dispose 时需要用到但无法访问 context
  bool _isTablet = false;
  bool get _canAdjustScreenBrightness =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  /// 触发全屏 - UI 状态切换由 view 负责
  Future<void> _triggerFullScreen() async {
    if (!widget.full) {
      if (_fullscreenRouteActive) return;
      setState(() => _fullscreenRouteActive = true);
      try {
        if (Platform.isWindows) await FullScreenWindow.setFullScreen(true);
        if (!mounted) return;
        widget.onFullScreenChanged?.call(true);
        await Navigator.of(context).push(
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            allowSnapshotting: false,
            pageBuilder: (_, _, _) => Scaffold(
              backgroundColor: Colors.black,
              body: BakaPlayer(
                controller: widget.controller,
                full: true,
                headerControl: widget.headerControl,
                danmakuEnabled: widget.danmakuEnabled,
                onPickEpisode: widget.onPickEpisode,
                canSearchSource: widget.canSearchSource,
                hasNextEpisode: widget.hasNextEpisode,
                onNextEpisode: widget.onNextEpisode,
                onFullScreenChanged: widget.onFullScreenChanged,
                showPlaybackError: widget.showPlaybackError,
                showPrompts: widget.showPrompts,
                onAiRepair: widget.onAiRepair,
              ),
            ),
          ),
        );
      } finally {
        if (mounted) {
          setState(() => _fullscreenRouteActive = false);
          widget.onFullScreenChanged?.call(false);
        }
      }
    } else {
      Navigator.pop(context);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.full) _applyFullScreenMode();
    if (_canAdjustScreenBrightness && (!widget.full || Instances.isTV)) {
      unawaited(_readBrightness());
    }
    _revealCursor();
    widget.controller.core.addListener(_maybeAutoEnterFullscreen);
    _maybeAutoEnterFullscreen();
  }

  /// 全屏时鼠标静止一会儿就藏起来，一动就回来。
  void _revealCursor() {
    if (!widget.full || !Instances.isDesktopPlatform) return;
    if (_cursorHidden) setState(() => _cursorHidden = false);
    final now = DateTime.now();
    final last = _lastCursorWake;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 200)) {
      return;
    }
    _lastCursorWake = now;
    _cursorHideTimer?.cancel();
    _cursorHideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _cursorHidden = true);
    });
  }

  void _maybeAutoEnterFullscreen() {
    if (widget.full ||
        _autoFullscreenTriggered ||
        !widget.controller.core.value.playing ||
        !widget.controller.preferences.value.autoFullscreen) {
      return;
    }
    _autoFullscreenTriggered = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _triggerFullScreen();
    });
  }

  @override
  void didUpdateWidget(covariant BakaPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.core.removeListener(_maybeAutoEnterFullscreen);
      widget.controller.core.addListener(_maybeAutoEnterFullscreen);
      _autoFullscreenTriggered = false;
      _maybeAutoEnterFullscreen();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 在 didChangeDependencies 中判断设备类型，
    // 因为 dispose 时无法安全使用 MediaQuery，所以缓存到变量中
    final shortestSide = MediaQuery.sizeOf(context).shortestSide;
    _isTablet = shortestSide >= 600;
  }

  /// 应用全屏模式
  void _applyFullScreenMode() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    if (Platform.isIOS) {
      IosOrientation().setOrientation(OrientationIOS.landscapeLeft);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    }
  }

  Future<void> _readBrightness() async {
    try {
      final brightness = await ScreenBrightness().application;
      if (mounted) widget.controller.setBrightness(brightness);
    } on PlatformException catch (error) {
      debugPrint('读取屏幕亮度失败: ${error.message}');
    }
  }

  Future<void> _setVerticalLevel(_VerticalControl control, double value) async {
    if (control == _VerticalControl.brightness && !_canAdjustScreenBrightness) {
      return;
    }
    final normalized = (value.clamp(0.0, 1.0).toDouble() * 100).round() / 100;
    final current = control == _VerticalControl.volume
        ? widget.controller.overlay.value.volume
        : widget.controller.overlay.value.brightness;
    _showFeedback(control: control);
    if (current == normalized) return;

    try {
      if (control == _VerticalControl.volume) {
        await widget.controller.setVolume(normalized);
      } else {
        widget.controller.setBrightness(normalized);
        await ScreenBrightness().setApplicationScreenBrightness(normalized);
      }
    } on PlatformException catch (error) {
      debugPrint('调整播放设备失败: ${error.message}');
    }
  }

  @override
  void dispose() {
    widget.controller.core.removeListener(_maybeAutoEnterFullscreen);
    _feedbackTimer?.cancel();
    _doubleSpeedTimer?.cancel();
    _cursorHideTimer?.cancel();
    _feedback.dispose();

    if (widget.full) {
      if (Platform.isWindows) {
        unawaited(FullScreenWindow.setFullScreen(false));
      }

      if (Instances.isTV) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
      }

      // 缓存 didChangeDependencies 中计算的 _isTablet 值，
      // 因为 MediaQuery 在 dispose 时 context 已失效无法使用
      if (Platform.isIOS) {
        if (_isTablet || Instances.isTV) {
          IosOrientation().setOrientation(OrientationIOS.landscapeLeft);
        } else {
          IosOrientation().setOrientation(OrientationIOS.portraitUp);
        }
      } else {
        if (_isTablet || Instances.isTV) {
          SystemChrome.setPreferredOrientations([
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
        } else {
          SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
        }
      }
    } else if (_canAdjustScreenBrightness) {
      unawaited(ScreenBrightness().resetApplicationScreenBrightness());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The fullscreen route owns the video and overlays while it is open.
    if (_fullscreenRouteActive) {
      return const ColoredBox(color: Colors.black, child: SizedBox.expand());
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide =
            Instances.isTV ||
            ((Instances.isDesktopPlatform || _isTablet) &&
                constraints.maxWidth >= 720);

        final player = Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            RepaintBoundary(
              key: _videoCaptureKey,
              child: _buildVideoPlayer(constraints.biggest),
            ),
            PlayerLoadingIndicator(controller: widget.controller),
            PlayerToastIndicators(controller: widget.controller),
            Positioned.fill(
              child: ValueListenableBuilder(
                valueListenable: _feedback,
                builder: (context, feedback, _) => Stack(
                  fit: StackFit.expand,
                  children: [
                    PlayerVolumeBrightnessIndicators(
                      controller: widget.controller,
                      volumeVisible:
                          feedback.control == _VerticalControl.volume,
                      brightnessVisible:
                          feedback.control == _VerticalControl.brightness,
                    ),
                    PlayerSeekIndicator(seconds: feedback.seekSeconds),
                  ],
                ),
              ),
            ),
            _buildDanmaku(),
            _buildGestureDetector(),
            _buildControlsOverlay(isWide),
            _buildLockButton(),
            _buildPlayerInfoHud(isWide),
            PlayerErrorIndicator(
              controller: widget.controller,
              canSearchSource: widget.canSearchSource,
              onSearch: _navigateToSearch,
              show: widget.showPlaybackError,
              onAiRepair: widget.onAiRepair,
            ),
            _buildDanmakuInputOverlay(),
          ],
        );
        // 滚轮监听挂在整棵树的顶层。
        return MouseRegion(
          cursor: _cursorHidden ? SystemMouseCursors.none : MouseCursor.defer,
          onHover: (_) => _revealCursor(),
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerSignal: _handlePointerSignal,
            onPointerDown: (_) => _revealCursor(),
            onPointerCancel: (_) => widget.controller.previewSeek(null),
            child: player,
          ),
        );
      },
    );
  }

  Widget _buildPlayerInfoHud(bool isWide) {
    return Positioned(
      left: isWide ? 28 : 12,
      top: 0,
      bottom: 0,
      child: Center(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          reverseDuration: const Duration(milliseconds: 200),
          transitionBuilder: (child, animation) {
            final slide =
                Tween<Offset>(
                  begin: const Offset(-0.2, 0),
                  end: Offset.zero,
                ).animate(
                  CurvedAnimation(
                    parent: animation,
                    curve: Curves.easeOutCubic,
                  ),
                );
            return FadeTransition(
              opacity: animation,
              child: SlideTransition(position: slide, child: child),
            );
          },
          child: _showPlayerInfoHud
              ? PlayerInfoHud(
                  key: const ValueKey('player_info_hud'),
                  controller: widget.controller,
                  onClose: () => setState(() => _showPlayerInfoHud = false),
                )
              : const SizedBox.shrink(key: ValueKey('player_info_hud_empty')),
        ),
      ),
    );
  }

  Widget _buildDanmakuInputOverlay() {
    return ValueSelector<PlayerOverlayState, bool>(
      valueListenable: widget.controller.overlay,
      select: (state) => state.showDanmakuInput,
      builder: (context, visible) {
        if (!visible) {
          return const SizedBox.shrink();
        }

        return DanmakuInputOverlay(
          controller: widget.controller,
          onSend: (text, color, type) {
            showSnackBar('\u53d1\u5c04\u6210\u529f');
            widget.controller.danmakuController.addItem(
              DanmakuItem(
                text,
                time: widget.controller.timeline.value.position.inMilliseconds,
                type: type,
                color: color,
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildVideoPlayer(Size size) {
    return ValueListenableBuilder<VideoController?>(
      valueListenable: widget.controller.videoController,
      builder: (context, videoController, _) {
        if (videoController == null) {
          return const Center(
            child: SizedBox(
              height: 32,
              width: 32,
              child: CircularProgressIndicator(color: Colors.white),
            ),
          );
        }
        return Stack(
          key: ObjectKey(videoController),
          fit: StackFit.expand,
          children: [
            ValueSelector<PlaybackPreferences, BoxFit>(
              valueListenable: widget.controller.preferences,
              select: (state) => state.videoFit,
              builder: (context, fit) =>
                  ValueSelector<VideoEnhancementState, FilterQuality>(
                    valueListenable: widget.controller.enhancement,
                    select: (state) => Platform.isAndroid && state.enabled
                        ? FilterQuality.medium
                        : FilterQuality.low,
                    builder: (context, quality) => Video(
                      controller: videoController,
                      fit: fit,
                      controls: NoVideoControls,
                      pauseUponEnteringBackgroundMode: false,
                      resumeUponEnteringForegroundMode: false,
                      filterQuality: quality,
                      subtitleViewConfiguration:
                          const SubtitleViewConfiguration(visible: false),
                    ),
                  ),
            ),
            ValueSelector<PlaybackPreferences, SubtitleConfig?>(
              valueListenable: widget.controller.preferences,
              select: (state) =>
                  state.showSubtitle ? state.subtitleConfig : null,
              builder: (context, cfg) {
                if (cfg == null) return const SizedBox.shrink();
                final player = videoController.player;
                final scaler = TextScaler.linear(
                  math.sqrt(
                    (size.width * size.height / (1920 * 1080)).clamp(0, 1),
                  ),
                );
                final style = TextStyle(
                  height: 1.5,
                  fontSize: cfg.fontSize,
                  fontFamily: cfg.fontFamily.isEmpty ? null : cfg.fontFamily,
                  letterSpacing: 0.5,
                  color: cfg.fontColor.withValues(
                    alpha: cfg.fontColor.a * cfg.opacity,
                  ),
                  fontWeight: cfg.bold ? FontWeight.w700 : FontWeight.w500,
                  backgroundColor: cfg.backgroundColor,
                  shadows: [
                    if (cfg.borderWidth > 0)
                      Shadow(
                        blurRadius: cfg.borderWidth * 2,
                        color: cfg.borderColor,
                        offset: const Offset(0, 1),
                      ),
                  ],
                );
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: Align(
                    alignment: Alignment(0, cfg.position / 50 - 1),
                    child: StreamBuilder<List<String>>(
                      stream: player.stream.subtitle,
                      initialData: player.state.subtitle,
                      builder: (context, snapshot) => Text(
                        snapshot.requireData
                            .where((line) => line.trim().isNotEmpty)
                            .join('\n'),
                        textAlign: TextAlign.center,
                        textScaler: scaler,
                        style: style,
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildDanmaku() {
    if (!widget.danmakuEnabled ||
        (!widget.full && !Instances.isDesktopPlatform)) {
      return const SizedBox.shrink();
    }
    return ValueSelector<PlayerOverlayState, bool>(
      valueListenable: widget.controller.overlay,
      select: (state) => state.showDanmaku,
      builder: (context, visible) => visible
          ? Positioned.fill(
              top: 10,
              child: RepaintBoundary(
                child: DanmakuView(
                  controller: widget.controller.danmakuController,
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  Widget _buildGestureDetector() {
    final controller = widget.controller;
    return Positioned.fill(
      left: 16,
      top: 25,
      right: 15,
      bottom: 15,
      child: ValueSelector<PlayerOverlayState, bool>(
        valueListenable: controller.overlay,
        select: (state) => state.controlsLocked,
        builder: (context, locked) => AbsorbPointer(
          absorbing: locked,
          child: Focus(
            onFocusChange: (focused) {
              if (!focused) _releaseSpeedKey();
            },
            autofocus: !Instances.isTV,
            onKeyEvent: (node, event) {
              if (Instances.isTV && controller.skipSelection.value == null) {
                return KeyEventResult.ignored;
              }
              if (locked && event.logicalKey != LogicalKeyboardKey.escape) {
                _releaseSpeedKey();
                return KeyEventResult.ignored;
              }
              return _handleKeyEvent(event);
            },
            child: GestureDetector(
              onTap: controller.toggleControls,
              onDoubleTapDown: (details) =>
                  _doubleTapX = details.localPosition.dx,
              onDoubleTap: () =>
                  _handleDoubleTap(_doubleTapX, context.size!.width),
              onLongPressStart: (_) => controller.setDoubleSpeed(true),
              onLongPressMoveUpdate: (details) => controller
                  .updateDoubleSpeedOffset(details.offsetFromOrigin.dx),
              onLongPressEnd: (_) => controller.setDoubleSpeed(false),
              onLongPressCancel: () => controller.setDoubleSpeed(false),
              onHorizontalDragStart: (_) =>
                  _handleHorizontalDragStart(context.size!.width),
              onHorizontalDragUpdate: _handleHorizontalDragUpdate,
              onHorizontalDragEnd: (_) => controller.commitSeekPreview(),
              onHorizontalDragCancel: () => controller.previewSeek(null),
              onVerticalDragStart: (details) =>
                  _handleVerticalDragStart(details, context.size!),
              onVerticalDragUpdate: _handleVerticalDragUpdate,
              onVerticalDragEnd: (_) => _endVerticalDrag(),
              onVerticalDragCancel: _endVerticalDrag,
            ),
          ),
        ),
      ),
    );
  }

  /// 滚轮上下调音量；只在桌面端且用户开启时生效。
  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final controller = widget.controller;
    if (!controller.preferences.value.wheelVolume ||
        controller.overlay.value.controlsLocked) {
      return;
    }
    if (!Instances.isDesktopPlatform || Instances.isTV) return;
    final delta = event.scrollDelta.dy;
    if (delta == 0) return;
    _setVerticalLevel(
      _VerticalControl.volume,
      controller.overlay.value.volume +
          (delta > 0 ? -_volumeStep : _volumeStep),
    );
  }

  void _handleDoubleTap(double x, double width) {
    final controller = widget.controller;
    final preferences = controller.preferences.value;
    if (!preferences.enableDoubleTap || !controller.canControlPlayback) return;

    final section = width / 3;
    if (preferences.doubleTapAction == 'play_pause' ||
        (x >= section && x < section * 2)) {
      widget.controller.togglePlayback();
      return;
    }

    final direction = x < section ? -1 : 1;
    final step = preferences.doubleTapSeekDuration;
    final seconds = direction * step;
    final previous = _feedback.value.seekSeconds;
    _showFeedback(
      seekSeconds: previous.sign == direction ? previous + seconds : seconds,
    );
    unawaited(
      controller.seek(
        controller.timeline.value.position + Duration(seconds: seconds),
      ),
    );
  }

  void _showFeedback({
    _VerticalControl control = _VerticalControl.none,
    int seekSeconds = 0,
  }) {
    _feedback.value = (control: control, seekSeconds: seekSeconds);
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(_indicatorDuration, () {
      _feedback.value = (control: _VerticalControl.none, seekSeconds: 0);
    });
  }

  void _releaseSpeedKey() {
    if (_doubleSpeedTimer == null) return;
    _doubleSpeedTimer!.cancel();
    _doubleSpeedTimer = null;
    widget.controller.setDoubleSpeed(false);
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    final controller = widget.controller;

    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (controller.skipSelection.value != null) {
          if (!controller.skipSelection.value!.saving) {
            controller.cancelSkipSelection();
          }
          return KeyEventResult.handled;
        }
        if (widget.full) {
          _triggerFullScreen();
          return KeyEventResult.handled;
        }
      } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        controller.seek(controller.timeline.value.position - _seekStep);
        return KeyEventResult.handled;
      } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        _doubleSpeedTimer ??= Timer(kLongPressTimeout, () {
          if (!controller.overlay.value.doubleSpeed) {
            controller.setDoubleSpeed(true);
          }
        });
        return KeyEventResult.handled;
      } else if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        if (Instances.isTV) return KeyEventResult.ignored;
        final step = event.logicalKey == LogicalKeyboardKey.arrowUp
            ? _volumeStep
            : -_volumeStep;
        _setVerticalLevel(
          _VerticalControl.volume,
          controller.overlay.value.volume + step,
        );
        return KeyEventResult.handled;
      } else if (event.logicalKey == LogicalKeyboardKey.space) {
        if (event is KeyDownEvent) controller.togglePlayback();
        return KeyEventResult.handled;
      }
    } else if (event is KeyUpEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowRight) {
      if (_doubleSpeedTimer == null) return KeyEventResult.ignored;
      final wasDoubleSpeed = controller.overlay.value.doubleSpeed;
      _releaseSpeedKey();
      if (!wasDoubleSpeed) {
        controller.seek(controller.timeline.value.position + _seekStep);
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _handleHorizontalDragStart(double width) {
    final controller = widget.controller;
    final durationMs = controller.timeline.value.duration.inMilliseconds;
    final seekWindowMs = (durationMs * 0.1).clamp(60000.0, 300000.0);
    _horizontalSeekScale = seekWindowMs / width;
    controller.previewSeek(controller.timeline.value.position);
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    final controller = widget.controller;
    final preview = controller.seekPreview.value;
    if (preview != null) {
      controller.previewSeek(
        preview +
            Duration(
              milliseconds: (details.delta.dx * _horizontalSeekScale).round(),
            ),
      );
    }
  }

  void _handleVerticalDragStart(DragStartDetails details, Size size) {
    final section = size.width / 3;
    if (details.localPosition.dx < section && _canAdjustScreenBrightness) {
      _verticalControl = _VerticalControl.brightness;
    } else if (details.localPosition.dx >= section * 2) {
      _verticalControl = _VerticalControl.volume;
    } else {
      _verticalControl = _VerticalControl.none;
    }
    final overlay = widget.controller.overlay.value;
    _verticalLevel = _verticalControl == _VerticalControl.brightness
        ? overlay.brightness
        : overlay.volume;
    _verticalScale = _verticalGestureSensitivity / size.height;
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_verticalControl == _VerticalControl.none) return;
    _verticalLevel = (_verticalLevel - details.delta.dy * _verticalScale).clamp(
      0.0,
      1.0,
    );
    if (_verticalFrameScheduled) return;
    _verticalFrameScheduled = true;
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _verticalFrameScheduled = false;
      _applyVerticalDrag();
    });
  }

  void _applyVerticalDrag() {
    if (mounted && _verticalControl != _VerticalControl.none) {
      unawaited(_setVerticalLevel(_verticalControl, _verticalLevel));
    }
  }

  void _endVerticalDrag() {
    if (_verticalFrameScheduled) _applyVerticalDrag();
    _verticalControl = _VerticalControl.none;
  }

  Widget _buildControlsOverlay(bool isWide) {
    // Keep the editor mounted while its compact OP/ED dropdown is open.
    return ValueSelector<SkipSelection?, bool>(
      valueListenable: widget.controller.skipSelection,
      select: (selection) => selection != null,
      builder: (context, selecting) => selecting
          ? Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  isWide ? 32 : 8,
                  0,
                  isWide ? 32 : 8,
                  8,
                ),
                child: SkipSelectionControls(
                  controller: widget.controller,
                  onFullscreen: _triggerFullScreen,
                  isFullScreen: widget.full,
                ),
              ),
            )
          : _buildNormalControlsOverlay(isWide),
    );
  }

  Widget _buildNormalControlsOverlay(bool isWide) {
    // Settings use a translucent surface; controls underneath would bleed
    // through its header and search results even though they cannot be used.
    if (!(ModalRoute.isCurrentOf(context) ?? true)) {
      return const SizedBox.shrink();
    }
    final controller = widget.controller;
    final headerContent = _buildHeaderContent(isWide);
    final danmakuBar = _buildDanmakuBar(isWide);
    final episodeTitle = _buildEpisodeTitle(isWide);
    final extraButtons = _buildExtraBottomButtons(isWide);

    return ValueSelector<PlayerOverlayState, bool>(
      valueListenable: controller.overlay,
      select: (state) => state.controlsVisible && !state.controlsLocked,
      builder: (context, showControls) {
        return Column(
          children: [
            ClipRect(
              child: AnimatedSlide(
                offset: showControls ? Offset.zero : const Offset(0, -1),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: isWide ? 20 : 8,
                    left: isWide ? 32 : 16,
                    right: isWide ? 32 : 16,
                  ),
                  child: headerContent,
                ),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  if (widget.showPrompts)
                    PlayerPrompts(
                      controller: controller,
                      isWideLayout: isWide,
                      isTvLayout: Instances.isTV,
                      hasNextEpisode: widget.hasNextEpisode,
                      onNextEpisode: widget.onNextEpisode,
                    ),
                ],
              ),
            ),
            ClipRect(
              child: AnimatedSlide(
                offset: showControls ? Offset.zero : const Offset(0, 1),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: BottomControl(
                  controller: controller,
                  triggerFullScreen: _triggerFullScreen,
                  isFullScreen: widget.full,
                  isWideLayout: isWide,
                  updatesEnabled: showControls,
                  danmakuBar: danmakuBar,
                  extraButtons: extraButtons,
                  episodeTitle: episodeTitle,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCapsule({required Widget child, double radius = 22}) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.05),
          width: 0.5,
        ),
      ),
      child: child,
    );
  }

  Widget _buildHeaderContent(bool isWide) {
    final controller = widget.controller;
    return Row(
      children: [
        _buildCapsule(
          child: SizedBox(
            width: isWide ? 48 : 40,
            height: isWide ? 48 : 40,
            child: IconButton(
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Colors.white,
                size: isWide ? 22 : 18,
              ),
              onPressed: () => Navigator.pop(context),
              padding: EdgeInsets.zero,
            ),
          ),
        ),
        Expanded(
          child: (widget.full || Instances.isDesktopPlatform)
              ? ValueListenableBuilder<PlaybackMediaInfo>(
                  valueListenable: controller.mediaInfo,
                  builder: (context, mediaInfo, _) => Align(
                    alignment: Alignment.centerLeft,
                    child: _buildPlayerTitleOrLogo(
                      mediaInfo.title,
                      mediaInfo.logoUrl,
                      isWide,
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        ListenableBuilder(
          listenable: Listenable.merge([
            controller.core,
            controller.preferences,
          ]),
          builder: (context, _) {
            final core = controller.core.value;
            final preferences = controller.preferences.value;
            final actions = <Widget>[];

            if (core.hasSubtitleTracks) {
              actions.add(
                _buildHeaderButton(
                  icon: preferences.showSubtitle
                      ? Icons.closed_caption_rounded
                      : Icons.closed_caption_disabled_rounded,
                  isWide: isWide,
                  onTap: () => controller.toggleSubtitle(),
                  onLongPress: () =>
                      SubtitleSettingsPage.show(context, controller),
                  isActive: preferences.showSubtitle,
                ),
              );
            }

            if (widget.full && preferences.showSystemTime) {
              actions.add(
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: isWide ? 10 : 8),
                  child: Text(
                    _getCurrentTime(),
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isWide ? 16 : 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              );
            }

            if (widget.full) {
              actions.add(
                _buildHeaderButton(
                  text: preferences.videoFitDescription,
                  isWide: isWide,
                  onTap: () => showVideoFitDialog(context, controller),
                ),
              );
              actions.add(
                _buildHeaderButton(
                  text: '${core.playbackRate}x',
                  isWide: isWide,
                  onTap: () => showSpeedDialog(context, controller),
                ),
              );
            }

            if (widget.headerControl != null) {
              actions.add(widget.headerControl!);
            }

            if (widget.full) {
              actions.add(
                PlatformTooltip(
                  message: '播放器详情',
                  child: _buildHeaderButton(
                    icon: Icons.info_outline_rounded,
                    isWide: isWide,
                    isActive: _showPlayerInfoHud,
                    onTap: () {
                      setState(() {
                        _showPlayerInfoHud = !_showPlayerInfoHud;
                      });
                    },
                  ),
                ),
              );
            }

            if (actions.isEmpty) return const SizedBox.shrink();

            return _buildCapsule(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildHeaderButton({
    required bool isWide,
    required VoidCallback onTap,
    String? text,
    IconData? icon,
    VoidCallback? onLongPress,
    bool isActive = false,
  }) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: text == null ? (isWide ? 10 : 8) : (isWide ? 12 : 10),
          vertical: isWide ? 8 : 6,
        ),
        child: icon != null
            ? Icon(
                icon,
                size: isWide ? 24 : 20,
                color: isActive
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.6),
              )
            : Text(
                text!,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: isWide ? 16 : 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
      ),
    );
  }

  Widget _buildPlayerTitleOrLogo(String title, String logoUrl, bool isWide) {
    final titleWidget = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Colors.white,
        fontSize: isWide ? 20 : 16,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.3,
      ),
    );
    if (logoUrl.isNotEmpty) {
      return Container(
        constraints: BoxConstraints(maxHeight: isWide ? 58 : 46, maxWidth: 280),
        alignment: Alignment.centerLeft,
        child: CachedNetworkImage(
          key: ValueKey(logoUrl),
          imageUrl: logoUrl,
          memCacheHeight: 170,
          fit: BoxFit.contain,
          alignment: Alignment.centerLeft,
          errorWidget: (context, url, error) => titleWidget,
        ),
      );
    }

    return titleWidget;
  }

  Widget? _buildEpisodeTitle(bool isWide) {
    if (!widget.full && !isWide) return null;
    if (widget.full && widget.onPickEpisode == null) return null;
    final controller = widget.controller;

    return ValueListenableBuilder<PlaybackMediaInfo>(
      valueListenable: controller.mediaInfo,
      builder: (context, mediaInfo, _) {
        final title = mediaInfo.episode;
        if (title.isEmpty) return const SizedBox.shrink();
        final number = mediaInfo.episodeNumber;
        final display = number == null ? title : 'E$number: $title';

        final hasNext = widget.hasNextEpisode;
        final onNext = widget.onNextEpisode;

        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (hasNext && onNext != null) ...[
              PlatformTooltip(
                message: '下一集',
                child: InkResponse(
                  onTap: onNext,
                  radius: isWide ? 20 : 16,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: isWide ? 4 : 2,
                    ),
                    child: Icon(
                      Icons.skip_next_rounded,
                      color: Colors.white,
                      size: isWide ? 22 : 18,
                    ),
                  ),
                ),
              ),
              SizedBox(width: isWide ? 8 : 6),
            ],
            Flexible(
              child: PlatformTooltip(
                message: '选择剧集',
                child: InkWell(
                  onTap: widget.onPickEpisode,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: isWide ? 6 : 4,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            display,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: isWide ? 14 : 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (widget.onPickEpisode != null) ...[
                          SizedBox(width: isWide ? 4 : 2),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Colors.white.withValues(alpha: 0.75),
                            size: isWide ? 18 : 15,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 构建弹幕栏（输入框入口和设置按钮）
  Widget? _buildDanmakuBar(bool isWide) {
    if (!widget.danmakuEnabled || !widget.full) return null;
    final controller = widget.controller;

    return ValueSelector<PlayerOverlayState, bool>(
      valueListenable: controller.overlay,
      select: (state) => state.showDanmaku,
      builder: (context, visible) {
        if (!visible) return const SizedBox.shrink();

        return _buildCapsule(
          radius: isWide ? 22 : 18,
          child: SizedBox(
            height: isWide ? 42 : 34,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  onTap: () {
                    controller.setDanmakuInputVisible(true);
                  },
                  child: Container(
                    width: isWide ? 92 : 76,
                    padding: EdgeInsets.symmetric(horizontal: isWide ? 14 : 12),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '发弹幕…',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.4),
                        fontSize: isWide ? 14 : 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 14,
                  color: Colors.white.withValues(alpha: 0.15),
                ),
                InkWell(
                  borderRadius: BorderRadius.horizontal(
                    right: Radius.circular(isWide ? 22 : 18),
                  ),
                  onTap: () {
                    final mediaInfo = widget.controller.mediaInfo.value;
                    DanmakuSettingsPage.show(
                      context,
                      widget.controller.danmakuController,
                      defaultTitle: mediaInfo.title,
                      defaultEpisode: mediaInfo.episodeNumber,
                    );
                  },

                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: isWide ? 12 : 10),
                    child: Icon(
                      Icons.tune_rounded,
                      size: isWide ? 18 : 15,
                      color: Colors.white.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 构建底部视频增强按钮。
  Widget? _buildExtraBottomButtons(bool isWide) {
    final controller = widget.controller;
    if (!widget.full && !Platform.isWindows) return null;

    final anime4kButton = ValueListenableBuilder<VideoEnhancementState>(
      valueListenable: controller.enhancement,
      builder: (context, enhancement, _) {
        return _buildEnhancementButton(
          isWide,
          label: enhancement.enabled
              ? 'Anime4K · ${enhancement.appliedPipeline.label}'
              : 'Anime4K',
          active: enhancement.enabled,
          onTap: _toggleVideoEnhancement,
          onLongPress: () =>
              showVideoEnhancementModeDialog(context, widget.controller),
        );
      },
    );
    if (!Platform.isWindows) return anime4kButton;
    final anime = AnimeJaNaiService.instance;
    final dlss = DlssGlobalPlayback.instance;
    void settings() => showPlaybackEffects(
      context,
      controller.animeJaNai,
      captureFrame: _captureVideoFrame,
    );
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 4,
      children: [
        anime4kButton,
        ListenableBuilder(
          listenable: anime,
          builder: (context, _) => _buildEnhancementButton(
            isWide,
            label: 'AnimeJaNai',
            active: anime.enabled,
            busy: anime.busy,
            onTap: anime.busy
                ? null
                : () async {
                    await anime.setEnabled(!anime.enabled);
                    if (mounted && anime.error != null) {
                      showSnackBar(anime.error!);
                    }
                  },
            onLongPress: settings,
          ),
        ),
        ListenableBuilder(
          listenable: dlss,
          builder: (context, _) => _buildEnhancementButton(
            isWide,
            label: 'DLSS',
            active: dlss.enabled,
            busy: dlss.busy,
            onTap: dlss.busy
                ? null
                : () async {
                    await dlss.setEnabled(!dlss.enabled);
                    if (mounted && dlss.error != null) {
                      showSnackBar(dlss.error!);
                    }
                  },
            onLongPress: settings,
          ),
        ),
      ],
    );
  }

  Widget _buildEnhancementButton(
    bool isWide, {
    required String label,
    required bool active,
    required VoidCallback? onTap,
    required VoidCallback onLongPress,
    bool busy = false,
  }) {
    final color = active
        ? Theme.of(context).colorScheme.primary
        : Colors.white.withValues(alpha: 0.7);
    final iconSize = isWide ? 18.0 : 15.0;
    return PlatformTooltip(
      message: '$label：${active ? '已开启' : '已关闭'}，长按设置',
      child: Semantics(
        button: true,
        toggled: active,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          child: _buildCapsule(
            radius: isWide ? 22 : 18,
            child: SizedBox(
              height: isWide ? 42 : 34,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: isWide ? 14 : 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: isWide ? 6 : 4,
                  children: [
                    busy
                        ? SizedBox.square(
                            dimension: iconSize,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: color,
                            ),
                          )
                        : Icon(
                            Icons.auto_awesome_rounded,
                            size: iconSize,
                            color: color,
                          ),
                    Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: isWide ? 14 : 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleVideoEnhancement() async {
    try {
      final enabled = await widget.controller.toggleVideoEnhancement();
      showSnackBar(
        enabled
            ? '视频增强：${widget.controller.enhancement.value.appliedPipeline.label}'
            : '视频增强已关闭',
      );
    } catch (error) {
      showSnackBar('视频增强切换失败：$error');
    }
  }

  Widget _buildLockButton() => ValueSelector<SkipSelection?, bool>(
    valueListenable: widget.controller.skipSelection,
    select: (selection) => selection != null,
    builder: (context, selecting) =>
        selecting ? const SizedBox.shrink() : _buildNormalLockButton(),
  );

  Widget _buildNormalLockButton() {
    return ValueSelector<PlayerOverlayState, (bool, bool)>(
      valueListenable: widget.controller.overlay,
      select: (state) => (state.controlsVisible, state.controlsLocked),
      builder: (context, state) {
        final (showControls, isLocked) = state;
        return Visibility(
          visible: showControls || isLocked,
          child: Align(
            alignment: Alignment.centerLeft,
            child: SafeArea(
              top: false,
              right: false,
              bottom: false,
              minimum: const EdgeInsets.only(left: 24),
              child: PlatformTooltip(
                message: isLocked ? '解锁屏幕' : '锁定屏幕',
                child: IconButton(
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: () =>
                      widget.controller.setControlsLocked(!isLocked),
                  icon: Icon(
                    isLocked ? Icons.lock : Icons.lock_open,
                    size: 24,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _navigateToSearch() {
    final title = widget.controller.mediaInfo.value.title;
    if (title.isEmpty) return;

    NavigationService.toSearch(
      context,
      keyword: title,
      initialSource: AnimeSearchController.aggregateSourceIndex,
    );
  }

  String _getCurrentTime() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }
}
