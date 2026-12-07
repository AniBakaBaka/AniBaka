import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/utils/json_values.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'package:baka/source/source_registry.dart';
import 'package:baka/widgets/anime_detail/controller/video_source_search_controller.dart';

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

  late final String? _currentId;
  late final String _title;
  late final String _cover;
  late final String? _scoreText;
  late final int? _scoreCount;

  List<DirectSourceGroup> _routes = const [];
  int _readyRouteCount = 0;
  bool _probeScheduled = false;
  bool _probesPaused = false;
  late int _coverCacheWidth;
  String? _selectingKey;

  bool get _isSelecting => _selectingKey != null;

  @override
  void initState() {
    super.initState();
    final seed = widget.seedData;
    _title = seed['title']?.toString().trim() ?? '';
    _cover = resolveCoverImage(seed) ?? '';
    final score = BgmInfo.fromData(seed).score;
    _scoreText = score != null && score > 0 ? score.toStringAsFixed(1) : null;
    final rating = (seed['bgmDetailData'] as Map?)?['rating'] as Map?;
    _scoreCount = toInt(rating?['total']);
    _currentId = trimmed(
      (seed['seriesId'] ?? seed['seriesUrl'] ?? seed['id'] ?? seed['url'])
          ?.toString(),
    );

    if (_controller.results.isEmpty && !_controller.isSearching) {
      _controller.startSearch();
    }
  }

  void _refreshRoutes() {
    final routes = _controller.getDirectSourceGroups(
      episodeIndex: widget.currentEpisodeIndex,
      preferredLine: widget.currentLineIndex,
      currentSource: widget.currentSource,
      sourceFilter: _selectedFilter,
    );
    if (identical(routes, _routes)) return;
    _routes = routes;
    _readyRouteCount = 0;
    var hasPending = false;
    for (final group in _routes) {
      if (group.isInstantPlayable) _readyRouteCount++;
      if (group.status == SourceProbeStatus.pending) hasPending = true;
    }
    if (hasPending) _scheduleProbes();
  }

  void _scheduleProbes() {
    if (_probeScheduled || _isSelecting || _probesPaused) return;
    _probeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _probeScheduled = false;
      if (mounted &&
          ModalRoute.of(context)?.isActive == true &&
          !_isSelecting &&
          !_probesPaused &&
          !_controller.isDisposed) {
        _controller.startSwitchProbes(sourceFilter: _selectedFilter);
      }
    });
  }

  bool _matchesCurrent(SourceProbeState origin) =>
      _currentId != null &&
      origin.item.source == widget.currentSource &&
      (origin.resolvedLineIndex ?? origin.preferredLine) ==
          widget.currentLineIndex &&
      origin.item.id == _currentId;

  void _selectBest() {
    if (_routes.isEmpty || _routes.first.status == SourceProbeStatus.failed) {
      _message('暂时没有可用线路');
      return;
    }
    _selectRoute(_routes.first);
  }

  Future<void> _selectRoute(DirectSourceGroup group) async {
    if (_isSelecting) return;
    final origin = group.primary;
    _controller.markUserSelected();

    var selectionTransferred = false;
    setState(() => _selectingKey = group.key);
    try {
      final probe = await _controller.ensureCandidatePlayable(
        origin.item,
        episodeIndex: origin.episodeIndex,
        preferredLine: origin.preferredLine,
      );
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          !_controller.ownsProbe(probe)) {
        return;
      }
      final data = probe.data;
      if (!probe.isReady || data == null) {
        _message('线路解析失败，请尝试其他线路');
        return;
      }
      _controller.rememberMatch(origin.item);
      _controller.cancelSearch();
      Navigator.of(context).pop(data);
      selectionTransferred = true;
    } catch (_) {
      _message('线路解析失败，请尝试其他线路');
    } finally {
      if (mounted && !selectionTransferred) {
        setState(() => _selectingKey = null);
        _scheduleProbes();
      }
    }
  }

  void _message(String text) {
    if (mounted) {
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
  }

  Future<void> _showAddAliasDialog() async {
    if (_controller.isSearching) return;
    final value = await showAppInputDialog(
      context,
      title: '添加搜索别名',
      hintText: '例如 尖帽子的魔法工坊',
      confirmText: '添加',
    );
    if (!mounted || value == null || value.trim().isEmpty) return;
    final success = await _controller.addManualAlias(value);
    if (!success && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('别名已存在')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    _coverCacheWidth = (56 * MediaQuery.devicePixelRatioOf(context)).ceil();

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
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              if (_controller.isSearching) _probesPaused = false;
              _refreshRoutes();
              return CustomScrollView(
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
                          const SizedBox(height: 12),
                          _buildHeaderCard(isDark, colors.primary),
                          _buildErrorBanner(isDark),
                          const SizedBox(height: 12),
                          _buildProgressSection(
                            colors.primary,
                            _controller.sources.length,
                          ),
                          const SizedBox(height: 8),
                          _buildFilterChips(),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    sliver: _routes.isEmpty
                        ? SliverToBoxAdapter(child: _buildEmptyState(isDark))
                        : SliverList.builder(
                            itemCount: _routes.length,
                            itemBuilder: (context, index) => _buildRouteTile(
                              index,
                              _routes[index],
                              isDark,
                              colors,
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(bool isDark, Color primary) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildCoverThumb(_cover, isDark: isDark),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_routes.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _isSelecting ? null : _selectBest,
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: _isSelecting
                                ? const SizedBox.square(
                                    dimension: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 18,
                                  ),
                            label: Text(_isSelecting ? '切换中' : '优选'),
                          ),
                        ],
                      ],
                    ),
                    if (_scoreText != null &&
                        _scoreCount != null &&
                        _scoreCount > 0) ...[
                      const SizedBox(height: 4),
                      _chipBadge(
                        label: '$_scoreText 分 · $_scoreCount 人评分',
                        icon: Icons.star_rounded,
                        color: const Color(0xFFFFC107),
                        bgColor: const Color(
                          0xFFFFC107,
                        ).withValues(alpha: isDark ? 0.22 : 0.16),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          Icons.movie_filter_rounded,
                          size: 13,
                          color: primary.withValues(alpha: 0.7),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '播放源与线路选择',
                          style: TextStyle(
                            fontSize: 11,
                            color: isDark ? Colors.white70 : Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildAliasBar(isDark, primary),
        ],
      ),
    );
  }

  Widget _buildAliasBar(bool isDark, Color primary) {
    final isSearching = _controller.isSearching;
    final activeAuto = _controller.activeAutoAliases;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        children: [
          for (final alias in _controller.automaticAliases)
            _buildAliasTag(
              label: alias,
              color: activeAuto.contains(alias)
                  ? const Color(0xFF66BB6A)
                  : (isDark ? Colors.white30 : Colors.black26),
              icon: activeAuto.contains(alias)
                  ? Icons.auto_awesome_rounded
                  : Icons.add_circle_outline_rounded,
              onTap: isSearching
                  ? null
                  : () => _controller.toggleAutoAlias(alias),
            ),
          for (final alias in _controller.manualAliases)
            _buildAliasTag(
              label: alias,
              color: const Color(0xFF42A5F5),
              icon: Icons.edit_rounded,
              onDelete: isSearching
                  ? null
                  : () => _controller.removeManualAlias(alias),
            ),
          GestureDetector(
            onTap: isSearching ? null : _showAddAliasDialog,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: isDark ? 0.15 : 0.08),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add_rounded, size: 14, color: primary),
                  const SizedBox(width: 3),
                  Text(
                    '别名',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAliasTag({
    required String label,
    required Color color,
    required IconData icon,
    VoidCallback? onTap,
    VoidCallback? onDelete,
  }) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            if (onDelete != null) ...[
              const SizedBox(width: 4),
              GestureDetector(
                onTap: onDelete,
                child: Icon(Icons.close_rounded, size: 13, color: color),
              ),
            ],
          ],
        ),
      ),
    ),
  );

  Widget _buildErrorBanner(bool isDark) {
    final errors = _controller.searchErrors;
    if (errors.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.black.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.info_outline_rounded,
              size: 16,
              color: Color(0xFFFFB347),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${errors.length} 个来源搜索失败',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white70 : Colors.black54,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _controller.isSearching
                  ? null
                  : _controller.startSearch,
              icon: const Icon(Icons.refresh_rounded, size: 14),
              label: const Text('重试', style: TextStyle(fontSize: 12)),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressSection(Color primary, int total) {
    final searching = _controller.isSearching;
    final completed = _controller.finishedCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                searching
                    ? '搜索中 · $completed/$total 源'
                    : '搜索完成 · ${_controller.results.length} 个结果',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ),
            Text(
              '$_readyRouteCount 个可即播',
              style: TextStyle(
                fontSize: 12,
                color: primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            IconButton(
              tooltip: searching ? '停止搜索' : '重新搜索',
              visualDensity: VisualDensity.compact,
              onPressed: searching
                  ? () {
                      _probesPaused = true;
                      _controller.cancelSearch();
                    }
                  : _controller.startSearch,
              icon: Icon(
                searching ? Icons.stop_rounded : Icons.refresh_rounded,
                size: 18,
              ),
            ),
          ],
        ),
        if (searching)
          LinearProgressIndicator(
            value: completed == 0 || total <= 0 ? null : completed / total,
            minHeight: 2,
            borderRadius: BorderRadius.circular(2),
          ),
      ],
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
              setState(() => _selectedFilter = key);
            }
          },
          visualDensity: VisualDensity.compact,
        );
      },
    ),
  );

  Widget _buildEmptyState(bool isDark) {
    final isLoading = _controller.isSearching;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          if (isLoading)
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            )
          else
            Icon(
              Icons.search_off_rounded,
              size: 36,
              color: isDark ? Colors.white38 : Colors.black38,
            ),
          const SizedBox(height: 12),
          Text(
            isLoading ? '正在搜索视频源…' : '未找到匹配的视频源',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white70 : Colors.black87,
            ),
          ),
          if (!isLoading) ...[
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: _controller.startSearch,
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: const Text('重新搜索', style: TextStyle(fontSize: 12)),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                minimumSize: const Size(80, 32),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRouteTile(
    int index,
    DirectSourceGroup group,
    bool isDark,
    ColorScheme colors,
  ) {
    final item = group.primary.item;
    final data = group.primary.data;
    final lineCount = data == null
        ? 0
        : data.episodes[data.episodeIndex!].lines.length;
    final labels = <String>{};
    var isCurrent = false;
    for (final origin in group.origins) {
      labels.add(origin.item.displayName);
      if (!isCurrent && _matchesCurrent(origin)) isCurrent = true;
    }
    final sourcesStr = labels.join(' · ');
    final isRecommended = index == 0 && group.isReady && !isCurrent;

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
        isDark ? Colors.white38 : Colors.black38,
      ),
      SourceProbeStatus.failed => (
        '不可用',
        Icons.error_outline_rounded,
        colors.error,
      ),
    };
    final accent = isCurrent ? colors.primary : statusColor;
    final isSelectingThis = _selectingKey == group.key;

    return Padding(
      key: ValueKey(group.key),
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: (!_isSelecting || isSelectingThis)
              ? () => _selectRoute(group)
              : null,
          borderRadius: BorderRadius.circular(14),
          splashColor: accent.withValues(alpha: 0.1),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: isCurrent
                  ? colors.primaryContainer.withValues(
                      alpha: isDark ? 0.3 : 0.2,
                    )
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : Colors.black.withValues(alpha: 0.03)),
              border: Border.all(
                color: isCurrent
                    ? colors.primary.withValues(alpha: 0.6)
                    : isRecommended
                    ? colors.primary.withValues(alpha: 0.3)
                    : (isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : Colors.black.withValues(alpha: 0.06)),
                width: isCurrent ? 1.2 : 1.0,
              ),
            ),
            child: Row(
              children: [
                _buildCoverThumb(
                  item.cover.isNotEmpty ? item.cover : _cover,
                  isDark: isDark,
                  fallbackIcon: item.source == 'internal'
                      ? Icons.shield_moon_rounded
                      : AdapterRegistry.descriptorFor(item.source)?.icon ??
                            Icons.extension_rounded,
                  fallbackColor: accent,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.95)
                              : Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          _chipBadge(
                            label: sourcesStr,
                            color: colors.secondary,
                            isDark: isDark,
                          ),
                          if (item.episodeCount case final int count
                              when count > 0)
                            _chipBadge(
                              label: '约 $count 集',
                              color: colors.secondary,
                              isDark: isDark,
                            ),
                          if (lineCount > 1)
                            _chipBadge(
                              label: '包含 $lineCount 条线路',
                              color: colors.secondary,
                              isDark: isDark,
                            ),
                          if (item.postData?['time'] case final String time
                              when time.isNotEmpty)
                            _chipBadge(
                              label: '更新时间 ${formatDate(time)}',
                              color: colors.secondary,
                              isDark: isDark,
                            ),
                          _chipBadge(
                            label: statusLabel,
                            icon: statusIcon,
                            color: statusColor,
                          ),
                          if (isCurrent)
                            _chipBadge(
                              label: '当前线路',
                              color: colors.primary,
                              isDark: isDark,
                            ),
                          if (isRecommended)
                            _chipBadge(
                              label: '优选推荐',
                              color: colors.primary,
                              isDark: isDark,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (isSelectingThis)
                  SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accent,
                    ),
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: isDark ? Colors.white38 : Colors.black38,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCoverThumb(
    String url, {
    required bool isDark,
    IconData? fallbackIcon,
    Color? fallbackColor,
  }) {
    if (url.isEmpty) {
      return Container(
        width: 56,
        height: 74,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: (fallbackColor ?? Colors.grey).withValues(
            alpha: isDark ? 0.2 : 0.12,
          ),
        ),
        alignment: Alignment.center,
        child: Icon(
          fallbackIcon ?? Icons.tv_rounded,
          color: fallbackColor ?? (isDark ? Colors.white54 : Colors.black38),
          size: 22,
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: CachedNetworkImage(
        imageUrl: url,
        memCacheWidth: _coverCacheWidth,
        fadeInDuration: Duration.zero,
        fit: BoxFit.cover,
        width: 56,
        height: 74,
        errorWidget: (context, url, error) => Container(
          width: 56,
          height: 74,
          color: isDark ? Colors.white10 : Colors.black12,
          alignment: Alignment.center,
          child: const Icon(
            Icons.broken_image_rounded,
            size: 18,
            color: Colors.grey,
          ),
        ),
      ),
    );
  }

  Widget _chipBadge({
    required String label,
    required Color color,
    IconData? icon,
    Color? bgColor,
    bool isDark = false,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: BoxDecoration(
      color: bgColor ?? color.withValues(alpha: isDark ? 0.18 : 0.08),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: color,
              height: 1,
            ),
          ),
        ),
      ],
    ),
  );
}
