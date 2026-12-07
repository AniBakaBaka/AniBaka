import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:baka/models/playback_state.dart';
import 'package:baka/services/playback/playback_content.dart';
import 'package:baka/instance.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/baka_player/index.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_settings_panel.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/player/skip_segment_track.dart';

enum _View { video, controls, episodes, settings }

class TvPlayerLayout extends StatefulWidget {
  final PlaybackContent content;
  final bool inited;
  final PlaybackController controller;
  final DanmakuController danmakuController;
  final void Function(int) onEpisodeChanged;
  final void Function(int) onUrlChanged;
  final VoidCallback onWatchPartyPressed;
  final bool isSearching;
  final Widget? initialFailure;

  const TvPlayerLayout({
    required this.content,
    required this.inited,
    required this.controller,
    required this.danmakuController,
    required this.onEpisodeChanged,
    required this.onUrlChanged,
    required this.onWatchPartyPressed,
    this.isSearching = false,
    this.initialFailure,
    super.key,
  });

  @override
  State<TvPlayerLayout> createState() => _TvPlayerLayoutState();
}

class _TvPlayerLayoutState extends State<TvPlayerLayout> {
  _View _view = _View.video;
  late bool _editingSkip = ctr.skipSelection.value != null;
  bool get _panelOpen => _view == _View.episodes || _view == _View.settings;
  Timer? _overlayTimer;
  Timer? _clockTimer;
  final FocusNode _playerFocusNode = FocusNode();
  late final ValueNotifier<String> _clock = ValueNotifier<String>(
    _fmtClock(DateTime.now()),
  );

  PlaybackController get ctr => widget.controller;

  @override
  void initState() {
    super.initState();
    ctr.skipSelection.addListener(_onSkipSelectionChanged);
  }

  @override
  void didUpdateWidget(covariant TvPlayerLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != ctr) {
      oldWidget.controller.skipSelection.removeListener(
        _onSkipSelectionChanged,
      );
      ctr.skipSelection.addListener(_onSkipSelectionChanged);
      _onSkipSelectionChanged();
    }
  }

  @override
  void dispose() {
    ctr.skipSelection.removeListener(_onSkipSelectionChanged);
    _overlayTimer?.cancel();
    _clockTimer?.cancel();
    _clock.dispose();
    _playerFocusNode.dispose();
    if (Instances.isTV) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    super.dispose();
  }

  void _display(_View next) {
    _overlayTimer?.cancel();
    if (next == _View.controls) {
      _overlayTimer = Timer(
        const Duration(seconds: 5),
        () => _display(_View.video),
      );
    }
    if (_view == next) return;
    if (next == _View.video) {
      _clockTimer?.cancel();
    } else if (_view == _View.video) {
      _clock.value = _fmtClock(DateTime.now());
      _scheduleClockTick();
    }
    if (next == _View.settings || next == _View.episodes) {
      FocusManager.instance.primaryFocus?.unfocus();
    } else if (_panelOpen && !_editingSkip) {
      _playerFocusNode.requestFocus();
    }
    setState(() => _view = next);
  }

  void _onSkipSelectionChanged() {
    final editing = ctr.skipSelection.value != null;
    if (editing == _editingSkip) return;
    setState(() => _editingSkip = editing);
    _display(_View.video);
  }

  void _scheduleClockTick() {
    _clockTimer?.cancel();
    final now = DateTime.now();
    _clockTimer = Timer(
      Duration(
        seconds: 60 - now.second,
        milliseconds: -now.millisecond,
        microseconds: -now.microsecond,
      ),
      () {
        _clock.value = _fmtClock(DateTime.now());
        _scheduleClockTick();
      },
    );
  }

  static String _fmtClock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack)) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (_panelOpen || _editingSkip) return KeyEventResult.ignored;
    final seek =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight;
    if (event is! KeyDownEvent && !(event is KeyRepeatEvent && seek)) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      ctr.togglePlayback();
      _display(_View.controls);
      return KeyEventResult.handled;
    }

    if (seek) {
      final seconds = key == LogicalKeyboardKey.arrowLeft ? -10 : 10;
      ctr.seek(ctr.timeline.value.position + Duration(seconds: seconds));
      _display(_View.controls);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      _display(
        _view == _View.video
            ? _View.controls
            : key == LogicalKeyboardKey.arrowUp
            ? _View.episodes
            : _View.settings,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.contextMenu || key == LogicalKeyboardKey.f1) {
      _display(_View.episodes);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editingSkip && _view == _View.video,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_editingSkip) {
          if (ctr.skipSelection.value?.saving != true) {
            ctr.cancelSkipSelection();
          }
          return;
        }
        _display(_panelOpen ? _View.controls : _View.video);
      },
      child: Scaffold(
        backgroundColor: context.tvShadowColor(1.0),
        body: Focus(
          focusNode: _playerFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: GestureDetector(
            onTap: _editingSkip
                ? null
                : () => _display(
                    _view == _View.video ? _View.controls : _View.video,
                  ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(excluding: _panelOpen, child: _buildPlayer()),
                if (_view != _View.video)
                  ExcludeFocus(
                    excluding: _panelOpen,
                    child: RepaintBoundary(child: _buildControlOverlay()),
                  ),
                if (_panelOpen) _buildPanel(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel() {
    final content = widget.content;
    if (_view == _View.settings) {
      return TvSettingsPanel(
        controller: ctr,
        danmakuController: widget.danmakuController,
        onClose: () => _display(_View.controls),
      );
    }
    return TvEpisodeSelector(
      request: content.request,
      bgmId: content.bgmInfo.subjectId,
      tmdbId: toInt(content.data['tmdbId']),
      tvdbId: content.data['tvdbId']?.toString(),
      onEpisodeSelected: (index) {
        widget.onEpisodeChanged(index);
        _display(_View.controls);
      },
      onUrlChanged: (index) {
        widget.onUrlChanged(index);
        _display(_View.controls);
      },
      onClose: () => _display(_View.controls),
    );
  }

  Widget _buildPlayer() {
    final content = widget.content;
    final hasNextEpisode = content.nextEpisodeIndex() != null;
    return ValueSelector<PlaybackCoreState, bool>(
      valueListenable: ctr.core,
      select: (core) => core.failed,
      builder: (context, failed) {
        if (failed) {
          return _buildErrorState();
        }
        if (!widget.inited) {
          return widget.initialFailure ?? _buildLoadingState();
        }
        return BakaPlayer(
          canSearchSource: true,
          danmakuEnabled: true,
          controller: ctr,
          full: true,
          showPrompts: !_panelOpen,
          hasNextEpisode: hasNextEpisode,
          // 目标集在点击时再计算。
          onNextEpisode: hasNextEpisode
              ? () {
                  final target = content.nextEpisodeIndex();
                  if (target != null) widget.onEpisodeChanged(target);
                }
              : null,
        );
      },
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.error_outline,
            color: context.tvTextSecondaryColor,
            size: 64,
          ),
          const SizedBox(height: 16),
          Text(
            '播放失败，请换源重试',
            style: TextStyle(color: context.tvTextSecondaryColor, fontSize: 20),
          ),
          const SizedBox(height: 24),
          TvFocusable(
            autofocus: true,
            onPressed: () => _display(_View.episodes),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              decoration: BoxDecoration(
                color: context.tvHighlightColor(0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '切换线路',
                style: TextStyle(color: context.tvTextColor, fontSize: 18),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              color: context.tvTextColor,
              strokeWidth: 3,
            ),
          ),
          const SizedBox(height: 24),
          Text(
            widget.isSearching ? '正在自动匹配源中...' : '正在加载...',
            style: TextStyle(color: context.tvTextSecondaryColor, fontSize: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildControlOverlay() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            context.tvShadowColor(0.54),
            Colors.transparent,
            Colors.transparent,
            context.tvShadowColor(0.87),
          ],
          stops: const [0.0, 0.2, 0.7, 1.0],
        ),
      ),
      child: Column(
        children: [_buildTopInfo(), const Spacer(), _buildBottomControls()],
      ),
    );
  }

  Widget _buildTopInfo() {
    final content = widget.content;
    final epTitle = content.currentVideoItem?.title ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 32, 48, 0),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  content.title,
                  style: TextStyle(
                    color: context.tvTextColor,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (epTitle.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      epTitle,
                      style: TextStyle(
                        color: context.tvHighlightColor(0.7),
                        fontSize: 16,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          TvFocusable(
            onPressed: widget.onWatchPartyPressed,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: context.tvHighlightColor(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.group_rounded,
                color: context.tvTextColor,
                size: 24,
              ),
            ),
          ),
          const SizedBox(width: 20),
          ValueListenableBuilder<String>(
            valueListenable: _clock,
            builder: (_, v, _) => Text(
              v,
              style: TextStyle(
                color: context.tvTextColor,
                fontSize: 24,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomControls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 0, 48, 32),
      child: Column(
        children: [
          ValueListenableBuilder<PlaybackTimelineState>(
            valueListenable: ctr.timeline,
            builder: (context, timeline, _) {
              final pos = timeline.position;
              final dur = timeline.duration;
              final progress = dur.inMilliseconds > 0
                  ? pos.inMilliseconds / dur.inMilliseconds
                  : 0.0;
              return Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: SkipSegmentTrack(
                      data: ctr.skipData,
                      duration: dur,
                      position: pos,
                      barHeight: 4,
                      child: LinearProgressIndicator(
                        value: progress.clamp(0.0, 1.0),
                        backgroundColor: context.tvTextHintColor,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          Theme.of(context).colorScheme.primary,
                        ),
                        minHeight: 4,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(
                        pos.toTimeString(reference: dur),
                        style: TextStyle(
                          color: context.tvTextSecondaryColor,
                          fontSize: 14,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        dur.toTimeString(),
                        style: TextStyle(
                          color: context.tvTextSecondaryColor,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _hint(Icons.arrow_left, '快退10s'),
              const SizedBox(width: 32),
              _hint(Icons.pause_circle_outline, '播放/暂停'),
              const SizedBox(width: 32),
              _hint(Icons.arrow_right, '快进10s'),
              const SizedBox(width: 32),
              _hint(Icons.keyboard_arrow_up, '选集'),
              const SizedBox(width: 32),
              _hint(Icons.keyboard_arrow_down, '设置'),
              const SizedBox(width: 32),
              _hint(Icons.arrow_back, '返回'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hint(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: context.tvTextSecondaryColor, size: 20),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(color: context.tvTextSecondaryColor, fontSize: 13),
        ),
      ],
    );
  }
}
