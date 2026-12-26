import 'package:baka/app/app_scope.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/anime_detail/anime_detail_controller.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/episode/episode_preview_card.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/widgets/platform/tv/tv_detail_section.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_play_progress.dart';
import 'package:flutter/material.dart';

class DetailEpisodes extends StatefulWidget {
  const DetailEpisodes({
    required this.controller,
    required this.progress,
    required this.onPlay,
    super.key,
  });

  final AnimeDetailController controller;
  final EpisodePlaybackProgress? progress;
  final void Function(int index, int? number) onPlay;

  bool get fitsAboveFacts => (controller.catalog?.episodes.length ?? 5) <= 4;

  int? _currentIndex(PlaybackRequest catalog) {
    final number = progress?.episodeNumber;
    return (number == null ? null : catalog.numbering.indexOfNumber(number)) ??
        progress?.episodeIndex ??
        catalog.episodeIndex;
  }

  Future<void> showSelector(BuildContext context) async {
    final generation = controller.generation;
    final result = await showDialog<(int, int?)>(
      context: context,
      builder: (context) => Material(
        type: MaterialType.transparency,
        child: FutureBuilder(
          future: controller.loadEpisodes(),
          builder: (context, snapshot) {
            final request = snapshot.data;
            if (snapshot.hasError || request?.episodes.isEmpty == true) {
              return AlertDialog(
                title: Text(snapshot.hasError ? '剧集加载失败' : '暂无剧集信息'),
                actions: [
                  TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
              );
            }
            if (request == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return TvEpisodeSelector(
              request: request.copyWith(
                episodeIndex:
                    _currentIndex(request) ?? request.numbering.indexAt(0),
              ),
              bgmId: controller.subjectId,
              tmdbId: controller.detail.tmdbId,
              tvdbId: controller.detail.tvdbId,
              onEpisodeSelected: (i) =>
                  Navigator.pop(context, (i, request.numbering.numberAt(i))),
              onClose: () => Navigator.pop(context),
            );
          },
        ),
      ),
    );
    if (context.mounted &&
        result != null &&
        controller.generation == generation) {
      onPlay(result.$1, result.$2);
    }
  }

  @override
  State<DetailEpisodes> createState() => _DetailEpisodesState();
}

class _DetailEpisodesState extends State<DetailEpisodes> {
  bool _ascending = true;
  bool _gridView = false;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final history = AppScope.of(context).history;
    final detail = controller.detail;
    final tv = Instances.isTV;
    final panel = !tv && DefaultTabController.maybeOf(context) == null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return FutureBuilder(
      future: controller.loadEpisodes(),
      initialData: controller.catalog,
      builder: (context, snapshot) {
        final catalog = snapshot.data;
        final count = catalog?.episodes.length ?? 0;
        Widget item(BuildContext _, int position) {
          final index = catalog!.numbering.indexAt(
            _ascending ? position : count - 1 - position,
          );
          final number = catalog.numbering.numberAt(index);
          final meta = resolveEpisodeDisplayMeta(
            bgmEpisode: controller.bgmEpisodes.byNumber(number),
          );
          final progress = history.getEpisodeProgress(
            catalog,
            episodeIndex: index,
            episodeNumber: number,
            bgmId: controller.subjectId,
          );
          final watched =
              progress.isFinished ||
              history.isEpisodeWatched(
                catalog.metadata['id']?.toString() ?? '',
                index,
                bgmId: controller.subjectId,
                episodeNumber: number,
              );
          final current = widget._currentIndex(catalog) == index;
          final statusLabel = current && progress.hasTimeline
              ? progress.position.toTimeString(reference: progress.duration)
              : null;
          if (panel) {
            return DetailEpisodeTile(
              number: number,
              rawTitle: catalog.episodes[index].title,
              fallbackName: meta.name,
              subtitle: progress.timelineLabel ?? meta.airDate,
              bgmId: controller.subjectId,
              tmdbId: detail.tmdbId,
              tvdbId: detail.tvdbId,
              fallbackImageUrl: detail.backgroundUrl,
              isCurrent: current,
              watched: watched,
              progressFraction: progress.fraction,
              statusLabel: statusLabel,
              grid: _gridView,
              onPressed: () => widget.onPlay(index, number),
            );
          }
          return EpisodePreviewCard(
            tv: tv,
            number: number,
            rawTitle: catalog.episodes[index].title,
            fallbackName: meta.name,
            subtitle: progress.timelineLabel ?? meta.airDate,
            bgmId: controller.subjectId,
            tmdbId: detail.tmdbId,
            tvdbId: detail.tvdbId,
            fallbackImageUrl: detail.backgroundUrl,
            height: 128,
            isCurrent: current,
            watched: watched,
            progressFraction: progress.fraction,
            statusLabel: statusLabel,
            onPressed: () => widget.onPlay(index, number),
          );
        }

        final sortLabel = _ascending ? '正序' : '倒序';
        final icon = _ascending
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded;
        void sort() => setState(() => _ascending = !_ascending);
        void toggleView() => setState(() => _gridView = !_gridView);
        void retry() => setState(controller.retryEpisodes);
        final total = '共 $count 集';
        final Widget body;
        if (snapshot.hasError) {
          body = Center(
            child: tv
                ? TvFocusableChip(label: '加载失败，重试', onPressed: retry)
                : TextButton(onPressed: retry, child: const Text('加载失败，重试')),
          );
        } else if (catalog == null) {
          body = const Center(child: CircularProgressIndicator());
        } else if (count == 0) {
          body = const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('暂无剧集信息')),
          );
        } else if (tv) {
          body = ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 12),
            itemCount: count,
            separatorBuilder: (_, _) => const SizedBox(width: 16),
            itemBuilder: item,
          );
        } else if (panel) {
          final compact = widget.fitsAboveFacts;
          final Widget list = _gridView
              ? GridView.builder(
                  primary: false,
                  shrinkWrap: compact,
                  physics: compact
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 170,
                    childAspectRatio: 16 / 9.5,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemCount: count,
                  itemBuilder: item,
                )
              : ListView.separated(
                  primary: false,
                  shrinkWrap: compact,
                  physics: compact
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
                  itemCount: count,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: item,
                );
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
                child: Row(
                  spacing: 8,
                  children: [
                    Text(
                      '选集',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colors.onSurface.withValues(
                              alpha: isDark ? .07 : .05,
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            total,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: colors.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (count > 1) ...[
                      PlatformTooltip(
                        message: _gridView ? '列表视图' : '网格视图',
                        child: IconButton(
                          onPressed: toggleView,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 30,
                            height: 30,
                          ),
                          icon: Icon(
                            _gridView
                                ? Icons.view_list_rounded
                                : Icons.grid_view_rounded,
                            size: 17,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: sort,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: Icon(icon, size: 15),
                        label: Text(
                          sortLabel,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: colors.onSurface.withValues(alpha: isDark ? .07 : .06),
              ),
              if (compact) list else Expanded(child: list),
            ],
          );
        } else {
          final grid = GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 300,
              childAspectRatio: 16 / 9,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
            ),
            itemCount: count,
            itemBuilder: item,
          );
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                child: Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: Text(
                        total,
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ),
                    if (count > 1)
                      TextButton.icon(
                        onPressed: sort,
                        icon: Icon(icon, size: 18),
                        label: Text(sortLabel),
                      ),
                  ],
                ),
              ),
              Expanded(child: grid),
            ],
          );
        }
        return tv
            ? TvDetailSection(
                title: '选集',
                subtitle: count == 0 ? null : total,
                trailing: count > 1
                    ? TvFocusableChip(
                        label: sortLabel,
                        icon: icon,
                        fontSize: 14,
                        onPressed: sort,
                      )
                    : null,
                child: SizedBox(height: 160, child: body),
              )
            : body;
      },
    );
  }
}

final _ordinalEpisodeTitle = RegExp(
  r'^(?:第\s*|(?:episode|ep|e)\.?\s*)?(\d+)\s*[集话話章回]?$',
  caseSensitive: false,
);

/// 桌面端详情右侧栏使用的紧凑分集条目，支持列表与数字网格两种视图。
class DetailEpisodeTile extends StatelessWidget {
  const DetailEpisodeTile({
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
    this.watched = false,
    this.progressFraction = 0,
    this.statusLabel,
    this.grid = false,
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
  final bool watched;
  final double progressFraction;
  final String? statusLabel;
  final bool grid;
  final VoidCallback onPressed;

  bool _isRedundantOrdinal(String title) {
    if (number == null) return false;
    final match = _ordinalEpisodeTitle.firstMatch(title.trim());
    return match != null && int.tryParse(match[1]!) == number;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return EpisodeStillBuilder(
      bgmId: bgmId,
      tmdbId: tmdbId,
      tvdbId: tvdbId,
      number: number,
      builder: (context, still) {
        final resolvedName =
            resolveEpisodeDisplayMeta(
              still: still,
              preferStillName: true,
            ).name ??
            fallbackName ??
            rawTitle;
        final hasDistinctName =
            resolvedName.isNotEmpty && !_isRedundantOrdinal(resolvedName);
        final displayTitle = hasDistinctName
            ? resolvedName
            : (number != null ? '第 $number 集' : rawTitle);
        final dimmed = watched && !isCurrent;
        if (grid) {
          return _buildGridTile(
            context,
            still: still,
            displayTitle: displayTitle,
            hasDistinctName: hasDistinctName,
            colors: colors,
            isDark: isDark,
            dimmed: dimmed,
          );
        }
        return _buildListTile(
          context,
          still: still,
          displayTitle: displayTitle,
          colors: colors,
          isDark: isDark,
          dimmed: dimmed,
        );
      },
    );
  }

  Widget _episodeIndexBadge(ColorScheme colors) {
    final label = number?.toString().padLeft(2, '0');
    if (label == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .54),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          if (isCurrent)
            Icon(Icons.play_arrow_rounded, size: 11, color: colors.primary),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              height: 1.15,
              fontWeight: FontWeight.w600,
              color: isCurrent
                  ? colors.primary
                  : Colors.white.withValues(alpha: .90),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListTile(
    BuildContext context, {
    required Map<String, dynamic>? still,
    required String displayTitle,
    required ColorScheme colors,
    required bool isDark,
    required bool dimmed,
  }) {
    final primary = colors.primary;
    final subParts = [
      if (watched) '已看' else ?statusLabel,
      if (subtitle != null && subtitle!.isNotEmpty && subtitle != statusLabel)
        subtitle!,
    ];
    final metaLine = subParts.isEmpty ? null : subParts.join(' · ');
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: isCurrent
          ? BorderSide(color: primary.withValues(alpha: .42))
          : BorderSide.none,
    );
    return Material(
      color: isCurrent
          ? primary.withValues(alpha: isDark ? .14 : .09)
          : Colors.transparent,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        hoverColor: colors.onSurface.withValues(alpha: isDark ? .06 : .04),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Row(
            spacing: 10,
            children: [
              _buildListThumbnail(context, still, colors, dimmed),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 4,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: metaLine == null ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.28,
                        fontWeight: FontWeight.w600,
                        color: isCurrent
                            ? primary
                            : colors.onSurface.withValues(
                                alpha: dimmed ? .58 : .92,
                              ),
                      ),
                    ),
                    if (metaLine != null)
                      Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: progressFraction > 0 && isCurrent
                              ? primary.withValues(alpha: .9)
                              : colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListThumbnail(
    BuildContext context,
    Map<String, dynamic>? still,
    ColorScheme colors,
    bool dimmed,
  ) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Container(
      width: 88,
      height: 50,
      foregroundDecoration: isCurrent
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: colors.primary.withValues(alpha: .72),
                width: 1.2,
              ),
            )
          : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: dimmed ? .68 : 1,
              child: EpisodeStillImage(
                still: still,
                fallbackUrl: fallbackImageUrl,
                memCacheWidth: (176 * dpr).ceil(),
                fallbackIcon: Icons.play_circle_outline_rounded,
                fallbackIconSize: 20,
              ),
            ),
            if (number != null)
              Positioned(
                left: 4,
                bottom: progressFraction > 0 ? 5 : 4,
                child: _episodeIndexBadge(colors),
              ),
            if (watched && !isCurrent)
              Positioned(
                top: 4,
                right: 4,
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: .50),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Icon(
                    Icons.check_rounded,
                    size: 10.5,
                    color: Colors.white.withValues(alpha: .88),
                  ),
                ),
              ),
            if (progressFraction > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 2.5,
                child: ColoredBox(
                  color: Colors.white.withValues(alpha: .24),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: progressFraction.clamp(0.0, 1.0),
                      heightFactor: 1.0,
                      child: ColoredBox(color: colors.primary),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridTile(
    BuildContext context, {
    required Map<String, dynamic>? still,
    required String displayTitle,
    required bool hasDistinctName,
    required ColorScheme colors,
    required bool isDark,
    required bool dimmed,
  }) {
    final primary = colors.primary;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final tooltipParts = [
      if (number != null) '第 $number 集',
      if (hasDistinctName) displayTitle,
      if (watched) '已看' else ?statusLabel,
    ];
    final radius = BorderRadius.circular(8);
    return PlatformTooltip(
      message: tooltipParts.isEmpty ? rawTitle : tooltipParts.join(' · '),
      child: Container(
        foregroundDecoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: isCurrent
                ? primary.withValues(alpha: .85)
                : colors.onSurface.withValues(alpha: isDark ? .12 : .08),
            width: isCurrent ? 1.5 : 0.8,
          ),
        ),
        child: Material(
          color: colors.onSurface.withValues(alpha: isDark ? .06 : .04),
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  opacity: dimmed ? .68 : 1,
                  child: EpisodeStillImage(
                    still: still,
                    fallbackUrl: fallbackImageUrl,
                    memCacheWidth: (180 * dpr).ceil(),
                    fallbackIcon: Icons.play_circle_outline_rounded,
                    fallbackIconSize: 22,
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: .78),
                      ],
                      stops: const [.38, 1],
                    ),
                  ),
                ),
                if (number != null)
                  Positioned(
                    top: 5,
                    left: 5,
                    child: _episodeIndexBadge(colors),
                  ),
                if ((watched && !isCurrent) || statusLabel != null)
                  Positioned(
                    top: 5,
                    right: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4.5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .52),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: watched && !isCurrent
                          ? Icon(
                              Icons.check_rounded,
                              size: 10.5,
                              color: Colors.white.withValues(alpha: .88),
                            )
                          : Text(
                              statusLabel!,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: .9),
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                    ),
                  ),
                Positioned(
                  left: 6,
                  right: 6,
                  bottom: progressFraction > 0 ? 6 : 5,
                  child: Text(
                    displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: Colors.white.withValues(alpha: dimmed ? .70 : .94),
                    ),
                  ),
                ),
                if (progressFraction > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2.5,
                    child: ColoredBox(
                      color: Colors.white.withValues(alpha: .24),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: progressFraction.clamp(0.0, 1.0),
                          heightFactor: 1.0,
                          child: ColoredBox(color: primary),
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
  }
}
