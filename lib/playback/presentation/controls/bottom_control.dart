import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/controls/skip_segment_track.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/common/value_selector.dart';

class BottomControl extends StatelessWidget {
  const BottomControl({
    required this.controller,
    required this.isWideLayout,
    required this.updatesEnabled,
    this.onFullscreen,
    this.showDanmaku,
    this.actions = const [],
    this.episodeTitle,
    super.key,
  });

  final PlaybackController controller;
  final VoidCallback? onFullscreen;
  final bool isWideLayout;
  final bool updatesEnabled;
  final bool? showDanmaku;
  final List<Widget> actions;
  final Widget? episodeTitle;

  @override
  Widget build(BuildContext context) {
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
          controller.setControlsVisible(true);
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
          if (actions.isNotEmpty || episodeTitle != null)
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
                  if (actions.isNotEmpty)
                    Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: actions,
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
                          ? [controller.timeline, controller.seekPreview]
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
                    () => controller.setDanmakuVisible(!visible),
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

  Widget _buildTimelineRow(BuildContext context) {
    final colorTheme = Theme.of(context).colorScheme.primary;
    final trackHeight = isWideLayout ? 8.0 : 6.0;
    final trackInset = isWideLayout ? 4.0 : 3.0;
    final thumbRadius = isWideLayout ? 9.0 : 7.0;
    final timeline = controller.timeline.value;
    final total = timeline.duration;
    final preview = controller.seekPreview.value;
    final progress = (preview ?? timeline.position).clamp(Duration.zero, total);
    final buffered = timeline.buffered.clamp(Duration.zero, total);
    final fontSize = isWideLayout ? 14.0 : 12.0;
    void previewAt(double microseconds) =>
        controller.previewSeek(Duration(microseconds: microseconds.round()));

    return Row(
      children: [
        Text(
          progress.toTimeString(reference: total, includeDays: true),
          style: TextStyle(
            color: preview != null ? colorTheme : Colors.white,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        SizedBox(width: isWideLayout ? 12 : 8),
        Expanded(
          child: total > Duration.zero
              ? SkipSegmentTrack(
                  data: controller.skipData,
                  duration: total,
                  position: progress,
                  barHeight: trackHeight,
                  thumbRadius: thumbRadius,
                  trackInset: trackInset,
                  child: Listener(
                    onPointerCancel: (_) => controller.previewSeek(null),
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
                        thumbColor: Colors.white,
                        padding: EdgeInsets.symmetric(
                          horizontal: trackInset,
                          vertical: 6,
                        ),
                        semanticFormatterCallback: (value) => Duration(
                          microseconds: value.round(),
                        ).toTimeString(),
                        onChangeStart: previewAt,
                        onChanged: previewAt,
                        onChangeEnd: (_) => controller.commitSeekPreview(),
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
        SizedBox(width: isWideLayout ? 12 : 8),
        Text(
          total.toTimeString(includeDays: true),
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.6),
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
