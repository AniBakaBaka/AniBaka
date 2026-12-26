import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/features/danmaku/danmaku_controller.dart';
import 'package:baka/features/danmaku/danmaku_settings_page.dart';
import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/features/skip/skip_segment_track.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/desktop_player_colors.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/common/value_selector.dart';

class BottomControl extends StatelessWidget {
  const BottomControl({
    required this.controller,
    required this.overlay,
    required this.danmaku,
    required this.skips,
    required this.isWideLayout,
    required this.updatesEnabled,
    this.onFullscreen,
    this.isFullscreen = false,
    this.onPickEpisode,
    this.onNextEpisode,
    this.actions = const [],
    super.key,
  });

  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final DanmakuController danmaku;
  final SkipCoordinator skips;
  final VoidCallback? onFullscreen;
  final bool isWideLayout;
  final bool updatesEnabled;
  final bool isFullscreen;
  final void Function({required bool fullscreen})? onPickEpisode;
  final VoidCallback? onNextEpisode;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    if (!isFullscreen) return _buildBar(context);
    return ValueSelector<PlayerOverlayState, bool>(
      valueListenable: overlay.state,
      select: (state) => state.showDanmaku,
      builder: (context, visible) => _buildBar(context, showDanmaku: visible),
    );
  }

  Widget _buildBar(BuildContext context, {bool? showDanmaku}) {
    final episodeTitle = _buildEpisodeTitle();
    final buttons = [
      if (showDanmaku == true) _buildDanmakuActions(context),
      ...actions,
    ];
    final isWide = isWideLayout;
    final paddingH = isWide ? 32.0 : 8.0;

    Widget button(
      String label,
      IconData icon,
      double size,
      VoidCallback action, {
      Color color = Colors.white,
    }) => PlatformTooltip(
      message: label,
      child: IconButton(
        style: IconButton.styleFrom(
          fixedSize: Size.square(isWide ? 42 : 36),
          minimumSize: Size.zero,
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () {
          HapticFeedback.lightImpact();
          overlay.setControlsVisible(true);
          action();
        },
        icon: Icon(icon, color: color, size: isWide ? size * 1.15 : size),
      ),
    );

    return Padding(
      padding: EdgeInsets.only(
        left: paddingH,
        right: paddingH,
        bottom: isWide ? 16 : 8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (buttons.isNotEmpty || episodeTitle != null)
            Padding(
              padding: EdgeInsets.only(
                bottom: isWide ? 12 : 8,
                left: isWide ? 12 : 8,
                right: isWide ? 16 : 10,
              ),
              child: OverflowBar(
                alignment: episodeTitle == null
                    ? MainAxisAlignment.end
                    : MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.end,
                overflowSpacing: 4,
                children: [
                  ?episodeTitle,
                  if (buttons.isNotEmpty)
                    Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: buttons,
                    ),
                ],
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(isWide ? 16 : 12),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.08),
                width: 0.5,
              ),
            ),
            padding: EdgeInsets.symmetric(
              horizontal: isWide ? 16 : 10,
              vertical: isWide ? 10 : 6,
            ),
            child: Row(
              children: [
                ValueSelector<PlaybackCoreState, bool>(
                  valueListenable: controller.core,
                  select: (state) => state.playing,
                  builder: (context, playing) => button(
                    playing ? '暂停' : '播放',
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    isWide ? 28 : 24,
                    controller.togglePlayback,
                  ),
                ),
                SizedBox(width: isWide ? 12 : 8),
                Expanded(
                  child: ListenableBuilder(
                    listenable: Listenable.merge(
                      updatesEnabled
                          ? [controller.timeline, overlay.seekPreview]
                          : const [],
                    ),
                    builder: (context, _) => _buildTimelineRow(context),
                  ),
                ),
                SizedBox(width: isWide ? 12 : 8),
                if (showDanmaku case final visible?)
                  button(
                    visible ? '关闭弹幕' : '开启弹幕',
                    visible
                        ? Icons.subtitles_rounded
                        : Icons.subtitles_off_rounded,
                    isWide ? 24 : 20,
                    () => overlay.setDanmakuVisible(!visible),
                    color: visible ? Colors.white : Colors.white54,
                  ),
                if (onFullscreen case final enter?)
                  button('全屏', Icons.fullscreen_rounded, 26, enter),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget? _buildEpisodeTitle() {
    final pick = onPickEpisode;
    if (isFullscreen ? pick == null : !isWideLayout) return null;
    return ValueListenableBuilder<PlaybackMediaInfo>(
      valueListenable: controller.mediaInfo,
      builder: (context, media, _) {
        if (media.episode.isEmpty) return const SizedBox.shrink();
        final number = media.episodeNumber;
        final title = Text(
          number == null ? media.episode : 'E$number: ${media.episode}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: Colors.white.withValues(alpha: 0.9),
            fontSize: isWideLayout ? 14 : 12.5,
            fontWeight: FontWeight.w600,
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          spacing: isWideLayout ? 8 : 6,
          children: [
            if (onNextEpisode != null)
              PlatformTooltip(
                message: '下一集',
                child: IconButton(
                  onPressed: onNextEpisode,
                  iconSize: isWideLayout ? 22 : 18,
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
                        onPressed: () => pick(fullscreen: isFullscreen),
                        iconAlignment: IconAlignment.end,
                        icon: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: isWideLayout ? 18 : 15,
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

  Widget _buildDanmakuActions(BuildContext context) {
    const cap = Radius.circular(100);
    final padded =
        Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: OutlinedButton.icon(
            style: actionStyle(
              isWideLayout,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadiusDirectional.horizontal(start: cap),
              ),
              padding: EdgeInsetsDirectional.only(
                start: isWideLayout ? 14 : 12,
                end: 6,
              ),
            ),
            onPressed: () => overlay.setDanmakuInputVisible(true),
            icon: const Icon(Icons.subtitles_rounded),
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
            style: actionStyle(
              isWideLayout,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadiusDirectional.horizontal(end: cap),
              ),
              padding: EdgeInsets.zero,
              minWidth: padded
                  ? kMinInteractiveDimension
                  : _bottomActionHeight(isWideLayout),
            ),
            onPressed: () {
              final media = controller.mediaInfo.value;
              DanmakuSettingsPage.show(
                context,
                danmaku,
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

  static double _bottomActionHeight(bool isWide) => isWide ? 42 : 34;

  static ButtonStyle actionStyle(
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

  Widget _buildTimelineRow(BuildContext context) {
    final desktop = Instances.isDesktopPlatform;
    final colorTheme = desktop
        ? DesktopPlayerColors.progress
        : Theme.of(context).colorScheme.primary;
    final trackHeight = isWideLayout ? 8.0 : 6.0;
    final trackInset = isWideLayout ? 4.0 : 3.0;
    final thumbRadius = isWideLayout ? 9.0 : 7.0;
    final timeline = controller.timeline.value;
    final total = timeline.duration;
    final preview = overlay.seekPreview.value;
    final progress = (preview ?? timeline.position).clamp(Duration.zero, total);
    final buffered = timeline.buffered.clamp(Duration.zero, total);
    final timeStyle = TextStyle(
      fontSize: isWideLayout ? 14 : 12,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    void previewAt(double microseconds) =>
        overlay.previewSeek(Duration(microseconds: microseconds.round()));

    return Row(
      spacing: isWideLayout ? 12 : 8,
      children: [
        Text(
          progress.toTimeString(reference: total, includeDays: true),
          style: timeStyle.copyWith(
            color: preview != null ? colorTheme : Colors.white,
          ),
        ),
        Expanded(
          child: total > Duration.zero
              ? SkipSegmentTrack(
                  data: skips.data,
                  duration: total,
                  position: progress,
                  barHeight: trackHeight,
                  thumbRadius: thumbRadius,
                  trackInset: trackInset,
                  child: Listener(
                    onPointerCancel: (_) => overlay.previewSeek(null),
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: trackHeight,
                        trackShape: const RoundedRectSliderTrackShape(),
                        thumbShape: RoundSliderThumbShape(
                          enabledThumbRadius: thumbRadius,
                        ),
                      ),
                      child: Slider(
                        value: progress.inMicroseconds.toDouble(),
                        secondaryTrackValue: buffered.inMicroseconds.toDouble(),
                        max: total.inMicroseconds.toDouble(),
                        activeColor: colorTheme,
                        inactiveColor: Colors.white.withValues(alpha: 0.25),
                        secondaryActiveColor: colorTheme.withValues(alpha: 0.4),
                        thumbColor: desktop ? colorTheme : Colors.white,
                        padding: EdgeInsets.symmetric(
                          horizontal: trackInset,
                          vertical: 6,
                        ),
                        semanticFormatterCallback: (value) => Duration(
                          microseconds: value.round(),
                        ).toTimeString(),
                        onChangeStart: previewAt,
                        onChanged: previewAt,
                        onChangeEnd: (_) => overlay.commitSeekPreview(),
                      ),
                    ),
                  ),
                )
              : Container(
                  height: trackHeight,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(trackInset),
                  ),
                ),
        ),
        Text(
          total.toTimeString(includeDays: true),
          style: timeStyle.copyWith(color: Colors.white.withValues(alpha: 0.6)),
        ),
      ],
    );
  }
}
