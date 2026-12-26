import 'package:baka/instance.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_play_progress.dart';
import 'package:flutter/material.dart';

class DetailBackdrop extends StatelessWidget {
  const DetailBackdrop({
    required this.url,
    required this.wide,
    this.fullPage = false,
    this.compact = false,
    super.key,
  });
  final String url;
  final bool wide;
  final bool fullPage;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tv = Instances.isTV;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final base = theme.scaffoldBackgroundColor;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final desktopFull = fullPage && !tv;
    final mobilePortrait = !tv && !fullPage && !wide;
    final topInset = mobilePortrait ? MediaQuery.paddingOf(context).top : 0.0;
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: double.infinity,
        height: tv || fullPage
            ? double.infinity
            : (wide ? 440 : (compact ? 290 : 400) + topInset),
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (url.isNotEmpty)
                AppNetworkImage(
                  imageUrl: url,
                  memCacheWidth: tv || fullPage ? 1920 : (wide ? 1280 : 960),
                  alignment: desktopFull || mobilePortrait
                      ? const Alignment(0, -0.2)
                      : Alignment.topCenter,
                  placeholder: const SizedBox.shrink(),
                  errorWidget: const SizedBox.shrink(),
                  fadeInDuration: reduce
                      ? null
                      : const Duration(milliseconds: 180),
                  useOldImageOnUrlChange: !reduce,
                ),
              if (desktopFull) ...[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        base.withValues(alpha: isDark ? .36 : .30),
                        base.withValues(alpha: .16),
                        base.withValues(alpha: isDark ? .24 : .22),
                      ],
                      stops: const [0, .52, 1],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        base.withValues(alpha: isDark ? .30 : .46),
                        base.withValues(alpha: isDark ? .50 : .64),
                        base.withValues(alpha: isDark ? .70 : .80),
                      ],
                      stops: const [0, .48, 1],
                    ),
                  ),
                ),
              ] else if (mobilePortrait)
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        base.withValues(alpha: isDark ? .40 : .52),
                        base.withValues(alpha: isDark ? .52 : .64),
                        base.withValues(alpha: isDark ? .82 : .86),
                        base.withValues(alpha: isDark ? .96 : .97),
                        base,
                      ],
                      stops: const [0, .28, .62, .86, 1],
                    ),
                  ),
                )
              else ...[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        base.withValues(alpha: .94),
                        base.withValues(alpha: tv ? .08 : .2),
                      ],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        base.withValues(alpha: .08),
                        base.withValues(alpha: tv ? .4 : .44),
                        base,
                      ],
                      stops: const [0, .58, 1],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class AnimeDetailHeader extends StatelessWidget {
  const AnimeDetailHeader({
    required this.detail,
    required this.actions,
    this.compact = false,
    super.key,
  });
  final AnimeDetailViewData detail;
  final DetailActions actions;
  final bool compact;

  Widget poster(BuildContext context, double width) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cover = Container(
      width: width,
      height: width * 1.45,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .42 : .24),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (isDark ? Colors.white : Colors.black).withValues(
            alpha: isDark ? .14 : .08,
          ),
        ),
      ),
      child: AppNetworkImage(
        imageUrl: detail.coverUrl,
        memCacheWidth: width >= 200 ? 540 : (width >= 160 ? 384 : 320),
        borderRadius: BorderRadius.circular(14),
      ),
    );
    return MediaQuery.disableAnimationsOf(context)
        ? cover
        : Hero(tag: detail.heroTag, child: cover);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 760;
      final mobile = !wide && !compact;
      final width = wide
          ? 192.0
          : mobile
          ? (box.maxWidth * .40).clamp(138.0, 172.0)
          : (box.maxWidth * .29).clamp(82.0, 140.0);
      final topSpace = mobile ? 12.0 : 8.0;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          wide ? 24 : 16,
          topSpace,
          wide ? 24 : 16,
          wide ? 26 : 18,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: mobile ? 18 : 20,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: wide ? 32 : (mobile ? 14 : 16),
              children: [
                poster(context, width),
                Expanded(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: width * 1.45),
                    child: mobile
                        ? DetailHeading(detail, wide: false, mobileHeader: true)
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 16,
                            children: [
                              DetailHeading(detail, wide: wide),
                              if (wide) actions,
                            ],
                          ),
                  ),
                ),
              ],
            ),
            if (!wide) actions,
          ],
        ),
      );
    },
  );
}

class DetailHeading extends StatelessWidget {
  const DetailHeading(
    this.detail, {
    required this.wide,
    this.desktop = false,
    this.mobileHeader = false,
    this.showRating = true,
    this.logoHeight,
    super.key,
  });
  final AnimeDetailViewData detail;
  final bool wide;
  final bool desktop;
  final bool mobileHeader;
  final bool showRating;
  final double? logoHeight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tv = Instances.isTV;
    final isDark = theme.brightness == Brightness.dark;
    final colors = theme.colorScheme;
    final secondary = colors.onSurface.withValues(alpha: .76);
    final date = detail.airDate;
    final metadata = [
      if (date != null) formatDate(date),
      if (detail.status.isNotEmpty) detail.status,
      if (detail.episodeCount case final n? when n > 0) '全 $n 话',
      if (detail.category != null) detail.category!,
      if (tv) ...detail.tags.take(3),
    ];
    final format = MaterialLocalizations.of(context).formatDecimal;
    final rating = [
      if ((detail.rank ?? 0) > 0) '排名 #${detail.rank}',
      if (detail.scoreCount > 0) '${format(detail.scoreCount)} 人评分',
    ];
    final hasScore = (detail.score ?? 0) > 0;
    if (mobileHeader) {
      final hasFooter = metadata.isNotEmpty || hasScore || rating.isNotEmpty;
      return Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              Semantics(
                header: true,
                label: detail.title,
                excludeSemantics: true,
                child: AnimeTitleLogo(
                  title: detail.title,
                  logoUrl: detail.logoUrl,
                  maxLines: 2,
                  logoHeight: logoHeight ?? 64,
                  logoAlignment: Alignment.topLeft,
                  textStyle: TextStyle(
                    fontSize: 22,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    color: colors.onSurface,
                    shadows: isDark
                        ? const [
                            Shadow(
                              color: Color(0x80000000),
                              blurRadius: 10,
                              offset: Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                ),
              ),
              if (detail.alias.isNotEmpty)
                Text(
                  detail.alias,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: secondary, fontSize: 12.5),
                ),
            ],
          ),
          if (hasFooter)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                if (metadata.isNotEmpty)
                  Text(
                    metadata.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: secondary,
                      height: 1.4,
                    ),
                  ),
                if (hasScore || rating.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (detail.score case final score? when score > 0)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 3,
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              color: Color(0xFFFFB22E),
                              size: 20,
                            ),
                            Text(
                              score.toStringAsFixed(1),
                              style: const TextStyle(
                                fontSize: 21,
                                height: 1.1,
                                fontWeight: FontWeight.w800,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      if (rating.isNotEmpty)
                        Text(
                          rating.join(' · '),
                          style: TextStyle(color: secondary, fontSize: 12),
                        ),
                    ],
                  ),
              ],
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: desktop ? 8 : (wide ? 12 : 7),
      children: [
        Semantics(
          header: true,
          label: detail.title,
          excludeSemantics: true,
          child: AnimeTitleLogo(
            title: detail.title,
            logoUrl: detail.logoUrl,
            maxLines: wide ? 2 : 3,
            logoHeight:
                logoHeight ?? (tv ? 82 : (desktop ? 92 : (wide ? 68 : 50))),
            logoConstraints: desktop
                ? const BoxConstraints(maxWidth: 500)
                : null,
            logoAlignment: desktop ? Alignment.topLeft : Alignment.centerLeft,
            textStyle: TextStyle(
              fontSize: tv ? 44 : (desktop ? 34 : (wide ? 34 : 22)),
              height: desktop ? 1.15 : 1.2,
              fontWeight: FontWeight.w800,
              color: colors.onSurface,
              shadows: desktop && isDark
                  ? const [
                      Shadow(
                        color: Color(0x80000000),
                        blurRadius: 12,
                        offset: Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
          ),
        ),
        if (detail.alias.isNotEmpty)
          Text(
            detail.alias,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: secondary,
              fontSize: desktop ? 14 : (wide ? 16 : 13),
            ),
          ),
        if (desktop) ...[
          if ((showRating && (hasScore || rating.isNotEmpty)) ||
              metadata.isNotEmpty)
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (showRating && hasScore)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      const Icon(
                        Icons.star_rounded,
                        color: Color(0xFFFFB22E),
                        size: 22,
                      ),
                      Text(
                        detail.score!.toStringAsFixed(1),
                        style: const TextStyle(
                          fontSize: 22,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                if (showRating && rating.isNotEmpty)
                  Text(
                    rating.join(' · '),
                    style: TextStyle(color: secondary, fontSize: 13.5),
                  ),
                if (showRating &&
                    (hasScore || rating.isNotEmpty) &&
                    metadata.isNotEmpty)
                  Container(
                    width: 1,
                    height: 13,
                    color: colors.onSurface.withValues(alpha: .22),
                  ),
                if (metadata.isNotEmpty)
                  Text(
                    metadata.join('  ·  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: secondary,
                      height: 1.4,
                    ),
                  ),
              ],
            ),
        ] else ...[
          if (metadata.isNotEmpty)
            Text(
              metadata.join('  ·  '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: tv ? 17 : (wide ? 15 : 13),
                color: secondary,
                height: 1.45,
              ),
            ),
          if (hasScore || rating.isNotEmpty)
            Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (detail.score case final score? when score > 0)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Icon(
                        Icons.star_rounded,
                        color: const Color(0xFFFFB22E),
                        size: wide ? 26 : 20,
                      ),
                      Text(
                        score.toStringAsFixed(1),
                        style: TextStyle(
                          fontSize: wide ? 26 : 21,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                if (rating.isNotEmpty)
                  Text(
                    rating.join(' · '),
                    style: TextStyle(color: secondary, fontSize: wide ? 15 : 12),
                  ),
              ],
            ),
        ],
      ],
    );
  }
}

/// 桌面端选集栏上方的大字无框评分与 Bangumi 排名展示。
class DetailScoreRank extends StatelessWidget {
  const DetailScoreRank(this.detail, {super.key});
  final AnimeDetailViewData detail;

  bool get hasScore => (detail.score ?? 0) > 0;
  bool get hasRank => (detail.rank ?? 0) > 0;
  bool get hasData => hasScore || hasRank;

  @override
  Widget build(BuildContext context) {
    if (!hasData) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final secondary = colors.onSurface.withValues(alpha: .70);
    final format = MaterialLocalizations.of(context).formatDecimal;
    final shadows = isDark
        ? const [
            Shadow(
              color: Color(0x88000000),
              blurRadius: 14,
              offset: Offset(0, 2),
            ),
          ]
        : null;
    final numberStyle = TextStyle(
      fontSize: 42,
      height: 1,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.6,
      color: colors.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
      shadows: shadows,
    );
    final captionStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: secondary,
      shadows: shadows,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 18, 6, 22),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 16,
        children: [
          if (hasScore)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 5,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      spacing: 4,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          color: Color(0xFFFFB22E),
                          size: 30,
                        ),
                        Text(
                          detail.score!.toStringAsFixed(1),
                          style: numberStyle,
                        ),
                      ],
                    ),
                  ),
                  Text(
                    detail.scoreCount > 0
                        ? '${format(detail.scoreCount)} 人评分'
                        : 'Bangumi 评分',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: captionStyle,
                  ),
                ],
              ),
            ),
          if (hasRank)
            Expanded(
              child: Column(
                crossAxisAlignment: hasScore
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                spacing: 5,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: hasScore
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Text(
                      '#${detail.rank}',
                      style: numberStyle.copyWith(fontSize: 38),
                    ),
                  ),
                  Text(
                    'BGM 排名',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: captionStyle,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class DetailActions extends StatelessWidget {
  const DetailActions({
    required this.collection,
    required this.onCollection,
    required this.progress,
    required this.onPlay,
    required this.playLabel,
    required this.onSource,
    required this.onPickEpisode,
    required this.onOverview,
    super.key,
  });
  final AsyncSnapshot<AnimeCollection?> collection;
  final EpisodePlaybackProgress? progress;
  final VoidCallback onPlay, onCollection, onOverview;
  final VoidCallback? onSource, onPickEpisode;
  final String playLabel;

  @override
  Widget build(BuildContext context) {
    final status = CollectionStatus.fromValue(collection.data?.status);
    final icon =
        collectionStatusVisuals[status]?.$2 ?? Icons.bookmark_add_outlined;
    final busy = collection.connectionState == ConnectionState.waiting;
    final label = collection.hasError
        ? '重试'
        : status?.label ?? (busy ? '读取中' : '追番');
    final buttons = [
      (icon, label, busy ? null : onCollection),
      if (onPickEpisode != null) (Icons.grid_view_rounded, '选集', onPickEpisode),
      if (onSource != null) (Icons.tune_rounded, '选源', onSource),
      if (Instances.isTV) (Icons.info_outline_rounded, '更多资料', onOverview),
    ];
    if (Instances.isTV) {
      return Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TvPlayProgressButton(
            autofocus: true,
            progress: progress,
            onPressed: onPlay,
          ),
          for (final (icon, label, action) in buttons)
            TvFocusableChip(
              label: label,
              icon: icon,
              onPressed: action ?? () {},
            ),
        ],
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final timeline = progress?.timelineLabel;
    final play = FilledButton.icon(
      onPressed: onPlay,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      icon: Icon(
        onSource == null ? Icons.swap_horiz_rounded : Icons.play_arrow_rounded,
        size: 24,
      ),
      label: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            progress?.playLabel ?? playLabel,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (timeline != null)
            Text(timeline, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final narrow = box.maxWidth < 460;
        final stack =
            box.maxWidth <= 300 ||
            (box.maxWidth < 360 &&
                MediaQuery.textScalerOf(context).scale(14) > 17);
        final secondary = [
          for (final (icon, label, action) in buttons)
            if (narrow && !stack)
              TextButton(
                onPressed: action,
                style: TextButton.styleFrom(
                  minimumSize: const Size(60, 50),
                  backgroundColor: colors.onSurface.withValues(
                    alpha: isDark ? .09 : .06,
                  ),
                  foregroundColor: colors.onSurface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: colors.onSurface.withValues(
                        alpha: isDark ? .08 : .06,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    Icon(icon, size: 20),
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              )
            else
              FilledButton.tonalIcon(
                onPressed: action,
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  padding: stack
                      ? const EdgeInsets.symmetric(horizontal: 8)
                      : null,
                  minimumSize: Size(0, stack ? 42 : 50),
                ),
                icon: Icon(icon, size: 19),
                label: Text(label),
              ),
        ];
        if (stack) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              play,
              Row(
                spacing: 8,
                children: [
                  for (final button in secondary) Expanded(child: button),
                ],
              ),
            ],
          );
        }
        return Row(
          spacing: 8,
          children: [
            Flexible(fit: narrow ? FlexFit.tight : FlexFit.loose, child: play),
            ...secondary,
          ],
        );
      },
    );
  }
}
