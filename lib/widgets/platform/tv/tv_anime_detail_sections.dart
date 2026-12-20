import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/anime_detail/anime_detail_comments.dart';
import 'package:baka/widgets/anime_detail/character_detail_sheet.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

/// 合并同一制作人员的多条职位记录，优先按核心制作岗位排序。
typedef TvStaffEntry = ({
  int id,
  String name,
  String nameCn,
  int type,
  String info,
  List<String> relations,
  List<String> careers,
  String imageUrl,
  String epsText,
});

const _staffRolePriority = <String, int>{
  '动画制作': 0,
  '原作': 1,
  '总导演': 2,
  '导演': 3,
  '系列构成': 4,
  '脚本': 5,
  '人物设定': 6,
  '人物原案': 7,
  '音乐': 8,
  '音乐制作': 9,
  '总作画监督': 10,
  '作画监督': 11,
  '美术监督': 12,
  '色彩设计': 13,
  '摄影监督': 14,
  '音响监督': 15,
  '剪辑': 16,
  '总制片人': 17,
  '执行制片人': 18,
  '制片人': 19,
  '企画': 20,
  '分镜': 21,
  '演出': 22,
};

int _staffPriority(List<String> relations) {
  var best = 100;
  for (final relation in relations) {
    final rank = _staffRolePriority[relation];
    if (rank != null && rank < best) best = rank;
  }
  return best;
}

List<TvStaffEntry> mergeBgmStaff(List<Map<String, dynamic>> raw) {
  final order = <Object>[];
  final grouped = <Object, TvStaffEntry>{};

  for (final item in raw) {
    final name = trimmed(item['name']) ?? '';
    final nameCn = trimmed(item['nameCN']) ?? '';
    if (name.isEmpty && nameCn.isEmpty) continue;
    final resolvedName = name.isNotEmpty ? name : nameCn;
    final id = toInt(item['id']) ?? 0;
    final key = id > 0 ? id : resolvedName;
    final relation = trimmed(item['relation']) ?? '';
    final type = toInt(item['type']) ?? 1;
    final info = trimmed(item['info']) ?? '';
    final images = item['images'] as Map?;
    final imageUrl =
        trimmed(images?['large']) ??
        trimmed(images?['medium']) ??
        trimmed(images?['grid']) ??
        '';
    final careers = [
      for (final career in item['career'] as List? ?? const [])
        ?trimmed(career),
    ];
    final epsRaw = item['eps'];
    final epsText = switch (epsRaw) {
      final String text => text.trim(),
      final List list =>
        list
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .join(', '),
      _ => '',
    };

    final existing = grouped[key];
    if (existing == null) {
      order.add(key);
      grouped[key] = (
        id: id,
        name: resolvedName,
        nameCn: nameCn,
        type: type,
        info: info,
        relations: [if (relation.isNotEmpty) relation],
        careers: careers,
        imageUrl: imageUrl,
        epsText: epsText,
      );
      continue;
    }

    if (relation.isNotEmpty && !existing.relations.contains(relation)) {
      existing.relations.add(relation);
    }
    for (final career in careers) {
      if (!existing.careers.contains(career)) {
        existing.careers.add(career);
      }
    }
    if ((existing.imageUrl.isEmpty && imageUrl.isNotEmpty) ||
        (existing.epsText.isEmpty && epsText.isNotEmpty) ||
        (existing.nameCn.isEmpty && nameCn.isNotEmpty) ||
        (existing.info.isEmpty && info.isNotEmpty)) {
      grouped[key] = (
        id: existing.id,
        name: existing.name,
        nameCn: existing.nameCn.isNotEmpty ? existing.nameCn : nameCn,
        type: existing.type,
        info: existing.info.isNotEmpty ? existing.info : info,
        relations: existing.relations,
        careers: existing.careers,
        imageUrl: existing.imageUrl.isNotEmpty ? existing.imageUrl : imageUrl,
        epsText: existing.epsText.isNotEmpty ? existing.epsText : epsText,
      );
    }
  }

  final indexed = [
    for (var i = 0; i < order.length; i++)
      (index: i, entry: grouped[order[i]]!),
  ];
  indexed.sort((a, b) {
    final diff = _staffPriority(
      a.entry.relations,
    ).compareTo(_staffPriority(b.entry.relations));
    return diff != 0 ? diff : a.index.compareTo(b.index);
  });
  return [for (final item in indexed) item.entry];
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
    final primaryColor = Theme.of(context).colorScheme.primary;
    final pos = progress?.position ?? Duration.zero;
    final dur = progress?.duration ?? Duration.zero;
    final hasTimeline = dur > Duration.zero && pos > Duration.zero;
    final fraction = hasTimeline
        ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final isFinished = progress?.isFinished ?? false;
    final epNumber =
        progress?.episodeNumber ??
        (progress != null ? progress!.episodeIndex + 1 : fallbackEpisodeNumber);

    final titleLabel = hasTimeline
        ? (epNumber != null
              ? (isFinished ? '第 $epNumber 集 · 已看完' : '继续 第 $epNumber 集')
              : (isFinished ? '已看完' : '继续播放'))
        : (epNumber != null ? '播放 第 $epNumber 集' : '开始播放');
    final timeLabel = hasTimeline
        ? '${pos.toTimeString(reference: dur)} / ${dur.toTimeString()}'
        : (pos > Duration.zero ? pos.toTimeString() : null);

    final textShadow = context.isTvDark
        ? [
            Shadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 6,
              offset: const Offset(0, 1),
            ),
          ]
        : null;

    return TvFocusable(
      autofocus: autofocus,
      focusNode: focusNode,
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(29),
      focusScale: 1.06,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: timeLabel != null ? 212 : 148,
          maxWidth: 264,
        ),
        child: SizedBox(
          height: 58,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.tvTextColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(29),
              border: Border.all(
                color: fraction > 0
                    ? primaryColor.withValues(alpha: 0.55)
                    : context.tvTextColor.withValues(alpha: 0.22),
                width: 1.5,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (fraction > 0) ...[
                    Positioned.fill(
                      child: FractionallySizedBox(
                        key: const ValueKey('tv_play_progress_fill'),
                        alignment: Alignment.centerLeft,
                        widthFactor: fraction,
                        heightFactor: 1.0,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                primaryColor.withValues(
                                  alpha: context.isTvDark ? 0.40 : 0.22,
                                ),
                                primaryColor.withValues(
                                  alpha: context.isTvDark ? 0.66 : 0.42,
                                ),
                              ],
                            ),
                            border: fraction < 1.0
                                ? Border(
                                    right: BorderSide(
                                      color: primaryColor.withValues(
                                        alpha: 0.95,
                                      ),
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
                        color: context.tvTextColor.withValues(alpha: 0.12),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: fraction,
                            heightFactor: 1.0,
                            child: ColoredBox(color: primaryColor),
                          ),
                        ),
                      ),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.play_arrow_rounded,
                          color: context.tvTextColor,
                          size: 28,
                        ),
                        const SizedBox(width: 8),
                        if (timeLabel != null)
                          Flexible(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  titleLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: context.tvTextColor,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    height: 1.15,
                                    shadows: textShadow,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.schedule_rounded,
                                      size: 12,
                                      color: context.tvTextColor.withValues(
                                        alpha: 0.86,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        timeLabel,
                                        key: const ValueKey(
                                          'tv_play_progress_time',
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: context.tvTextColor.withValues(
                                            alpha: 0.9,
                                          ),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          height: 1.1,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                          shadows: textShadow,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          )
                        else
                          Flexible(
                            child: Text(
                              titleLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tvTextColor,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                shadows: textShadow,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一的 TV 详情分区外壳：带主题色竖条标题、计数副标和焦点激活回调。
class TvDetailSection extends StatelessWidget {
  const TvDetailSection({
    required this.title,
    required this.child,
    this.subtitle,
    this.trailing,
    this.onFocused,
    super.key,
  });

  final String title;
  final Widget child;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onFocused;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) onFocused?.call();
      },
      child: Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 18,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    title,
                    style: TextStyle(
                      color: context.tvTextColor,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: context.tvTextSecondaryColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  if (trailing != null) ...[const Spacer(), trailing!],
                ],
              ),
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

/// 1. 选集分区（复用 TvEpisodeCard 与 TvFocusableChip）
class TvDetailEpisodesSection extends StatefulWidget {
  const TvDetailEpisodesSection({
    required this.active,
    required this.catalog,
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.bgmEpisodes,
    required this.fallbackImageUrl,
    required this.progressForEpisode,
    required this.isWatched,
    required this.onEpisodeSelected,
    required this.onFocused,
    this.bgmId,
    this.tmdbId,
    this.tvdbId,
    this.currentEpisodeIndex,
    this.currentEpisodeNumber,
    super.key,
  });

  final bool active;
  final PlaybackRequest? catalog;
  final bool loading;
  final Object? error;
  final VoidCallback onRetry;
  final List<Map<String, dynamic>> bgmEpisodes;
  final int? bgmId;
  final int? tmdbId;
  final String? tvdbId;
  final String fallbackImageUrl;
  final int? currentEpisodeIndex;
  final int? currentEpisodeNumber;
  final EpisodePlaybackProgress Function(int episodeIndex, int? episodeNumber)
  progressForEpisode;
  final bool Function(int episodeIndex, int? episodeNumber) isWatched;
  final void Function(int episodeIndex, int? episodeNumber) onEpisodeSelected;
  final VoidCallback onFocused;

  @override
  State<TvDetailEpisodesSection> createState() =>
      _TvDetailEpisodesSectionState();
}

class _TvDetailEpisodesSectionState extends State<TvDetailEpisodesSection> {
  bool _sortAscending = true;

  @override
  Widget build(BuildContext context) {
    final episodes = widget.catalog?.episodes ?? const <PlaybackEpisode>[];
    final numbering = widget.catalog?.numbering;

    return TvDetailSection(
      title: '选集',
      subtitle: episodes.isNotEmpty ? '共 ${episodes.length} 集' : null,
      onFocused: widget.onFocused,
      trailing: episodes.length > 1
          ? TvFocusableChip(
              label: _sortAscending ? '正序' : '倒序',
              icon: _sortAscending
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              fontSize: 13,
              onPressed: () => setState(() => _sortAscending = !_sortAscending),
            )
          : null,
      child: _buildBody(context, episodes, numbering),
    );
  }

  Widget _buildBody(
    BuildContext context,
    List<PlaybackEpisode> episodes,
    EpisodeNumbering? numbering,
  ) {
    if (episodes.isEmpty && (widget.loading || !widget.active)) {
      return _TvLoadingSection(
        height: 152,
        active: widget.active,
        focusableEntry: !widget.active,
        onEntryPressed: widget.onFocused,
      );
    }
    if (widget.error != null && episodes.isEmpty) {
      return _TvRetryChip(label: '剧集加载失败，点击重试', onPressed: widget.onRetry);
    }
    if (episodes.isEmpty || numbering == null) {
      return const _TvEmptyHint('暂无剧集信息');
    }

    return SizedBox(
      height: 152,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
        itemCount: episodes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 16),
        itemBuilder: (context, position) {
          final displayPos = _sortAscending
              ? position
              : episodes.length - 1 - position;
          final episodeIndex = numbering.indexAt(displayPos);
          final episode = episodes[episodeIndex];
          final number = numbering.numberAt(episodeIndex);
          final bgmEpisode = findBgmEpisode(widget.bgmEpisodes, number);
          final progress = widget.progressForEpisode(episodeIndex, number);
          final hasTimeline =
              progress.duration > Duration.zero &&
              progress.position > Duration.zero;
          final fraction = hasTimeline
              ? (progress.position.inMilliseconds /
                        progress.duration.inMilliseconds)
                    .clamp(0.0, 1.0)
              : 0.0;
          final watched =
              progress.isFinished || widget.isWatched(episodeIndex, number);
          final isCurrent =
              (widget.currentEpisodeNumber != null &&
                  number == widget.currentEpisodeNumber) ||
              (widget.currentEpisodeNumber == null &&
                  widget.currentEpisodeIndex == episodeIndex);
          final bgmName =
              trimmed(bgmEpisode?['name_cn']) ?? trimmed(bgmEpisode?['name']);
          final subtitle = hasTimeline
              ? '${progress.position.toTimeString(reference: progress.duration)} / ${progress.duration.toTimeString()}'
              : trimmed(bgmEpisode?['airdate']);

          return TvEpisodeCard(
            number: number,
            rawTitle: episode.title,
            fallbackName: bgmName,
            subtitle: subtitle,
            bgmId: widget.bgmId,
            tmdbId: widget.tmdbId,
            tvdbId: widget.tvdbId,
            fallbackImageUrl: widget.fallbackImageUrl,
            isCurrent: isCurrent,
            watched: watched,
            progressFraction: fraction,
            statusLabel: isCurrent && hasTimeline
                ? progress.position.toTimeString(reference: progress.duration)
                : null,
            height: 128,
            onPressed: () => widget.onEpisodeSelected(episodeIndex, number),
          );
        },
      ),
    );
  }
}

/// 2. 角色分区（复用 CharacterCard 与 CharacterDetailContent）
class TvDetailCharactersSection extends StatelessWidget {
  const TvDetailCharactersSection({
    required this.active,
    required this.future,
    required this.onRetry,
    required this.onFocused,
    super.key,
  });

  final bool active;
  final Future<List<Map<String, dynamic>>>? future;
  final VoidCallback onRetry;
  final VoidCallback onFocused;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: active ? future : null,
      builder: (context, snapshot) {
        final loading =
            !active ||
            future == null ||
            snapshot.connectionState != ConnectionState.done;
        final items = snapshot.data ?? const <Map<String, dynamic>>[];

        return TvDetailSection(
          title: '角色',
          subtitle: items.isNotEmpty ? '${items.length} 位' : null,
          onFocused: onFocused,
          child: loading
              ? _TvLoadingSection(height: 268, active: active)
              : snapshot.hasError
              ? _TvRetryChip(label: '角色加载失败，点击重试', onPressed: onRetry)
              : items.isEmpty
              ? const _TvEmptyHint('暂无角色信息')
              : SizedBox(
                  height: 268,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 40,
                      vertical: 10,
                    ),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final character = items[index];
                      return TvFocusable(
                        onPressed: () => _showTvDialog(
                          context,
                          maxWidth: 720,
                          maxHeight: 480,
                          child: CharacterDetailContent(character: character),
                        ),
                        borderRadius: BorderRadius.circular(14),
                        focusScale: 1.05,
                        focusBorderWidth: 2.5,
                        child: Container(
                          width: 138,
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: context.tvHighlightColor(0.05),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: CharacterCard(character: character),
                        ),
                      );
                    },
                  ),
                ),
        );
      },
    );
  }
}

/// 3. 制作人员分区（复用 BgmNetImage 与 TvFocusableChip）
class TvDetailStaffSection extends StatelessWidget {
  const TvDetailStaffSection({
    required this.active,
    required this.future,
    required this.onRetry,
    required this.onFocused,
    super.key,
  });

  final bool active;
  final Future<List<Map<String, dynamic>>>? future;
  final VoidCallback onRetry;
  final VoidCallback onFocused;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: active ? future : null,
      builder: (context, snapshot) {
        final loading =
            !active ||
            future == null ||
            snapshot.connectionState != ConnectionState.done;
        final staff = snapshot.hasData
            ? mergeBgmStaff(snapshot.data!)
            : const <TvStaffEntry>[];

        return TvDetailSection(
          title: '制作人员',
          subtitle: staff.isNotEmpty ? '${staff.length} 位' : null,
          onFocused: onFocused,
          child: loading
              ? _TvLoadingSection(height: 112, active: active)
              : snapshot.hasError
              ? _TvRetryChip(label: '制作人员加载失败，点击重试', onPressed: onRetry)
              : staff.isEmpty
              ? const _TvEmptyHint('暂无制作人员信息')
              : SizedBox(
                  height: 112,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 40,
                      vertical: 10,
                    ),
                    itemCount: staff.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, index) {
                      final entry = staff[index];
                      final displayName = entry.nameCn.isNotEmpty
                          ? entry.nameCn
                          : entry.name;
                      final relationText = entry.relations.join(' / ');
                      final primary = Theme.of(context).colorScheme.primary;

                      return TvFocusable(
                        onPressed: () => _showStaffDialog(context, entry),
                        borderRadius: BorderRadius.circular(14),
                        focusScale: 1.05,
                        focusBorderWidth: 2.5,
                        child: Container(
                          width: 236,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.tvHighlightColor(0.05),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: context.tvHighlightColor(0.09),
                            ),
                          ),
                          child: Row(
                            children: [
                              BgmNetImage(
                                url: entry.imageUrl,
                                width: 56,
                                height: 56,
                                borderRadius: 10,
                                proxyWidth: 160,
                                fallbackIcon: entry.type == 2
                                    ? Icons.business_rounded
                                    : Icons.person_rounded,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: context.tvTextColor,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        height: 1.2,
                                      ),
                                    ),
                                    if (relationText.isNotEmpty) ...[
                                      const SizedBox(height: 5),
                                      Text(
                                        relationText,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: primary.withValues(
                                            alpha: 0.92,
                                          ),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          height: 1.25,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        );
      },
    );
  }

  static Future<void> _showStaffDialog(
    BuildContext context,
    TvStaffEntry staff,
  ) {
    final typeLabel = switch (staff.type) {
      2 => '公司 / 制作社',
      3 => '组合 / 团体',
      _ => '个人',
    };
    final displayName = staff.nameCn.isNotEmpty ? staff.nameCn : staff.name;
    final originalName = staff.nameCn.isNotEmpty && staff.name != staff.nameCn
        ? staff.name
        : '';

    return _showTvDialog(
      context,
      maxWidth: 540,
      maxHeight: 360,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          BgmNetImage(
            url: staff.imageUrl,
            width: 104,
            height: 104,
            borderRadius: 14,
            proxyWidth: 240,
            fallbackIcon: staff.type == 2
                ? Icons.business_rounded
                : Icons.person_rounded,
          ),
          const SizedBox(width: 20),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    style: TextStyle(
                      color: context.tvTextColor,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (originalName.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      originalName,
                      style: TextStyle(
                        color: context.tvTextSecondaryColor,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    staff.info.isNotEmpty
                        ? '$typeLabel · ${staff.info}'
                        : typeLabel,
                    style: TextStyle(
                      color: context.tvTextSecondaryColor,
                      fontSize: 13,
                    ),
                  ),
                  if (staff.relations.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      '担任职位',
                      style: TextStyle(
                        color: context.tvTextSecondaryColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final relation in staff.relations)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.primary.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              relation,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (staff.epsText.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      '参与集数：${staff.epsText}',
                      style: TextStyle(
                        color: context.tvTextSecondaryColor,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 4. 评价分区（复用 SubjectCommentCard，支持分页加载更多）
class TvDetailCommentsSection extends StatefulWidget {
  const TvDetailCommentsSection({
    required this.active,
    required this.subjectId,
    required this.onFocused,
    super.key,
  });

  final bool active;
  final int? subjectId;
  final VoidCallback onFocused;

  @override
  State<TvDetailCommentsSection> createState() =>
      _TvDetailCommentsSectionState();
}

class _TvDetailCommentsSectionState extends State<TvDetailCommentsSection> {
  final _comments = <Map<String, dynamic>>[];
  int _total = 0;
  bool _loading = false;
  bool _hasError = false;
  bool _done = false;
  int _requestGeneration = 0;

  @override
  void initState() {
    super.initState();
    _maybeLoad();
  }

  @override
  void didUpdateWidget(covariant TvDetailCommentsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subjectId != widget.subjectId) {
      _requestGeneration++;
      _comments.clear();
      _total = 0;
      _loading = false;
      _hasError = false;
      _done = false;
    }
    if (widget.active &&
        widget.subjectId != null &&
        _comments.isEmpty &&
        !_loading &&
        !_done &&
        !_hasError) {
      _fetchNextPage();
    }
  }

  void _maybeLoad() {
    if (widget.active && widget.subjectId != null) {
      _fetchNextPage();
    }
  }

  Future<void> _fetchNextPage() async {
    final subjectId = widget.subjectId;
    if (subjectId == null || _loading || _done) return;
    final generation = _requestGeneration;
    setState(() {
      _loading = true;
      _hasError = false;
    });
    try {
      final page = await getBgmSubjectComments(
        subjectId,
        offset: _comments.length,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _comments.addAll(page.comments);
        _total = page.total;
        _loading = false;
        _done = page.comments.isEmpty || _comments.length >= page.total;
      });
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      Log.w('TvDetail', '获取番剧评价失败: $error');
      setState(() {
        _loading = false;
        _hasError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final countLabel = _total > 0
        ? '共 ${MaterialLocalizations.of(context).formatDecimal(_total)} 条'
        : null;
    return TvDetailSection(
      title: '评价',
      subtitle: countLabel,
      onFocused: widget.onFocused,
      child: !widget.active
          ? const _TvLoadingSection(height: 196, active: false)
          : widget.subjectId == null
          ? const _TvEmptyHint('暂无评价')
          : _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final isDark = context.isTvDark;
    if (_loading && _comments.isEmpty) {
      return const _TvLoadingSection(height: 196, active: true);
    }
    if (_hasError && _comments.isEmpty) {
      return _TvRetryChip(label: '评价加载失败，点击重试', onPressed: _fetchNextPage);
    }
    if (_comments.isEmpty && _done) {
      return const _TvEmptyHint('暂无评价');
    }

    final showTail = !_done;
    return SizedBox(
      height: 196,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
        itemCount: _comments.length + (showTail ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: 16),
        itemBuilder: (context, index) {
          if (index >= _comments.length) {
            return Center(
              child: TvFocusableChip(
                label: _loading ? '加载中...' : (_hasError ? '点击重试' : '加载更多'),
                icon: _hasError
                    ? Icons.refresh_rounded
                    : Icons.more_horiz_rounded,
                fontSize: 14,
                onPressed: _fetchNextPage,
              ),
            );
          }

          final comment = _comments[index];
          return TvFocusable(
            onPressed: () => _showTvDialog(
              context,
              maxWidth: 620,
              maxHeight: 400,
              child: SingleChildScrollView(
                child: SubjectCommentCard(
                  comment: comment,
                  isDark: isDark,
                  margin: EdgeInsets.zero,
                ),
              ),
            ),
            borderRadius: BorderRadius.circular(16),
            focusScale: 1.04,
            focusBorderWidth: 2.5,
            child: SizedBox(
              width: 332,
              child: SubjectCommentCard(
                comment: comment,
                isDark: isDark,
                margin: EdgeInsets.zero,
                maxLines: 4,
                expandContent: true,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TvLoadingSection extends StatelessWidget {
  const _TvLoadingSection({
    required this.height,
    required this.active,
    this.focusableEntry = false,
    this.onEntryPressed,
  });

  final double height;
  final bool active;
  final bool focusableEntry;
  final VoidCallback? onEntryPressed;

  @override
  Widget build(BuildContext context) {
    if (focusableEntry) {
      return SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TvFocusable(
              onPressed: onEntryPressed ?? () {},
              borderRadius: BorderRadius.circular(14),
              focusScale: 1.02,
              enableGlow: false,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: context.tvHighlightColor(0.06),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '向下加载剧集',
                  style: TextStyle(
                    color: context.tvTextSecondaryColor,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: height,
      child: active ? const Center(child: CircularProgressIndicator()) : null,
    );
  }
}

class _TvRetryChip extends StatelessWidget {
  const _TvRetryChip({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
      child: TvFocusableChip(
        label: label,
        icon: Icons.refresh_rounded,
        fontSize: 14,
        onPressed: onPressed,
      ),
    );
  }
}

class _TvEmptyHint extends StatelessWidget {
  const _TvEmptyHint(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 14),
      child: Text(
        message,
        style: TextStyle(color: context.tvTextHintColor, fontSize: 14),
      ),
    );
  }
}

Future<void> _showTvDialog(
  BuildContext context, {
  required double maxWidth,
  required double maxHeight,
  required Widget child,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.78),
    builder: (dialogContext) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(32),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: dialogContext.tvPanelBgColor,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: dialogContext.tvHighlightColor(0.14)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: child),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: TvFocusable(
                  autofocus: true,
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  borderRadius: BorderRadius.circular(20),
                  focusScale: 1.06,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: dialogContext.tvHighlightColor(0.10),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '关闭',
                      style: TextStyle(
                        color: dialogContext.tvTextColor,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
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
