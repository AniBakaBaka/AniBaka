import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fullscreen_window/fullscreen_window.dart';
import 'package:ios_orientation/ios_orientation.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'package:baka/app/navigation.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/enhancement/animejanai_service.dart';
import 'package:baka/playback/engine/enhancement/dlss_global_playback.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/controls/skip_selection_controls.dart';
import 'package:baka/playback/presentation/danmaku_view.dart';
import 'package:baka/playback/presentation/panels/danmaku_settings_page.dart';
import 'package:baka/playback/presentation/panels/subtitle_settings_page.dart';
import 'package:baka/playback/presentation/panels/video_enhancement_settings.dart';
import 'package:baka/playback/presentation/player_video_surface.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/common/value_selector.dart';

import 'controls/bottom_control.dart';
import 'controls/danmaku_input_overlay.dart';
import 'controls/player_dialogs.dart';
import 'controls/player_indicators.dart';
import 'controls/player_info_hud.dart';
import 'controls/player_prompts.dart';

const _seekStep = Duration(seconds: 10);
const _indicatorDuration = Duration(milliseconds: 800);
const _volumeStep = 0.05;
const _verticalGestureSensitivity = 2.0;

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

  final _feedback = ValueNotifier<({PlayerLevel? control, int seekSeconds})>((
    control: null,
    seekSeconds: 0,
  ));
  Timer? _feedbackTimer;
  Timer? _doubleSpeedTimer;
  bool _fullscreenRouteActive = false;
  double _doubleTapX = 0;
  double _horizontalSeekScale = 0;
  double _verticalLevel = 0;
  double _verticalScale = 0;
  PlayerLevel? _verticalControl;
  bool _autoFullscreenTriggered = false;
  bool _showPlayerInfoHud = false;
  bool _cursorHidden = false;
  Timer? _cursorHideTimer;
  final _cursorIdle = Stopwatch();

  // 设备类型判断 - 在 dispose 时需要用到但无法访问 context
  bool _isTablet = false;
  bool get _canAdjustScreenBrightness =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
  bool get _wantsAutoFullscreen =>
      !widget.full &&
      widget.controller.core.value.playing &&
      widget.controller.preferences.value.autoFullscreen;

  /// 触发全屏 - UI 状态切换由 view 负责
  Future<void> _triggerFullScreen() async {
    if (widget.full) {
      Navigator.pop(context);
      return;
    }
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
      try {
        if (Platform.isWindows) await FullScreenWindow.setFullScreen(false);
      } finally {
        if (mounted) {
          setState(() => _fullscreenRouteActive = false);
          widget.onFullScreenChanged?.call(false);
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.full) _setFullScreenMode(true);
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
    _cursorIdle
      ..reset()
      ..start();
    const timeout = Duration(seconds: 3);
    void hideWhenIdle() {
      final remaining = timeout - _cursorIdle.elapsed;
      if (remaining > Duration.zero) {
        _cursorHideTimer = Timer(remaining, hideWhenIdle);
        return;
      }
      _cursorHideTimer = null;
      _cursorIdle.stop();
      setState(() => _cursorHidden = true);
    }

    _cursorHideTimer ??= Timer(timeout, hideWhenIdle);
  }

  void _maybeAutoEnterFullscreen() {
    if (_autoFullscreenTriggered || !_wantsAutoFullscreen) return;
    _autoFullscreenTriggered = true;
    final controller = widget.controller;
    scheduleMicrotask(() {
      if (!mounted || controller != widget.controller) return;
      if (!_wantsAutoFullscreen || ModalRoute.isCurrentOf(context) == false) {
        _autoFullscreenTriggered = false;
        return;
      }
      _triggerFullScreen();
    });
  }

  @override
  void didUpdateWidget(covariant BakaPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _releaseSpeedKey(oldWidget.controller);
      _verticalControl = null;
      _feedbackTimer?.cancel();
      _feedback.value = (control: null, seekSeconds: 0);
      oldWidget.controller.core.removeListener(_maybeAutoEnterFullscreen);
      widget.controller.core.addListener(_maybeAutoEnterFullscreen);
      _autoFullscreenTriggered = false;
      _maybeAutoEnterFullscreen();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
  }

  void _setFullScreenMode(bool entering) {
    final landscape = entering || _isTablet || Instances.isTV;
    if (!entering && Instances.isTV) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: entering ? const [] : SystemUiOverlay.values,
      );
    }
    if (Platform.isIOS) {
      IosOrientation().setOrientation(
        landscape ? OrientationIOS.landscapeLeft : OrientationIOS.portraitUp,
      );
    } else {
      SystemChrome.setPreferredOrientations([
        if (landscape)
          DeviceOrientation.landscapeLeft
        else
          DeviceOrientation.portraitUp,
        if (!entering && landscape) DeviceOrientation.landscapeRight,
      ]);
    }
  }

  Future<void> _readBrightness() async {
    final controller = widget.controller;
    final initial = controller.overlay.value.brightness;
    try {
      final brightness = await ScreenBrightness().application;
      if (mounted &&
          controller == widget.controller &&
          controller.overlay.value.brightness == initial) {
        controller.setBrightness(brightness);
      }
    } on PlatformException catch (error) {
      debugPrint('读取屏幕亮度失败: ${error.message}');
    }
  }

  Future<void> _setVerticalLevel(PlayerLevel control, double value) async {
    if (widget.controller.overlay.value.controlsLocked) return;
    final normalized = (value.clamp(0.0, 1.0).toDouble() * 100).round() / 100;
    final current = control == PlayerLevel.volume
        ? widget.controller.overlay.value.volume
        : widget.controller.overlay.value.brightness;
    if (current == normalized && _feedback.value.control == control) return;
    _showFeedback(control: control);
    if (current == normalized) return;

    try {
      if (control == PlayerLevel.volume) {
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
    _releaseSpeedKey(widget.controller);
    _cursorHideTimer?.cancel();
    _feedback.dispose();

    if (widget.full) {
      _setFullScreenMode(false);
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
              child: PlayerVideoSurface(
                controller: widget.controller,
                size: constraints.biggest,
              ),
            ),
            ValueSelector<PlaybackCoreState, bool>(
              valueListenable: widget.controller.core,
              select: (state) =>
                  (state.loading || state.buffering) && !state.failed,
              builder: (context, loading) => loading
                  ? const Center(
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(color: Colors.white),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Positioned.fill(
              child: PlayerGestureFeedback(
                controller: widget.controller,
                feedback: _feedback,
              ),
            ),
            _buildDanmaku(),
            _buildGestureDetector(),
            _buildControlsOverlay(isWide),
            _buildPlayerInfoHud(isWide),
            PlayerErrorIndicator(
              controller: widget.controller,
              onSearch: widget.canSearchSource ? _navigateToSearch : null,
              showError: widget.showPlaybackError,
              onAiRepair: widget.onAiRepair,
            ),
            ValueSelector<PlayerOverlayState, bool>(
              valueListenable: widget.controller.overlay,
              select: (state) => state.showDanmakuInput,
              builder: (context, visible) => visible
                  ? DanmakuInputOverlay(controller: widget.controller)
                  : const SizedBox.shrink(),
            ),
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
          child: _showPlayerInfoHud
              ? PlayerInfoHud(
                  controller: widget.controller,
                  onClose: () => setState(() => _showPlayerInfoHud = false),
                )
              : const SizedBox.shrink(),
        ),
      ),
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
      child: Listener(
        onPointerCancel: (_) => controller.previewSeek(null),
        child: ValueSelector<PlayerOverlayState, bool>(
          valueListenable: controller.overlay,
          select: (state) => state.controlsLocked,
          builder: (context, locked) => AbsorbPointer(
            absorbing: locked,
            child: Focus(
              onFocusChange: (focused) {
                if (!focused) _releaseSpeedKey(controller);
              },
              autofocus: !Instances.isTV,
              onKeyEvent: (_, event) => _handleKeyEvent(event),
              child: ValueSelector<PlaybackPreferences, bool>(
                valueListenable: controller.preferences,
                select: (state) => state.enableDoubleTap,
                builder: (context, doubleTap) => GestureDetector(
                  onTap: controller.toggleControls,
                  onDoubleTapDown: doubleTap
                      ? (details) => _doubleTapX = details.localPosition.dx
                      : null,
                  onDoubleTap: doubleTap
                      ? () => _handleDoubleTap(_doubleTapX, context.size!.width)
                      : null,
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
                  onVerticalDragEnd: (_) => _verticalControl = null,
                  onVerticalDragCancel: () => _verticalControl = null,
                ),
              ),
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
        controller.overlay.value.showDanmakuInput ||
        controller.overlay.value.controlsLocked) {
      return;
    }
    if (!Instances.isDesktopPlatform || Instances.isTV) return;
    final delta = event.scrollDelta.dy;
    if (delta == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _setVerticalLevel(
        PlayerLevel.volume,
        controller.overlay.value.volume +
            (delta > 0 ? -_volumeStep : _volumeStep),
      );
    });
  }

  void _handleDoubleTap(double x, double width) {
    final controller = widget.controller;
    final preferences = controller.preferences.value;
    if (!controller.canControlPlayback) return;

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
    unawaited(controller.seekBy(Duration(seconds: seconds)));
  }

  void _showFeedback({PlayerLevel? control, int seekSeconds = 0}) {
    _feedback.value = (control: control, seekSeconds: seekSeconds);
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(_indicatorDuration, () {
      _feedback.value = (control: null, seekSeconds: 0);
    });
  }

  void _releaseSpeedKey(PlaybackController controller) {
    if (_doubleSpeedTimer == null) return;
    _doubleSpeedTimer!.cancel();
    _doubleSpeedTimer = null;
    controller.setDoubleSpeed(false);
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    final controller = widget.controller;

    final key = event.logicalKey;
    final selection = controller.skipSelection.value;
    if (Instances.isTV && selection == null) return KeyEventResult.ignored;
    if (controller.overlay.value.controlsLocked &&
        key != LogicalKeyboardKey.escape) {
      _releaseSpeedKey(controller);
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      if (key != LogicalKeyboardKey.arrowRight || _doubleSpeedTimer == null) {
        return KeyEventResult.ignored;
      }
      final tapped = _doubleSpeedTimer!.isActive;
      _releaseSpeedKey(controller);
      if (tapped) {
        controller.seekBy(_seekStep);
      }
      return KeyEventResult.handled;
    }

    switch (key) {
      case LogicalKeyboardKey.escape:
        if (selection != null) {
          if (!selection.saving) controller.cancelSkipSelection();
        } else if (widget.full) {
          if (event is KeyDownEvent) _triggerFullScreen();
        } else {
          return KeyEventResult.ignored;
        }
      case LogicalKeyboardKey.arrowLeft:
        controller.seekBy(-_seekStep);
      case LogicalKeyboardKey.arrowRight:
        if (event is KeyDownEvent) {
          _doubleSpeedTimer ??= Timer(
            kLongPressTimeout,
            () => controller.setDoubleSpeed(true),
          );
        }
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        if (Instances.isTV) return KeyEventResult.ignored;
        final step = key == LogicalKeyboardKey.arrowUp
            ? _volumeStep
            : -_volumeStep;
        _setVerticalLevel(
          PlayerLevel.volume,
          controller.overlay.value.volume + step,
        );
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) controller.togglePlayback();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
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
      _verticalControl = PlayerLevel.brightness;
    } else if (details.localPosition.dx >= section * 2) {
      _verticalControl = PlayerLevel.volume;
    } else {
      _verticalControl = null;
    }
    final overlay = widget.controller.overlay.value;
    _verticalLevel = _verticalControl == PlayerLevel.brightness
        ? overlay.brightness
        : overlay.volume;
    _verticalScale = _verticalGestureSensitivity / size.height;
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    final control = _verticalControl;
    if (control == null) return;
    _verticalLevel = (_verticalLevel - details.delta.dy * _verticalScale).clamp(
      0.0,
      1.0,
    );
    unawaited(_setVerticalLevel(control, _verticalLevel));
  }

  Widget _buildControlsOverlay(bool isWide) {
    final controller = widget.controller;
    return ValueSelector<SkipSelection?, bool>(
      valueListenable: controller.skipSelection,
      select: (selection) => selection != null,
      builder: (context, selecting) {
        if (selecting) {
          return Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isWide ? 32 : 8,
                0,
                isWide ? 32 : 8,
                8,
              ),
              child: SkipSelectionControls(
                controller: controller,
                onFullscreen: _triggerFullScreen,
                isFullScreen: widget.full,
              ),
            ),
          );
        }
        // The editor stays mounted behind its own dropdown.
        if (ModalRoute.isCurrentOf(context) == false) {
          return const SizedBox.shrink();
        }
        return ValueSelector<PlayerOverlayState, (bool, bool, bool?)>(
          valueListenable: controller.overlay,
          select: (state) => (
            state.controlsVisible,
            state.controlsLocked,
            widget.full && widget.danmakuEnabled ? state.showDanmaku : null,
          ),
          builder: (context, state) {
            final (visible, locked, showDanmaku) = state;
            final showControls = visible && !locked;
            Widget slide(double offset, Widget child) => ExcludeFocus(
              excluding: !showControls,
              child: IgnorePointer(
                ignoring: !showControls,
                child: ClipRect(
                  child: AnimatedSlide(
                    offset: Offset(0, showControls ? 0 : offset),
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: child,
                  ),
                ),
              ),
            );
            return Stack(
              fit: StackFit.passthrough,
              children: [
                Column(
                  children: [
                    slide(
                      -1,
                      Padding(
                        padding: EdgeInsets.only(
                          top: isWide ? 20 : 8,
                          left: isWide ? 32 : 16,
                          right: isWide ? 32 : 16,
                        ),
                        child: _buildHeaderContent(isWide),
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
                    slide(
                      1,
                      BottomControl(
                        controller: controller,
                        onFullscreen: widget.full ? null : _triggerFullScreen,
                        isWideLayout: isWide,
                        updatesEnabled: showControls,
                        showDanmaku: showDanmaku,
                        actions: [
                          if (showDanmaku == true) _buildDanmakuActions(isWide),
                          ..._buildExtraBottomButtons(isWide),
                        ],
                        episodeTitle: _buildEpisodeTitle(isWide),
                      ),
                    ),
                  ],
                ),
                if (visible || locked)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SafeArea(
                      top: false,
                      right: false,
                      bottom: false,
                      minimum: const EdgeInsets.only(left: 24),
                      child: PlatformTooltip(
                        message: locked ? '解锁屏幕' : '锁定屏幕',
                        child: IconButton(
                          color: Colors.white,
                          onPressed: () =>
                              controller.setControlsLocked(!locked),
                          icon: Icon(locked ? Icons.lock : Icons.lock_open),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildCapsule({required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(22),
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
            final iconSize = isWide ? 24.0 : 20.0;
            final textStyle = TextButton.styleFrom(
              foregroundColor: Colors.white,
              minimumSize: Size.zero,
              padding: EdgeInsets.symmetric(horizontal: isWide ? 12 : 10),
            );
            final actions = <Widget>[
              if (core.hasSubtitleTracks)
                IconButton(
                  iconSize: iconSize,
                  color: preferences.showSubtitle
                      ? Colors.white
                      : Colors.white60,
                  onPressed: controller.toggleSubtitle,
                  onLongPress: () =>
                      SubtitleSettingsPage.show(context, controller),
                  icon: Icon(
                    preferences.showSubtitle
                        ? Icons.closed_caption_rounded
                        : Icons.closed_caption_disabled_rounded,
                  ),
                ),
              if (widget.full) ...[
                if (preferences.showSystemTime)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: isWide ? 10 : 8),
                    child: Text(
                      MaterialLocalizations.of(context).formatTimeOfDay(
                        TimeOfDay.now(),
                        alwaysUse24HourFormat: true,
                      ),
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: isWide ? 16 : 13,
                      ),
                    ),
                  ),
                TextButton(
                  style: textStyle,
                  onPressed: () => showVideoSettingsPanel(context, controller),
                  child: Text(preferences.videoFitDescription),
                ),
                TextButton(
                  style: textStyle,
                  onPressed: () => showSpeedDialog(context, controller),
                  child: Text('${core.playbackRate}x'),
                ),
              ],
              ?widget.headerControl,
              if (widget.full)
                PlatformTooltip(
                  message: '播放器详情',
                  child: IconButton(
                    iconSize: iconSize,
                    color: _showPlayerInfoHud ? Colors.white : Colors.white60,
                    onPressed: () => setState(
                      () => _showPlayerInfoHud = !_showPlayerInfoHud,
                    ),
                    icon: const Icon(Icons.info_outline_rounded),
                  ),
                ),
            ];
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
    final pick = widget.onPickEpisode;
    if (widget.full ? pick == null : !isWide) return null;
    return ValueListenableBuilder<PlaybackMediaInfo>(
      valueListenable: widget.controller.mediaInfo,
      builder: (context, media, _) {
        if (media.episode.isEmpty) return const SizedBox.shrink();
        final number = media.episodeNumber;
        final title = Text(
          number == null ? media.episode : 'E$number: ${media.episode}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.9),
            fontSize: isWide ? 14 : 12.5,
            fontWeight: FontWeight.w600,
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          spacing: isWide ? 8 : 6,
          children: [
            if (widget.hasNextEpisode && widget.onNextEpisode != null)
              PlatformTooltip(
                message: '下一集',
                child: IconButton(
                  onPressed: widget.onNextEpisode,
                  iconSize: isWide ? 22 : 18,
                  color: Colors.white,
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              ),
            Flexible(
              child: pick == null
                  ? title
                  : PlatformTooltip(
                      message: '选择剧集',
                      child: TextButton.icon(
                        onPressed: pick,
                        iconAlignment: IconAlignment.end,
                        icon: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: isWide ? 18 : 15,
                          color: Colors.white70,
                        ),
                        label: title,
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDanmakuActions(bool isWide) {
    final controller = widget.controller;
    const cap = Radius.circular(100);
    final padded =
        Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: OutlinedButton.icon(
            style: _bottomActionStyle(
              isWide,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadiusDirectional.horizontal(start: cap),
              ),
              padding: EdgeInsetsDirectional.only(
                start: isWide ? 14 : 12,
                end: 6,
              ),
            ),
            onPressed: () => controller.setDanmakuInputVisible(true),
            icon: const Icon(Icons.chat_bubble_outline_rounded),
            label: const Text(
              '发弹幕',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        PlatformTooltip(
          message: '弹幕设置',
          child: OutlinedButton(
            style: _bottomActionStyle(
              isWide,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadiusDirectional.horizontal(end: cap),
              ),
              padding: EdgeInsets.zero,
              minWidth: padded
                  ? kMinInteractiveDimension
                  : _bottomActionHeight(isWide),
            ),
            onPressed: () {
              final media = controller.mediaInfo.value;
              DanmakuSettingsPage.show(
                context,
                controller.danmakuController,
                defaultTitle: media.title,
                defaultEpisode: media.episodeNumber,
              );
            },
            child: const Icon(Icons.tune_rounded),
          ),
        ),
      ],
    );
  }

  /// 构建底部视频增强按钮。
  List<Widget> _buildExtraBottomButtons(bool isWide) {
    final controller = widget.controller;
    if (!widget.full && !Platform.isWindows) return const [];

    final anime4kButton = ValueListenableBuilder<VideoEnhancementMode>(
      valueListenable: controller.enhancement,
      builder: (context, mode, _) {
        final enabled = mode != VideoEnhancementMode.off;
        return _buildEnhancementButton(
          isWide,
          label: enabled ? 'Anime4K · ${mode.label}' : 'Anime4K',
          active: enabled,
          onTap: _toggleVideoEnhancement,
          onLongPress: () => showVideoSettingsPanel(
            context,
            controller,
            enhancementOnly: true,
          ),
        );
      },
    );
    if (!Platform.isWindows) return [anime4kButton];
    final anime = AnimeJaNaiService.instance;
    final dlss = DlssGlobalPlayback.instance;
    void settings() => showPlaybackEffects(
      context,
      controller.animeJaNai,
      captureFrame: _captureVideoFrame,
    );
    return [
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
    ];
  }

  double _bottomActionHeight(bool isWide) => isWide ? 42 : 34;

  ButtonStyle _bottomActionStyle(
    bool isWide, {
    Color foreground = Colors.white70,
    OutlinedBorder shape = const StadiumBorder(),
    EdgeInsetsGeometry? padding,
    double minWidth = 0,
  }) {
    return OutlinedButton.styleFrom(
      foregroundColor: foreground,
      backgroundColor: Colors.black.withValues(alpha: 0.18),
      minimumSize: Size(minWidth, _bottomActionHeight(isWide)),
      padding: padding ?? EdgeInsets.symmetric(horizontal: isWide ? 14 : 12),
      iconSize: isWide ? 18 : 15,
      shape: shape,
      side: const BorderSide(color: Colors.white12),
      visualDensity: VisualDensity.standard,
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
        : Colors.white70;
    return PlatformTooltip(
      message: '$label：${active ? '已开启' : '已关闭'}，长按设置',
      child: Semantics(
        button: true,
        toggled: active,
        child: OutlinedButton.icon(
          onPressed: onTap,
          onLongPress: onLongPress,
          style: _bottomActionStyle(isWide, foreground: color),
          icon: busy
              ? SizedBox.square(
                  dimension: isWide ? 18 : 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              : const Icon(Icons.auto_awesome_rounded),
          label: Text(label),
        ),
      ),
    );
  }

  Future<void> _toggleVideoEnhancement() async {
    try {
      final enabled = await widget.controller.toggleVideoEnhancement();
      showSnackBar(
        enabled
            ? '视频增强：${widget.controller.enhancement.value.label}'
            : '视频增强已关闭',
      );
    } catch (error) {
      showSnackBar('视频增强切换失败：$error');
    }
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
}
