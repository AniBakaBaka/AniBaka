import 'package:flutter/material.dart';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/api_config.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/presentation/desktop_player_colors.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/app_network_image.dart';

final _ordinalTitle = RegExp(
  r'^(?:第\s*|(?:episode|ep|e)\.?\s*)?(\d+)\s*[集话話章回]?$',
  caseSensitive: false,
);

class EpisodeStillBuilder extends StatefulWidget {
  EpisodeStillBuilder({
    required this.bgmId,
    required this.number,
    required this.builder,
    this.tmdbId,
    this.tvdbId,
  }) : super(
         key: ValueKey((ApiConfig.server.value, bgmId, tmdbId, tvdbId, number)),
       );

  final int? bgmId, tmdbId, number;
  final String? tvdbId;
  final Widget Function(BuildContext, Map<String, dynamic>?) builder;

  @override
  State<EpisodeStillBuilder> createState() => _EpisodeStillBuilderState();
}

class _EpisodeStillBuilderState extends State<EpisodeStillBuilder> {
  late final still =
      widget.number != null &&
          ((widget.bgmId ?? 0) > 0 ||
              (widget.tmdbId ?? 0) > 0 ||
              (widget.tvdbId?.isNotEmpty ?? false))
      ? AniBakaApi.getEpisodeStills(
          bgmId: widget.bgmId,
          tmdbId: widget.tmdbId,
          tvdbId: widget.tvdbId,
          episode: widget.number!,
        )
      : null;

  @override
  Widget build(BuildContext context) => still == null
      ? widget.builder(context, null)
      : FutureBuilder(
          future: still,
          builder: (context, snapshot) =>
              widget.builder(context, snapshot.data),
        );
}

enum EpisodeDownloadState {
  available(Icons.radio_button_unchecked, '未选择缓存'),
  selected(Icons.check_circle_rounded, '已选择缓存'),
  queued(Icons.download_done_rounded, '已在缓存列表');

  const EpisodeDownloadState(this.icon, this.label);
  final IconData icon;
  final String label;
}

/// 播放页、选集面板和缓存面板共用剧照与播放状态。
class EpisodeStillCard extends StatelessWidget {
  const EpisodeStillCard({
    required this.content,
    required this.rawTitle,
    required this.number,
    required this.playing,
    required this.watched,
    required this.onTap,
    this.onLongPress,
    this.textColor,
    this.downloadState,
    super.key,
  });

  final PlaybackContent content;
  final String rawTitle;
  final int? number;
  final bool playing, watched;
  final Color? textColor;
  final EpisodeDownloadState? downloadState;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = findBgmEpisode(content.bgmEpisodes, number);
    final name = resolveEpisodeDisplayMeta(bgmEpisode: detail).name;
    final title = number != null && name != null
        ? '${number.toString().padLeft(2, '0')}  $name'
        : trimmed(rawTitle) ?? '未命名分集';
    final base = textColor ?? theme.colorScheme.onSurface;
    final dimmed = watched && !playing;
    final highlighted = downloadState == null
        ? playing
        : downloadState == EpisodeDownloadState.selected;
    final radius = BorderRadius.circular(10);
    return Material(
      color: base.withValues(alpha: 0.07),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: dimmed ? 0.5 : 1,
              child: EpisodeStillBuilder(
                bgmId: content.bgmInfo.subjectId,
                tmdbId: toInt(content.data['tmdbId']),
                tvdbId: trimmed(content.data['tvdbId']),
                number: number,
                builder: (_, still) => _EpisodeStill(
                  still: still,
                  cover: content.coverImageUrl,
                  base: base,
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.4, 1],
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.78),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 7,
              right: 7,
              bottom: 6,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: dimmed ? Colors.white60 : Colors.white,
                ),
              ),
            ),
            if (downloadState case final state?)
              Positioned(
                top: 6,
                left: 6,
                child: CircleAvatar(
                  radius: 10,
                  backgroundColor: Colors.black54,
                  child: Icon(
                    state.icon,
                    semanticLabel: state.label,
                    color: Colors.white,
                    size: 16,
                  ),
                ),
              ),
            if (playing || watched)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: IconTheme(
                    data: const IconThemeData(size: 12, color: Colors.white),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 2,
                      children: [
                        if (playing)
                          const Icon(
                            Icons.play_arrow_rounded,
                            semanticLabel: '正在播放',
                          ),
                        if (watched)
                          const Icon(Icons.check_rounded, semanticLabel: '已看'),
                      ],
                    ),
                  ),
                ),
              ),
            if (highlighted)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(
                      color: theme.colorScheme.primary,
                      width: 2,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

typedef EpisodeDisplayMeta = ({
  String? name,
  String airDate,
  String? overview,
});

EpisodeDisplayMeta resolveEpisodeDisplayMeta({
  Map<String, dynamic>? bgmEpisode,
  Map<String, dynamic>? still,
  bool preferStillName = false,
}) => (
  name: preferStillName
      ? (trimmed(still?['name']) ??
            trimmed(bgmEpisode?['name_cn']) ??
            trimmed(bgmEpisode?['name']))
      : (trimmed(bgmEpisode?['name_cn']) ??
            trimmed(bgmEpisode?['name']) ??
            trimmed(still?['name'])),
  airDate:
      trimmed(bgmEpisode?['airdate']) ?? trimmed(still?['air_date']) ?? '',
  overview: trimmed(still?['overview']) ?? trimmed(bgmEpisode?['desc']),
);

String? resolveEpisodeStillUrl(
  Map<String, dynamic>? still, {
  bool preferFull = false,
}) => preferFull
    ? (trimmed(still?['still_url']) ?? trimmed(still?['still_thumb']))
    : (trimmed(still?['still_thumb']) ?? trimmed(still?['still_url']));

/// 统一的剧集剧照组件：支持主剧照 -> 封面图 -> 占位图标的多级回退。
class EpisodeStillImage extends StatelessWidget {
  const EpisodeStillImage({
    this.still,
    this.url,
    this.fallbackUrl,
    this.preferFull = false,
    this.memCacheWidth = 320,
    this.placeholderColor,
    this.fallbackIcon = Icons.movie_outlined,
    this.fallbackIconSize = 20,
    this.fallbackIconColor,
    this.fadeInDuration,
    super.key,
  });

  final Map<String, dynamic>? still;
  final String? url;
  final String? fallbackUrl;
  final bool preferFull;
  final int memCacheWidth;
  final Color? placeholderColor;
  final IconData fallbackIcon;
  final double fallbackIconSize;
  final Color? fallbackIconColor;
  final Duration? fadeInDuration;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final bg = placeholderColor ?? onSurface.withValues(alpha: 0.08);
    final placeholder = ColoredBox(
      color: bg,
      child: Center(
        child: Icon(
          fallbackIcon,
          size: fallbackIconSize,
          color: fallbackIconColor ?? onSurface.withValues(alpha: 0.28),
        ),
      ),
    );
    Widget buildImage(String? targetUrl, Widget fallback) {
      if (targetUrl == null || targetUrl.isEmpty) return fallback;
      return AppNetworkImage(
        imageUrl: targetUrl,
        fit: BoxFit.cover,
        memCacheWidth: memCacheWidth,
        fadeInDuration: fadeInDuration,
        placeholder: fallback,
        errorWidget: fallback,
      );
    }

    final primary = url ?? resolveEpisodeStillUrl(still, preferFull: preferFull);
    final secondary = (fallbackUrl != null && fallbackUrl != primary)
        ? fallbackUrl
        : null;
    return buildImage(primary, buildImage(secondary, placeholder));
  }
}

class _EpisodeStill extends StatelessWidget {
  const _EpisodeStill({
    required this.still,
    required this.cover,
    required this.base,
  });

  final Map<String, dynamic>? still;
  final String? cover;
  final Color base;

  @override
  Widget build(BuildContext context) => EpisodeStillImage(
    still: still,
    fallbackUrl: cover,
    placeholderColor: base.withValues(alpha: 0.08),
    fallbackIconColor: base.withValues(alpha: 0.28),
    fadeInDuration: const Duration(milliseconds: 150),
  );
}

class EpisodeLineSelector extends StatelessWidget {
  const EpisodeLineSelector({
    required this.request,
    required this.indexes,
    required this.onChanged,
    this.onDarkSurface = false,
    super.key,
  });

  final PlaybackRequest request;
  final List<int> indexes;
  final ValueChanged<int> onChanged;
  final bool onDarkSurface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final desktop = onDarkSurface && Instances.isDesktopPlatform;
    final foreground = desktop
        ? DesktopPlayerColors.playing
        : onDarkSurface
        ? Colors.white
        : colors.onSurface;
    final background = desktop
        ? DesktopPlayerColors.idleLine
        : onDarkSurface
        ? const Color(0xFF303034)
        : colors.surfaceContainerHigh;
    final selectedForeground = desktop
        ? DesktopPlayerColors.accent
        : colors.onPrimary;
    final selectedBackground = desktop
        ? DesktopPlayerColors.selectedLine
        : colors.primary;
    return SizedBox(
      height: 32,
      child: ListView.separated(
        primary: false,
        scrollDirection: Axis.horizontal,
        itemCount: indexes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final line = indexes[i];
          final selected = line == (request.lineIndex ?? 1);
          return ChoiceChip(
            selected: selected,
            showCheckmark: false,
            label: Text(request.lineNameAt(line) ?? '线路 $line'),
            labelStyle: theme.textTheme.labelLarge?.copyWith(
              color: selected ? selectedForeground : foreground,
              fontSize: 12,
            ),
            selectedColor: selectedBackground,
            backgroundColor: background,
            side: BorderSide(
              color: selected
                  ? (desktop
                        ? DesktopPlayerColors.selectedBorder
                        : colors.primary)
                  : foreground.withValues(alpha: 0.22),
            ),
            onSelected: (select) {
              if (select) onChanged(line);
            },
            visualDensity: VisualDensity.compact,
          );
        },
      ),
    );
  }
}

/// 选集网格中的单集卡片。
class EpisodeItem extends StatelessWidget {
  final int? number;
  final String rawTitle;
  final bool isSelected;
  final bool isWatched;
  final Color? selectedColor;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Color? textColor;

  const EpisodeItem({
    required this.rawTitle,
    required this.number,
    super.key,
    this.isSelected = false,
    this.isWatched = false,
    this.selectedColor,
    this.onTap,
    this.onLongPress,
    this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = textColor ?? theme.colorScheme.onSurface;
    final accent = selectedColor ?? theme.colorScheme.primary;
    final ordinal = _ordinalTitle.firstMatch(rawTitle.trim());
    final title =
        number != null && ordinal != null && int.tryParse(ordinal[1]!) == number
        ? ''
        : rawTitle;

    final foreground = isSelected
        ? accent
        : base.withValues(alpha: isWatched ? 0.35 : 0.85);

    return Material(
      color: isSelected
          ? accent.withValues(alpha: 0.12)
          : base.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (number != null || isSelected || isWatched)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (number != null)
                      Text(
                        number.toString().padLeft(2, '0'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: foreground,
                          fontSize: title.isEmpty ? 15 : 12,
                          fontWeight: isSelected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    if (isSelected) ...[
                      const SizedBox(width: 3),
                      Icon(
                        Icons.play_arrow_rounded,
                        semanticLabel: '正在播放',
                        size: 13,
                        color: foreground,
                      ),
                    ],
                    if (isWatched) ...[
                      const SizedBox(width: 3),
                      Icon(
                        Icons.done_rounded,
                        semanticLabel: '已看',
                        size: 12,
                        color: base.withValues(alpha: 0.45),
                      ),
                    ],
                  ],
                ),
              if (title.isNotEmpty)
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: foreground.withValues(alpha: 0.7),
                    fontSize: 10,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 播放页选集工具栏：更新信息、排序方向、展开全部。
Widget buildEpisodeToolbar({
  required BuildContext context,
  required bool sortAscending,
  required VoidCallback onSortDirectionChanged,
  required VoidCallback onShowVideoList,
  required int episodeCount,
  String? updateTime,
}) {
  final primary = Theme.of(context).colorScheme.primary;
  final info = updateTime == null || updateTime.isEmpty
      ? '$episodeCount 集'
      : '$episodeCount 集 · ${formatDate(updateTime)}';

  return Row(
    children: [
      const Text(
        '选集',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              info,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 10,
                color: primary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
      IconButton(
        onPressed: onSortDirectionChanged,
        visualDensity: VisualDensity.compact,
        icon: Icon(
          sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
          size: 16,
          color: primary,
        ),
      ),
      IconButton(
        onPressed: onShowVideoList,
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.keyboard_arrow_down, color: primary),
      ),
    ],
  );
}

/// 两种布局按需构建同一份播放目录。
Widget buildEpisodeList({
  required PlaybackContent content,
  required bool wide,
  required bool ascending,
  required ValueChanged<int> onEpisodeChanged,
  ValueChanged<int>? onMark,
}) {
  final episodes = content.videoList;
  final current = content.currPlayIndex;
  final numbering = content.episodeNumbering;
  Widget item(BuildContext _, int position) {
    final index = ascending ? position : episodes.length - 1 - position;
    return EpisodeStillCard(
      content: content,
      rawTitle: episodes[index].title,
      number: numbering.numberAt(index),
      playing: index == current,
      watched: content.isEpisodeWatched(index),
      onTap: () => onEpisodeChanged(index),
      onLongPress: onMark == null ? null : () => onMark(index),
    );
  }

  if (!wide) {
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 72,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          itemExtent: 136,
          itemCount: episodes.length,
          itemBuilder: (context, i) => Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: item(context, i),
          ),
        ),
      ),
    );
  }
  return SliverMainAxisGroup(
    slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                '选集列表',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              Text(
                '${episodes.isEmpty ? 0 : current + 1}/${episodes.length}',
                style: const TextStyle(fontSize: 13),
              ),
            ],
          ),
        ),
      ),
      SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          childAspectRatio: 16 / 9,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
        itemCount: episodes.length,
        itemBuilder: item,
      ),
    ],
  );
}
