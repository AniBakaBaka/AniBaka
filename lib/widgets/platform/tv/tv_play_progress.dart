import 'package:baka/services/history/history_repository.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

extension PlaybackProgressDisplay on EpisodePlaybackProgress {
  bool get hasTimeline =>
      duration.inMilliseconds > 0 && position > Duration.zero;

  double get fraction => hasTimeline
      ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
      : 0;

  String? get timelineLabel => hasTimeline
      ? '${position.toTimeString(reference: duration)} / ${duration.toTimeString()}'
      : null;

  String get playLabel {
    final episode = '第 ${episodeNumber ?? episodeIndex + 1} 集';
    if (isFinished) return '$episode · 已看完';
    return position > Duration.zero ? '继续 $episode' : '播放 $episode';
  }
}

/// TV 详情页开始/继续播放按钮：使用主题色进度填充与时间标展示当前集播放进度。
class TvPlayProgressButton extends StatelessWidget {
  const TvPlayProgressButton({
    required this.progress,
    required this.onPressed,
    this.autofocus = false,
    this.focusNode,
    this.fallbackEpisodeNumber,
    super.key,
  });

  final EpisodePlaybackProgress? progress;
  final VoidCallback onPressed;
  final bool autofocus;
  final FocusNode? focusNode;
  final int? fallbackEpisodeNumber;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final color = context.tvTextColor;
    final fraction = progress?.fraction ?? 0;
    final label = progress?.timelineLabel;
    final pos = progress?.position ?? Duration.zero;
    final time = label ?? (pos > Duration.zero ? pos.toTimeString() : null);
    final title =
        progress?.playLabel ??
        (fallbackEpisodeNumber == null
            ? '开始播放'
            : '播放 第 $fallbackEpisodeNumber 集');

    final shadows = context.isTvDark
        ? [
            Shadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 6,
              offset: const Offset(0, 1),
            ),
          ]
        : null;
    final caption = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 2,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: time == null ? 15 : 14,
            fontWeight: FontWeight.w700,
            height: time == null ? null : 1.15,
            shadows: shadows,
          ),
        ),
        if (time != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(
                Icons.schedule_rounded,
                size: 12,
                color: color.withValues(alpha: 0.86),
              ),
              Flexible(
                child: Text(
                  time,
                  key: const ValueKey('tv_play_progress_time'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color.withValues(alpha: 0.9),
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    shadows: shadows,
                  ),
                ),
              ),
            ],
          ),
      ],
    );

    final corners = BorderRadius.circular(29);
    final background = color.withValues(alpha: 0.12);
    return TvFocusable(
      autofocus: autofocus,
      focusNode: focusNode,
      onPressed: onPressed,
      borderRadius: corners,
      focusScale: 1.06,
      child: Container(
        height: 58,
        constraints: BoxConstraints(
          minWidth: time != null ? 212 : 148,
          maxWidth: 264,
        ),
        decoration: BoxDecoration(
          color: background,
          borderRadius: corners,
          border: Border.all(
            color: fraction > 0
                ? primary.withValues(alpha: 0.55)
                : color.withValues(alpha: 0.22),
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (fraction > 0) ...[
              Positioned.fill(
                child: FractionallySizedBox(
                  key: const ValueKey('tv_play_progress_fill'),
                  alignment: Alignment.centerLeft,
                  widthFactor: fraction,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          primary.withValues(
                            alpha: context.isTvDark ? 0.40 : 0.22,
                          ),
                          primary.withValues(
                            alpha: context.isTvDark ? 0.66 : 0.42,
                          ),
                        ],
                      ),
                      border: fraction < 1
                          ? Border(
                              right: BorderSide(
                                color: primary.withValues(alpha: 0.95),
                                width: 2,
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 3,
                child: ColoredBox(
                  color: background,
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: fraction,
                    child: ColoredBox(color: primary),
                  ),
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(Icons.play_arrow_rounded, color: color, size: 28),
                  Flexible(child: caption),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
