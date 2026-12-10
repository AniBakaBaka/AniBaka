import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/presentation/desktop_player_colors.dart';
import 'package:baka/utils/json_values.dart';
import 'package:flutter/material.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/presentation/panels/danmaku_list_sheet.dart';
import 'package:baka/playback/presentation/details/bgm_follow_pill.dart';
import 'package:baka/playback/presentation/details/download_indicators.dart';

class WindowsEpisodeList extends StatefulWidget {
  const WindowsEpisodeList({
    required this.content,
    required this.onEpisodeSelected,
    required this.onUrlChanged,
    required this.onDetailTap,
    required this.followNotifier,
    required this.onFollowPressed,
    required this.onSourceTap,
    required this.danmakuController,
    required this.onDownloadPressed,
    this.onSetEpisodeWatched,
    this.isSearching = false,
    super.key,
  });

  final PlaybackContent content;
  final ValueChanged<int> onEpisodeSelected;
  final ValueChanged<int> onUrlChanged;

  /// 点标题旁的 ⓘ：在播放页上方弹出番剧详情面板。
  final VoidCallback onDetailTap;
  final Future<bool> Function(int, bool)? onSetEpisodeWatched;
  final VoidCallback onDownloadPressed;
  final ValueNotifier<CollectionStatus?> followNotifier;
  final VoidCallback onFollowPressed;
  final VoidCallback onSourceTap;
  final bool isSearching;
  final DanmakuController danmakuController;

  @override
  State<WindowsEpisodeList> createState() => _WindowsEpisodeListState();
}

class _WindowsEpisodeListState extends State<WindowsEpisodeList> {
  final TextEditingController _searchController = TextEditingController();
  bool _ascending = true;
  bool _isGridView = false;
  bool _isEpisodesExpanded = true;
  ({String query, List<PlaybackEpisode> catalog, List<int> matches})? _filter;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.content;
    final videoList = content.videoList;
    final currentIndex = content.currPlayIndex;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final source = content.sourceName;
    final line = content.lineName;
    final danmaku = widget.danmakuController;
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) {
      _filter = null;
    } else if (_filter?.query != query ||
        !identical(_filter?.catalog, videoList)) {
      _filter = (
        query: query,
        catalog: videoList,
        matches: PlaybackEpisodeCatalog.filterIndexes(videoList, query),
      );
    }
    final matches = _filter?.matches;
    final itemCount = matches?.length ?? videoList.length;
    final desktop = Instances.isDesktopPlatform;
    final actions = [
      _buildActionTile(
        label: desktop ? '播放源' : '切换播放源',
        value: widget.isSearching
            ? '正在自动匹配源中...'
            : line == null
            ? source
            : '$source · $line',
        action: desktop ? '切换源' : null,
        accent: desktop ? DesktopPlayerColors.accent : primaryColor,
        onTap: widget.onSourceTap,
      ),
      ListenableBuilder(
        listenable: danmaku,
        builder: (context, _) => _buildActionTile(
          label: desktop ? '弹幕库' : '弹幕管理',
          value: danmaku.loadStatus,
          action: desktop ? '匹配管理' : null,
          onTap: () => DanmakuListSheet.show(
            context,
            danmaku,
            defaultTitle: content.title,
            defaultEpisode: content.currentEpisodeNumber,
          ),
        ),
      ),
    ];
    return CustomScrollView(
      primary: false,
      physics: const ClampingScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildAnimeHeader(),
              const SizedBox(height: 8),
              if (desktop)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: actions,
                )
              else
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 6,
                    children: [
                      for (final action in actions) Expanded(child: action),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              BtProgressIndicator(
                torrent: content.torrent,
                padding: const EdgeInsets.only(bottom: 12),
              ),
              _buildEpisodeHeaderSection(),
              const SizedBox(height: 6),
            ],
          ),
        ),
        if (_isEpisodesExpanded) ...[
          if (itemCount == 0)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    '没有找到匹配的剧集',
                    style: TextStyle(fontSize: 13, color: Colors.white38),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 20),
              sliver: ListenableBuilder(
                listenable: content.history.revision,
                builder: (context, _) {
                  final episodes = SliverChildBuilderDelegate(
                    (context, index) {
                      final position = _ascending
                          ? index
                          : itemCount - 1 - index;
                      final i = matches?[position] ?? position;
                      final item = videoList[i];
                      final isPlaying = i == currentIndex;
                      final watched = content.isEpisodeWatched(i);
                      final mark = widget.onSetEpisodeWatched;
                      final VoidCallback? onMark = mark == null
                          ? null
                          : () => mark(i, !watched);
                      if (_isGridView) {
                        return EpisodeItem(
                          rawTitle: item.title,
                          number: content.episodeNumbering.numberAt(i),
                          isSelected: isPlaying,
                          selectedColor: DesktopPlayerColors.accent,
                          isWatched: watched,
                          textColor: Colors.white,
                          onTap: () => widget.onEpisodeSelected(i),
                          onLongPress: onMark,
                        );
                      }
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: EpisodeStillBuilder(
                          bgmId: content.bgmInfo.subjectId,
                          number: content.episodeNumbering.numberAt(i),
                          builder: (_, still) =>
                              _buildEpisodeRow(i, watched, onMark, still),
                        ),
                      );
                    },
                    childCount: itemCount,
                    addAutomaticKeepAlives: false,
                  );
                  return _isGridView
                      ? SliverGrid(
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                childAspectRatio: 2.0,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                              ),
                          delegate: episodes,
                        )
                      : SliverList(delegate: episodes);
                },
              ),
            ),
        ] else
          const SliverToBoxAdapter(child: SizedBox(height: 12)),
      ],
    );
  }

  Widget _buildAnimeHeader() {
    final content = widget.content;
    final title = content.title.trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 0, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title.isNotEmpty ? title : '番剧详情',
              style: const TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: -0.2,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 2),
          PlatformTooltip(
            message: '番剧详情',
            child: InkResponse(
              radius: 18,
              onTap: widget.onDetailTap,
              child: const SizedBox.square(
                dimension: 32,
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 17,
                  color: Colors.white54,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          ValueListenableBuilder<CollectionStatus?>(
            valueListenable: widget.followNotifier,
            builder: (context, status, _) => BgmFollowPill(
              title: title,
              bgmInfo: content.bgmInfo,
              status: status,
              onFollowPressed: widget.onFollowPressed,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionTile({
    required String label,
    required String value,
    required VoidCallback onTap,
    String? action,
    Color? accent,
  }) {
    return Material(
      color: DesktopPlayerColors.actionRow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: DesktopPlayerColors.border, width: 0.8),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: action == null ? 10 : 12,
            vertical: 8,
          ),
          child: action != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 26),
                  child: Row(
                    spacing: 10,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white54,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: (accent ?? Colors.white).withValues(
                            alpha: accent == null ? 0.06 : 0.08,
                          ),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          action,
                          style: TextStyle(
                            fontSize: 11,
                            color: accent ?? Colors.white70,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 3,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white70,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: accent ?? Colors.white54,
                        ),
                      ],
                    ),
                    Text(
                      value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildEpisodeHeaderSection() {
    final hasQuery = _searchController.text.isNotEmpty;

    return Column(
      children: [
        InkWell(
          onTap: () =>
              setState(() => _isEpisodesExpanded = !_isEpisodesExpanded),
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                const Text(
                  '剧集列表',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '(${widget.content.videoList.length}话)',
                  style: const TextStyle(fontSize: 11.5, color: Colors.white54),
                ),
                const Spacer(),
                Text(
                  _isEpisodesExpanded ? '收起' : '展开',
                  style: const TextStyle(fontSize: 11.5, color: Colors.white38),
                ),
              ],
            ),
          ),
        ),
        if (_isEpisodesExpanded) ...[
          const SizedBox(height: 4),
          DecoratedBox(
            decoration: BoxDecoration(
              color: DesktopPlayerColors.episode,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: DesktopPlayerColors.border, width: 0.8),
            ),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 32,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        color: DesktopPlayerColors.sidebar,
                      ),
                      child: TextField(
                        controller: _searchController,
                        onChanged: (_) => setState(() {}),
                        textAlignVertical: TextAlignVertical.center,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: '搜索剧集...',
                          hintStyle: const TextStyle(
                            color: Colors.white30,
                            fontSize: 12.0,
                          ),
                          prefixIcon: const Icon(
                            Icons.search,
                            color: Colors.white38,
                            size: 16,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 30,
                            minHeight: 32,
                          ),
                          suffixIcon: hasQuery
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.clear,
                                    color: Colors.white54,
                                    size: 14,
                                  ),
                                  onPressed: () {
                                    setState(_searchController.clear);
                                  },
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 32,
                                  ),
                                )
                              : null,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                        style: const TextStyle(
                          fontSize: 12.0,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  _buildIconButton(
                    icon: _isGridView
                        ? Icons.view_list_rounded
                        : Icons.grid_view_rounded,
                    onPressed: () => setState(() => _isGridView = !_isGridView),
                    tooltip: _isGridView ? '列表视图' : '网格视图',
                  ),
                  _buildIconButton(
                    icon: _ascending
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    onPressed: () => setState(() => _ascending = !_ascending),
                    tooltip: _ascending ? '升序' : '降序',
                  ),
                  _buildIconButton(
                    icon: Icons.download_rounded,
                    onPressed: widget.onDownloadPressed,
                    tooltip: '下载全部',
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildIconButton({
    required IconData icon,
    required String tooltip,
    VoidCallback? onPressed,
  }) {
    return PlatformTooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 16,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 17, color: Colors.white70),
        ),
      ),
    );
  }

  Future<void> _showOverview(
    BuildContext context,
    String title,
    String overview,
  ) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: SelectableText(overview)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Widget _buildEpisodeRow(
    int index,
    bool watched,
    VoidCallback? onMark,
    Map<String, dynamic>? still,
  ) {
    final content = widget.content;
    final item = content.videoList[index];
    final isPlaying = index == content.currPlayIndex;
    final theme = Theme.of(context);
    const primaryColor = DesktopPlayerColors.accent;
    final number = content.episodeNumbering.numberAt(index);
    final episode = content.bgmEpisodeForSource(index);
    final name =
        trimmed(episode?['name_cn']) ??
        trimmed(episode?['name']) ??
        trimmed(still?['name']);
    final title = name == null
        ? item.title
        : number == null
        ? name
        : '第$number集 · $name';
    final airDate =
        trimmed(episode?['airdate']) ?? trimmed(still?['air_date']) ?? '';
    final overview = trimmed(still?['overview']) ?? trimmed(episode?['desc']);
    final stillUrl =
        trimmed(still?['still_thumb']) ??
        trimmed(still?['still_url']) ??
        content.coverImageUrl ??
        '';
    final lines = isPlaying
        ? item.availableLineIndexes.toList(growable: false)
        : null;
    final lineCount = lines?.length ?? item.availableLineIndexes.length;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(
        color: isPlaying
            ? DesktopPlayerColors.selectedBorder
            : DesktopPlayerColors.border,
      ),
    );
    final thumbnail = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 126,
        height: 71,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (stillUrl.isNotEmpty)
              buildNetworkImage(stillUrl, 126, 71, cacheWidth: 260)
            else
              const ColoredBox(
                color: Color(0xFF1E1E22),
                child: Icon(
                  Icons.movie_outlined,
                  size: 22,
                  color: Colors.white24,
                ),
              ),
            if (isPlaying)
              ColoredBox(
                color: Colors.black45,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 2,
                  children: [
                    const Icon(
                      Icons.play_circle_fill_rounded,
                      semanticLabel: '正在播放',
                      color: primaryColor,
                    ),
                    if (watched)
                      const Icon(
                        Icons.check_rounded,
                        semanticLabel: '已看',
                        size: 14,
                        color: Colors.white,
                      ),
                  ],
                ),
              ),
            if (watched && !isPlaying)
              const Positioned(
                right: 4,
                bottom: 4,
                child: CircleAvatar(
                  radius: 8,
                  backgroundColor: Colors.black54,
                  child: Icon(
                    Icons.check_rounded,
                    semanticLabel: '已看',
                    size: 12,
                    color: Colors.white,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Material(
      color: isPlaying
          ? DesktopPlayerColors.playing
          : DesktopPlayerColors.episode,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: () => widget.onEpisodeSelected(index),
        onLongPress: onMark,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  thumbnail,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 3,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: isPlaying
                                ? primaryColor
                                : watched
                                ? Colors.white60
                                : Colors.white,
                          ),
                        ),
                        if (airDate.isNotEmpty || lineCount > 1)
                          Text(
                            [
                              if (airDate.isNotEmpty) airDate,
                              if (lineCount > 1) '$lineCount 线路',
                            ].join(' · '),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11,
                              color: Colors.white54,
                            ),
                          ),
                        if (overview != null)
                          PlatformTooltip(
                            message: '查看完整简介',
                            child: InkWell(
                              onTap: () =>
                                  _showOverview(context, title, overview),
                              child: Text(
                                overview,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11.5,
                                  color: Colors.white60,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (lines != null && lines.length > 1) ...[
                const Divider(color: Colors.white12),
                EpisodeLineSelector(
                  request: content.request,
                  indexes: lines,
                  onChanged: widget.onUrlChanged,
                  onDarkSurface: true,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
