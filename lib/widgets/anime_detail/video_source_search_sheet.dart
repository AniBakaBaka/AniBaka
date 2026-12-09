import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/utils/json_values.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'package:baka/source/source_registry.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';

/// 视频源搜索与线路切换底部滑栏
class VideoSourceSearchSheet extends StatefulWidget {
  final Map<String, dynamic> seedData;
  final int currentEpisodeIndex;
  final int currentLineIndex;
  final String? currentSource;
  final VideoSourceSearchController searchController;

  const VideoSourceSearchSheet({
    required this.seedData,
    required this.searchController,
    this.currentEpisodeIndex = 0,
    this.currentLineIndex = 1,
    this.currentSource,
    super.key,
  });

  static Future<PlaybackRequest?> show(
    BuildContext context, {
    required Map<String, dynamic> seedData,
    required VideoSourceSearchController searchController,
    int currentEpisodeIndex = 0,
    int currentLineIndex = 1,
    String? currentSource,
  }) => showModalBottomSheet<PlaybackRequest>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    constraints: const BoxConstraints(maxWidth: 860),
    builder: (_) => VideoSourceSearchSheet(
      seedData: seedData,
      currentEpisodeIndex: currentEpisodeIndex,
      currentLineIndex: currentLineIndex,
      currentSource: currentSource,
      searchController: searchController,
    ),
  );

  @override
  State<VideoSourceSearchSheet> createState() => _VideoSourceSearchSheetState();
}

class _VideoSourceSearchSheetState extends State<VideoSourceSearchSheet> {
  VideoSourceSearchController get _controller => widget.searchController;
  String? _selectedFilter;

  ModalRoute<dynamic>? _route;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _listenToSearch();
  }

  void _listenToSearch() {
    _controller.addListener(_refresh);
    if (_controller.results.isEmpty && !_controller.isSearching) {
      _controller.startSearch();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant VideoSourceSearchSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchController != _controller) {
      oldWidget.searchController.removeListener(_refresh);
      _selectedFilter = null;
      _paused = false;
      _listenToSearch();
    }
    _refresh();
  }

  @override
  void dispose() {
    _controller.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (_controller.isSearching) _paused = false;
    if (_route?.isCurrent != true || _controller.isDisposed) return;
    _controller.updateSwitchRoutes(
      probePending: !_paused && _controller.selecting == null,
      episodeIndex: widget.currentEpisodeIndex,
      preferredLine: widget.currentLineIndex,
      currentSource: widget.currentSource,
      sourceFilter: _selectedFilter,
    );
    setState(() {});
  }

  Future<void> _selectRoute(DirectSourceGroup group) {
    final search = _controller;
    return search.selectManually(
      group.primary,
      closed: _route!.popped,
      accept: (request) {
        if (!mounted || _route?.isCurrent != true || search != _controller) {
          return false;
        }
        if (request == null) {
          _message('线路解析失败，请尝试其他线路');
          return false;
        }
        Navigator.of(context).pop(request);
        return true;
      },
    );
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          showCloseIcon: true,
        ),
      );
  }

  Future<void> _showAddAliasDialog() async {
    final search = _controller;
    final value = await showAppInputDialog(
      context,
      title: '添加搜索别名',
      hintText: '例如 尖帽子的魔法工坊',
      confirmText: '添加',
    );
    if (!mounted ||
        value == null ||
        value.trim().isEmpty ||
        search != _controller) {
      return;
    }
    final added = await search.addManualAlias(value);
    if (!added &&
        mounted &&
        search == _controller &&
        _route?.isCurrent == true) {
      _message('别名已存在');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final routes = _controller.switchRoutes;
    final seed = widget.seedData;
    final currentId = PlaybackRequest.seriesIdOf(seed) ?? trimmed(seed['url']);
    final bgm = BgmInfo.fromData(seed);
    final cover = resolveCoverImage(seed, bgmInfo: bgm) ?? '';
    final score = bgm.score;
    final votes =
        toInt(((seed['bgmDetailData'] as Map?)?['rating'] as Map?)?['total']) ??
        0;
    final searching = _controller.isSearching;
    final busy = searching || _controller.isProbing;
    final total = _controller.sources.length;
    final finished = _controller.finishedCount;
    final best = routes.firstOrNull;
    final ready = routes.takeWhile((route) => route.isInstantPlayable).length;
    final progress = searching
        ? '搜索中 · $finished/$total 源'
        : _paused
        ? '搜索已停止'
        : busy
        ? '检测线路中'
        : '搜索完成';
    return DraggableScrollableSheet(
      initialChildSize: 0.76,
      minChildSize: 0.46,
      maxChildSize: 0.96,
      builder: (context, scrollController) => Material(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: CustomScrollView(
            controller: scrollController,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: colors.outlineVariant,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: _buildCoverThumb(cover),
                        title: Text(
                          trimmed(seed['title']) ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          score != null && score > 0 && votes > 0
                              ? '${score.toStringAsFixed(1)} 分 · $votes 人评分'
                              : '播放源与线路选择',
                        ),
                        trailing: best == null
                            ? null
                            : FilledButton.icon(
                                onPressed:
                                    _controller.selecting == null &&
                                        best.status != SourceProbeStatus.failed
                                    ? () => _selectRoute(best)
                                    : null,
                                icon: const Icon(
                                  Icons.play_arrow_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  _controller.selecting == null ? '优选' : '切换中',
                                ),
                              ),
                      ),
                      _buildAliasBar(),
                      if (_controller.searchErrors.isNotEmpty)
                        Text(
                          '${_controller.searchErrors.length} 个来源搜索失败',
                          style: TextStyle(color: colors.error),
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$progress · ${_controller.results.length} 个结果',
                            ),
                          ),
                          Text(
                            '$ready 个可即播',
                            style: TextStyle(color: colors.primary),
                          ),
                          IconButton(
                            tooltip: busy ? '停止搜索和检测' : '重新搜索',
                            onPressed: busy
                                ? () {
                                    _paused = true;
                                    _controller.cancelSearch();
                                  }
                                : _controller.selecting == null
                                ? _controller.startSearch
                                : null,
                            icon: Icon(
                              busy ? Icons.stop_rounded : Icons.refresh_rounded,
                            ),
                          ),
                        ],
                      ),
                      if (searching)
                        LinearProgressIndicator(
                          value: finished == 0 || total == 0
                              ? null
                              : finished / total,
                        ),
                      _buildFilterChips(),
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: routes.isEmpty
                    ? SliverToBoxAdapter(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(searching ? '正在搜索视频源…' : '未找到匹配的视频源'),
                          ),
                        ),
                      )
                    : SliverList.builder(
                        itemCount: routes.length,
                        itemBuilder: (context, index) => _buildRouteTile(
                          routes[index],
                          index == 0,
                          currentId,
                          cover,
                          colors,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAliasBar() {
    final searching = _controller.isSearching || _controller.selecting != null;
    Widget label(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 6,
        children: [
          for (final alias in _controller.automaticAliases)
            FilterChip(
              label: label(alias),
              selected: _controller.activeAutoAliases.contains(alias),
              onSelected: searching
                  ? null
                  : (_) => _controller.toggleAutoAlias(alias),
            ),
          for (final alias in _controller.manualAliases)
            InputChip(
              label: label(alias),
              isEnabled: !searching,
              onDeleted: searching
                  ? null
                  : () => _controller.removeManualAlias(alias),
            ),
          ActionChip(
            avatar: const Icon(Icons.add_rounded, size: 16),
            label: const Text('别名'),
            onPressed: searching ? null : _showAddAliasDialog,
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChips() => SizedBox(
    height: 40,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: _controller.sources.length + 1,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (context, index) {
        final source = index == 0 ? null : _controller.sources[index - 1];
        final key = source?.key;
        final count = key == null
            ? _controller.results.length
            : _controller.resultCountFor(key);
        final searching = _controller.progressingSources.contains(key);
        return ChoiceChip(
          selected: _selectedFilter == key,
          showCheckmark: false,
          avatar: Icon(
            searching
                ? Icons.sync_rounded
                : switch (key) {
                    null => Icons.all_inclusive_rounded,
                    'internal' => Icons.shield_moon_rounded,
                    _ =>
                      AdapterRegistry.descriptorFor(key)?.icon ??
                          Icons.extension_rounded,
                  },
            size: 15,
          ),
          label: Text('${source?.label ?? '全部'} $count'),
          onSelected: (_) {
            if (_selectedFilter != key) {
              _selectedFilter = key;
              _refresh();
            }
          },
          visualDensity: VisualDensity.compact,
        );
      },
    ),
  );

  Widget _buildRouteTile(
    DirectSourceGroup group,
    bool first,
    String? currentId,
    String cover,
    ColorScheme colors,
  ) {
    final item = group.primary.item;
    final data = group.primary.data;
    final lineCount = data == null
        ? 0
        : data.episodes[data.episodeIndex!].lines.length;
    final isCurrent = group.origins.any(
      (origin) =>
          origin.item.source == widget.currentSource &&
          origin.item.id == currentId &&
          (origin.resolvedLineIndex ?? origin.preferredLine) ==
              widget.currentLineIndex,
    );
    final labels = [
      group.origins
          .map((origin) => origin.item.displayName)
          .toSet()
          .join(' · '),
      if (item.episodeCount case final count? when count > 0) '约 $count 集',
      if (lineCount > 1) '包含 $lineCount 条线路',
      if (item.postData?['time'] case final String time when time.isNotEmpty)
        '更新时间 ${formatDate(time)}',
      if (isCurrent) '当前线路' else if (first && group.isReady) '优选推荐',
    ];
    final (statusLabel, statusIcon, statusColor) = switch (group.status) {
      SourceProbeStatus.direct => (
        '可即播',
        Icons.check_circle_rounded,
        colors.primary,
      ),
      SourceProbeStatus.playable => (
        '待取链',
        Icons.play_circle_fill_rounded,
        colors.tertiary,
      ),
      SourceProbeStatus.resolving => (
        '解析中',
        Icons.sync_rounded,
        colors.secondary,
      ),
      SourceProbeStatus.pending => (
        '待检测',
        Icons.schedule_rounded,
        colors.onSurfaceVariant,
      ),
      SourceProbeStatus.failed => (
        '不可用',
        Icons.error_outline_rounded,
        colors.error,
      ),
    };
    final selected = _controller.selecting;
    final selecting = group.origins.contains(selected);
    return Padding(
      key: ValueKey(group.key),
      padding: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        minTileHeight: 84,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: isCurrent ? colors.primary : colors.outlineVariant,
          ),
        ),
        selected: isCurrent,
        selectedTileColor: colors.primaryContainer.withValues(alpha: 0.24),
        onTap: selected == null ? () => _selectRoute(group) : null,
        leading: _buildCoverThumb(
          item.cover.isEmpty ? cover : item.cover,
          icon: item.source == 'internal'
              ? Icons.shield_moon_rounded
              : AdapterRegistry.descriptorFor(item.source)?.icon ??
                    Icons.extension_rounded,
        ),
        title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(labels.join(' · ')),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Icon(statusIcon, color: statusColor, size: 14),
                Text(statusLabel, style: TextStyle(color: statusColor)),
              ],
            ),
          ],
        ),
        trailing: selecting
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.chevron_right_rounded),
      ),
    );
  }

  Widget _buildCoverThumb(String url, {IconData icon = Icons.tv_rounded}) {
    final colors = Theme.of(context).colorScheme;
    final fallback = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(child: Icon(icon, size: 20)),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 44,
        height: 56,
        child: url.isEmpty
            ? fallback
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: (44 * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                fadeInDuration: Duration.zero,
                errorWidget: (_, _, _) => fallback,
              ),
      ),
    );
  }
}
