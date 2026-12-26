import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

/// 详情页网格、电视横排和选集浮层共用的分集剧照。
class EpisodePreviewCard extends StatelessWidget {
  const EpisodePreviewCard({
    required this.rawTitle,
    required this.onPressed,
    this.number,
    this.fallbackName,
    this.subtitle,
    this.bgmId,
    this.tmdbId,
    this.tvdbId,
    this.fallbackImageUrl = '',
    this.isCurrent = false,
    this.showPlayingBadge = false,
    this.watched = false,
    this.progressFraction = 0,
    this.statusLabel,
    this.height = 110,
    this.tv = true,
    this.autofocus = false,
    this.onFocusChange,
    super.key,
  });

  final int? number;
  final String rawTitle;
  final String? fallbackName;
  final String? subtitle;
  final int? bgmId;
  final int? tmdbId;
  final String? tvdbId;
  final String fallbackImageUrl;
  final bool isCurrent;
  final bool showPlayingBadge;
  final bool watched;
  final double progressFraction;
  final String? statusLabel;
  final double height;
  final bool tv, autofocus;
  final ValueChanged<bool>? onFocusChange;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return EpisodeStillBuilder(
      bgmId: bgmId,
      tmdbId: tmdbId,
      tvdbId: tvdbId,
      number: number,
      builder: (context, data) {
        final epName =
            resolveEpisodeDisplayMeta(
              still: data,
              preferStillName: true,
            ).name ??
            fallbackName ??
            rawTitle;
        final badge = watched ? '已看' : statusLabel;

        final card = SizedBox(
          height: height,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              decoration: BoxDecoration(
                color: context.tvHighlightColor(0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isCurrent
                      ? primaryColor
                      : context.tvHighlightColor(0.12),
                  width: isCurrent ? 1.5 : 0.8,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: EpisodeStillImage(
                        still: data,
                        fallbackUrl: fallbackImageUrl,
                        memCacheWidth:
                            (240 * MediaQuery.devicePixelRatioOf(context))
                                .ceil(),
                        placeholderColor: context.tvHighlightColor(0.08),
                        fallbackIcon: Icons.play_circle_outline,
                        fallbackIconSize: 32,
                        fallbackIconColor: context.tvTextHintColor,
                      ),
                    ),
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.transparent,
                              Colors.black.withValues(alpha: 0.85),
                            ],
                            stops: const [0.4, 1.0],
                          ),
                        ),
                      ),
                    ),
                    if (showPlayingBadge)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: primaryColor,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.black,
                            size: 14,
                          ),
                        ),
                      ),
                    if (badge != null && badge.isNotEmpty)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                watched
                                    ? Icons.check_rounded
                                    : Icons.play_arrow_rounded,
                                color: watched
                                    ? Colors.greenAccent
                                    : primaryColor,
                                size: 12,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                badge,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Positioned(
                      left: 10,
                      right: 10,
                      bottom: progressFraction > 0 ? 10 : 8,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (number != null)
                            Row(
                              children: [
                                Text(
                                  'EP $number',
                                  style: TextStyle(
                                    color: isCurrent
                                        ? primaryColor
                                        : Colors.white.withValues(alpha: 0.7),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (subtitle != null &&
                                    subtitle!.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      subtitle!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: progressFraction > 0
                                            ? primaryColor
                                            : Colors.white.withValues(
                                                alpha: 0.68,
                                              ),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          const SizedBox(height: 1),
                          Text(
                            epName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (progressFraction > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 3.5,
                        child: ColoredBox(
                          color: Colors.white.withValues(alpha: 0.22),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FractionallySizedBox(
                              widthFactor: progressFraction.clamp(0.0, 1.0),
                              heightFactor: 1.0,
                              child: ColoredBox(color: primaryColor),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        if (!tv) {
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onPressed,
            child: card,
          );
        }
        return TvFocusable(
          autofocus: autofocus,
          onFocusChange: onFocusChange,
          onPressed: onPressed,
          borderRadius: BorderRadius.circular(12),
          focusScale: 1.05,
          focusBorderWidth: 2.5,
          child: card,
        );
      },
    );
  }
}
