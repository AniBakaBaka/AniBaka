import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/features/skip/skip_segment_track.dart';
import 'package:baka/features/skip/skip_selection_controls.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/session/playback_session.dart';
import 'package:baka/playback/ui/controls/player_prompts.dart';
import 'package:baka/playback/ui/panels/tv_settings_panel.dart';
import 'package:baka/playback/ui/player_stage.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';

enum _View {
  video,
  controls,
  episodes,
  settings;

  bool get panelOpen => this == episodes || this == settings;
}

class TvPlayerLayout extends StatefulWidget {
  final PlaybackSession session;
  final VoidCallback onWatchPartyPressed;
  final Widget? initialFailure;

  const TvPlayerLayout({
    required this.session,
    required this.onWatchPartyPressed,
    this.initialFailure,
    super.key,
  });

  @override
  State<TvPlayerLayout> createState() => _TvPlayerLayoutState();
}

class _TvPlayerLayoutState extends State<TvPlayerLayout> {
  _View _view = _View.video;
  late bool _editingSkip = _skips.isEditing;
  Timer? _overlayTimer;
  Timer? _clockTimer;
  final FocusNode _playerFocusNode = FocusNode();
  final _clock = ValueNotifier('');

  PlaybackController get ctr => widget.session.controller;
  SkipCoordinator get _skips => widget.session.skips;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _skips.selection.addListener(_onSkipSelectionChanged);
  }

  @override
  void didUpdateWidget(covariant TvPlayerLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.skips != _skips) {
      oldWidget.session.skips.selection.removeListener(_onSkipSelectionChanged);
      _skips.selection.addListener(_onSkipSelectionChanged);
      _onSkipSelectionChanged();
    }
  }

  @override
  void dispose() {
    _skips.selection.removeListener(_onSkipSelectionChanged);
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
      _updateClock();
    }
    if (next.panelOpen) {
      FocusManager.instance.primaryFocus?.unfocus();
    } else if (_view.panelOpen && !_editingSkip) {
      _playerFocusNode.requestFocus();
    }
    setState(() => _view = next);
  }

  void _onSkipSelectionChanged() {
    final editing = _skips.isEditing;
    if (editing == _editingSkip) return;
    setState(() => _editingSkip = editing);
    _display(_View.video);
  }

  void _updateClock() {
    final now = DateTime.now();
    _clock.value =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    _clockTimer = Timer(
      Duration(
        seconds: 60 - now.second,
        milliseconds: -now.millisecond,
        microseconds: -now.microsecond,
      ),
      _updateClock,
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack)) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    if (_view.panelOpen || _editingSkip) return KeyEventResult.ignored;
    final seek =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight;
    if (seek && (event is KeyDownEvent || event is KeyRepeatEvent)) {
      final seconds = key == LogicalKeyboardKey.arrowLeft ? -10 : 10;
      ctr.seekBy(Duration(seconds: seconds));
      _display(_View.controls);
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    switch (key) {
      case LogicalKeyboardKey.select ||
          LogicalKeyboardKey.enter ||
          LogicalKeyboardKey.space ||
          LogicalKeyboardKey.mediaPlayPause:
        ctr.togglePlayback();
        _display(_View.controls);
      case LogicalKeyboardKey.arrowUp:
        _display(_view == _View.video ? _View.controls : _View.episodes);
      case LogicalKeyboardKey.arrowDown:
        _display(_view == _View.video ? _View.controls : _View.settings);
      case LogicalKeyboardKey.contextMenu || LogicalKeyboardKey.f1:
        _display(_View.episodes);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_editingSkip && _view == _View.video,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_editingSkip) {
          if (_skips.selection.value?.saving != true) {
            _skips.cancelEdit();
          }
          return;
        }
        _display(_view.panelOpen ? _View.controls : _View.video);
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
                ExcludeFocus(excluding: _view.panelOpen, child: _buildPlayer()),
                if (_view != _View.video)
                  ExcludeFocus(
                    excluding: _view.panelOpen,
                    child: RepaintBoundary(child: _buildControlOverlay()),
                  ),
                if (_view.panelOpen) _buildPanel(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel() {
    final content = widget.session.content;
    if (_view == _View.settings) {
      return TvSettingsPanel(
        controller: ctr,
        overlay: widget.session.overlay,
        danmaku: widget.session.danmaku,
        skips: _skips,
        onClose: () => _display(_View.controls),
      );
    }
    return TvEpisodeSelector(
      request: content.request,
      bgmId: content.bgmInfo.subjectId,
      tmdbId: toInt(content.data['tmdbId']),
      tvdbId: content.data['tvdbId']?.toString(),
      onEpisodeSelected: (index) {
        widget.session.switchEpisode(index);
        _display(_View.controls);
      },
      onUrlChanged: (index) {
        widget.session.changeLine(index);
        _display(_View.controls);
      },
      onClose: () => _display(_View.controls),
    );
  }

  Widget _buildPlayer() {
    return ValueSelector<PlaybackCoreState, bool>(
      valueListenable: ctr.core,
      select: (core) => core.failed,
      builder: (context, failed) {
        if (failed) {
          return _buildErrorState();
        }
        if (!widget.session.hasOpenedMedia) {
          return widget.initialFailure ?? _buildLoadingState();
        }
        return LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              PlayerStage(
                controller: ctr,
                overlay: widget.session.overlay,
                danmaku: widget.session.danmaku,
                size: constraints.biggest,
              ),
              if (_editingSkip)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 8),
                    child: SkipSelectionControls(
                      controller: ctr,
                      skips: _skips,
                      isFullScreen: true,
                    ),
                  ),
                )
              else if (!_view.panelOpen)
                PlayerPrompts(
                  controller: ctr,
                  overlay: widget.session.overlay,
                  skips: _skips,
                  isWideLayout: true,
                  isTvLayout: true,
                  onNextEpisode: widget.session.nextEpisodeAction,
                ),
            ],
          ),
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
            widget.session.isMatching ? '正在自动匹配源中...' : '正在加载...',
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
    final content = widget.session.content;
    final epTitle = content.currentVideoItem?.title ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 32, 48, 0),
      child: Row(
        spacing: 20,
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
              final timeStyle = TextStyle(
                color: context.tvTextSecondaryColor,
                fontSize: 14,
              );
              return Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: SkipSegmentTrack(
                      data: _skips.data,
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
                      Text(pos.toTimeString(reference: dur), style: timeStyle),
                      const Spacer(),
                      Text(dur.toTimeString(), style: timeStyle),
                    ],
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 32,
            children: [
              _hint(Icons.arrow_left, '快退10s'),
              _hint(Icons.pause_circle_outline, '播放/暂停'),
              _hint(Icons.arrow_right, '快进10s'),
              _hint(Icons.keyboard_arrow_up, '选集'),
              _hint(Icons.keyboard_arrow_down, '设置'),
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
