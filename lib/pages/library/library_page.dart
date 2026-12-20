import 'dart:async';

import 'package:baka/app/app_scope.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/anime/collection_poster.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

class LibraryPage extends StatefulWidget {
  final int initialIndex;
  final bool embedded;

  const LibraryPage({super.key, this.initialIndex = 0, this.embedded = false});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  static int _nextHeroScope = 0;

  // Collection IDs may be zero, shared, or repeated in another mounted library.
  final int _heroScope = _nextHeroScope++;
  int? _historyAccount;
  bool _deletingHistory = false;
  final _collections = FilteredPages<AnimeCollection>((item) => item.nsfw);
  Map<CollectionStatus?, int>? _stats;
  late int _selectedIndex = widget.initialIndex;
  bool _isCollectionLoading = false;
  int _collectionGeneration = 0;
  int? _collectionStatusFilter;
  int _collectionPage = 0;
  bool _hasMoreCollection = false;
  late final _runtime = AppScope.of(context);
  CollectionRepository get _collectionRepo => _runtime.collections;
  HistoryRepository get _history => _runtime.history;
  final ScrollController _scrollController = ScrollController();
  bool _collectionStale = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _collectionRepo.revision.addListener(_onCollectionChanged);
    _history.revision.addListener(_onHistoryChanged);
    _loadTab();
  }

  @override
  void dispose() {
    _collectionRepo.revision.removeListener(_onCollectionChanged);
    _history.revision.removeListener(_onHistoryChanged);
    _scrollController.removeListener(_onScroll);
    _collections.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onHistoryChanged() {
    if (_selectedIndex == 0) setState(() {});
  }

  void _onCollectionChanged() {
    if (_collectionStale) return;
    _collectionStale = true;
    if (_selectedIndex != 1) return;
    scheduleMicrotask(() {
      if (mounted &&
          _selectedIndex == 1 &&
          _collectionStale &&
          !_isCollectionLoading) {
        _refreshCollectionView(throughPage: _collectionPage);
      }
    });
  }

  void _refreshCollectionView({int throughPage = 1}) {
    _collectionStale = false;
    _fetchStats();
    _fetchCollectionData(throughPage: throughPage);
  }

  void _onScroll() {
    if (_selectedIndex != 1 || !_hasMoreCollection || _isCollectionLoading) {
      return;
    }
    if (_scrollController.position.extentAfter <= 200) {
      _fetchCollectionData(firstPage: _collectionPage + 1);
    }
  }

  void _loadTab() {
    if (_selectedIndex == 1) {
      unawaited(_collectionRepo.refreshFromBangumi());
      if (_collectionStale) {
        _refreshCollectionView(throughPage: _collectionPage);
        return;
      }
      if (_collectionPage == 0 && !_isCollectionLoading) {
        if (_collectionStatusFilter == null && _collections.length == 0) {
          final cached = _collectionRepo.cachedCloudCollections.take(20);
          if (cached.isNotEmpty) {
            _collections.addPage(cached, reset: true);
            _history.prefetchWatchedCounts(
              cached.map((item) => item.bgmId).whereType<int>(),
            );
          }
        }
        _fetchCollectionData();
      }
      if (_stats == null) _fetchStats();
      return;
    }
    if (_historyAccount != _history.session.generation) {
      _historyAccount = _history.session.generation;
      unawaited(_history.syncRemoteToLocal());
    }
  }

  Future<void> _fetchStats() async {
    final revision = _collectionRepo.revision.value;
    try {
      final newStats = await _collectionRepo.getStats();
      if (mounted && revision == _collectionRepo.revision.value) {
        setState(() => _stats = newStats);
      }
    } catch (error) {
      Log.w('Library', '刷新收藏统计失败: $error');
    }
  }

  Future<void> _fetchCollectionData({
    int firstPage = 1,
    int? throughPage,
  }) async {
    if (firstPage > 1 && _isCollectionLoading) return;
    final generation = ++_collectionGeneration;
    final pages = <List<AnimeCollection>>[];
    var loaded = firstPage == 1 ? 0 : _collections.length;
    final status = _collectionStatusFilter;
    var page = firstPage;
    setState(() => _isCollectionLoading = true);
    try {
      while (true) {
        final response = await _collectionRepo.getList(
          page: page,
          pageSize: 20,
          status: status,
        );
        if (!mounted || generation != _collectionGeneration) return;
        _history.prefetchWatchedCounts(
          response.list.map((item) => item.bgmId).whereType<int>(),
        );
        pages.add(response.list);
        loaded += response.list.length;
        final hasMore = response.list.isNotEmpty && loaded < response.total;
        if (!hasMore || page >= (throughPage ?? firstPage)) {
          setState(() {
            _collections.addPage(
              pages.length == 1 ? pages.single : pages.expand((page) => page),
              reset: firstPage == 1,
            );
            _collectionPage = page;
            _hasMoreCollection = hasMore;
          });
          break;
        }
        page++;
      }
    } catch (error) {
      Log.w('Library', '获取收藏列表失败: $error');
    } finally {
      if (mounted && generation == _collectionGeneration) {
        setState(() => _isCollectionLoading = false);
        if (_collectionStale && _selectedIndex == 1) {
          _refreshCollectionView(throughPage: _collectionPage);
        }
      }
    }
  }

  void _onStatusFilterChanged(int? status) {
    if (_collectionStatusFilter == status) return;
    HapticFeedback.selectionClick();
    _collectionStatusFilter = status;
    _collectionPage = 0;
    _hasMoreCollection = false;
    _collections.addPage(const [], reset: true);
    _fetchCollectionData();
  }

  List<AnimeHistoryGroup> _visibleHistory() =>
      groupAnimeHistory(contentFilter.visibleItems(_history.getHistoryList()));

  Future<void> _selectHistoryToDelete() async {
    final account = _history.session.generation;
    final groups = _visibleHistory();
    if (groups.isEmpty) {
      showSnackBar('暂无可选择的观看历史');
      return;
    }
    final selected = <AnimeHistoryGroup>{};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('选择要删除的观看历史'),
          content: SizedBox(
            width: 360,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: groups.length,
              itemBuilder: (_, index) {
                final group = groups[index];
                final record = group.records.first;
                final episode = _historyEpisodeNumber(record);
                return CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(trimmed(record['title']) ?? '未知番剧'),
                  subtitle: episode == null ? null : Text('看到第$episode集'),
                  value: selected.contains(group),
                  onChanged: (checked) => setDialogState(() {
                    if (checked == true) {
                      selected.add(group);
                    } else {
                      selected.remove(group);
                    }
                  }),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: Text(
                selected.isEmpty ? '删除所选' : '删除所选（${selected.length} 部）',
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted ||
        confirmed != true ||
        account != _history.session.generation) {
      return;
    }
    await _deleteHistoryGroups(selected);
  }

  Future<void> _confirmHistoryDeletion(AnimeHistoryGroup group) async {
    final account = _history.session.generation;
    HapticFeedback.mediumImpact();
    final title = trimmed(group.records.first['title']) ?? '这部番剧';
    final confirmed = await showAppConfirmDialog(
      context,
      title: '删除观看历史',
      content: '删除《$title》的所有分集记录？',
      confirmText: '删除',
      cancelText: '取消',
      isDestructive: true,
    );
    if (mounted && confirmed && account == _history.session.generation) {
      await _deleteHistoryGroups([group]);
    }
  }

  Future<void> _deleteHistoryGroups(
    Iterable<AnimeHistoryGroup> selected,
  ) async {
    if (_deletingHistory) return;
    setState(() => _deletingHistory = true);
    try {
      await _history.deleteHistory([
        for (final group in selected) ...group.records,
      ]);
    } catch (error) {
      if (mounted) showSnackBar('删除历史失败：$error', isError: true);
    } finally {
      if (mounted) setState(() => _deletingHistory = false);
    }
  }

  Future<void> _clearHistory() async {
    final confirmed = await showAppConfirmDialog(
      context,
      title: '清空历史',
      content: '确定要清空所有历史记录吗？此操作无法撤销。',
      confirmText: '确定',
      cancelText: '取消',
      isDestructive: true,
    );
    if (!confirmed) return;
    try {
      await _history.clearHistory();
    } catch (error) {
      if (mounted) showSnackBar('清空历史失败：$error', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CustomScrollView(
        controller: _scrollController,
        slivers: [
          SliverAppBar(
            pinned: true,
            automaticallyImplyLeading: !widget.embedded,
            title: Text(
              widget.embedded
                  ? (_selectedIndex == 1 ? '我的追番' : '观看历史')
                  : '我的片库',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            actions: [
              if (_selectedIndex == 0 &&
                  _history.getHistoryList().isNotEmpty) ...[
                IconButton(
                  icon: _deletingHistory
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.checklist_rounded),
                  onPressed: _deletingHistory ? null : _selectHistoryToDelete,
                  tooltip: '选择删除历史',
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: _deletingHistory ? null : _clearHistory,
                  tooltip: '清空历史',
                ),
              ],
              if (_selectedIndex == 1)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () async {
                    final revision = _collectionRepo.revision.value;
                    await _collectionRepo.refreshFromBangumi();
                    if (mounted && revision == _collectionRepo.revision.value) {
                      _refreshCollectionView();
                    }
                  },
                  tooltip: '刷新',
                ),
              const SizedBox(width: 8),
            ],
          ),
          if (!widget.embedded)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 0, label: Text('历史记录')),
                    ButtonSegment(value: 1, label: Text('我的追番')),
                  ],
                  showSelectedIcon: false,
                  selected: {_selectedIndex},
                  onSelectionChanged: (selection) {
                    HapticFeedback.selectionClick();
                    setState(() => _selectedIndex = selection.single);
                    _loadTab();
                  },
                ),
              ),
            ),
          if (_selectedIndex == 1)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: _buildStatusFilterChips(),
              ),
            ),
          if (_selectedIndex == 1)
            SliverToBoxAdapter(
              child: ValueListenableBuilder<bool>(
                valueListenable: _collectionRepo.servingCache,
                builder: (context, offline, _) {
                  if (!offline) return const SizedBox.shrink();
                  final theme = Theme.of(context);
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.cloud_off_rounded,
                            size: 16,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'AniBaka 服务器暂时连不上，显示的是本地缓存',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          _selectedIndex == 0
              ? ValueListenableBuilder<bool>(
                  valueListenable: contentFilter,
                  builder: (_, _, _) => _buildHistoryContent(),
                )
              : ValueListenableBuilder<List<AnimeCollection>>(
                  valueListenable: _collections,
                  builder: (_, items, _) => _buildCollectionContent(items),
                ),
          if (_selectedIndex == 1 &&
              _isCollectionLoading &&
              _collections.length > 0)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            ),
          if (_selectedIndex == 1 &&
              _hasMoreCollection &&
              !_isCollectionLoading)
            SliverToBoxAdapter(
              child: TextButton(
                onPressed: () =>
                    _fetchCollectionData(firstPage: _collectionPage + 1),
                child: const Text('加载更多'),
              ),
            ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 80)),
        ],
      ),
    );
  }

  Widget _buildStatusFilterChips() {
    const filters = <CollectionStatus?>[null, ...CollectionStatus.filterOrder];
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: filters.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final status = filters[index];
          final label = status?.label ?? '全部';
          final statusValue = status?.value;
          final count = _stats?[status];
          final isSelected = _collectionStatusFilter == statusValue;

          return ChoiceChip(
            label: Text(
              (count ?? 0) > 0 ? '$label $count' : label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                color: isSelected
                    ? (isDark
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onPrimary)
                    : (isDark ? Colors.white70 : Colors.black87),
              ),
            ),
            selected: isSelected,
            onSelected: (_) => _onStatusFilterChanged(statusValue),
            showCheckmark: false,
            selectedColor: isDark
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.primary,
            backgroundColor: isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.04),
            side: BorderSide.none,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(17),
            ),
          );
        },
      ),
    );
  }

  Widget _buildGrid(
    int itemCount,
    Widget Function(BuildContext, int) itemBuilder,
  ) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverMasonryGrid.count(
        crossAxisCount: _getGridCrossAxisCount(context),
        mainAxisSpacing: 16,
        crossAxisSpacing: 16,
        childCount: itemCount,
        itemBuilder: itemBuilder,
      ),
    );
  }

  Widget _buildHistoryContent() {
    final groups = _visibleHistory();
    if (groups.isEmpty) {
      return _buildEmptyState(Icons.history_toggle_off, '暂无历史记录');
    }
    return _buildGrid(groups.length, (context, index) {
      final group = groups[index];
      final episodes = historyEpisodes(group.records);
      return _HistoryCard(
        data: group.records.first,
        onTap: () => _navigateToPlayer(
          PlaybackRequest.fromHistory(group.records.first, bgmId: group.bgmId),
        ),
        episodeCount: episodes.length,
        onDelete: _deletingHistory
            ? null
            : () => _confirmHistoryDeletion(group),
        onEpisodes: () => _openHistoryEpisodes(episodes, group.bgmId),
      );
    });
  }

  Widget _buildCollectionContent(List<AnimeCollection> items) {
    if (_isCollectionLoading && _collections.length == 0) {
      final color = Theme.of(context).colorScheme.surfaceContainerHighest;
      return _buildGrid(
        _getGridCrossAxisCount(context) * 3,
        (_, _) => AspectRatio(
          aspectRatio: 2 / 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      );
    }

    if (items.isEmpty) {
      final filterLabel = _collectionStatusFilter != null
          ? CollectionStatus.fromValue(_collectionStatusFilter)?.label ?? ''
          : '';
      return _buildEmptyState(
        Icons.bookmark_border_rounded,
        filterLabel.isNotEmpty ? '暂无「$filterLabel」的番剧' : '暂无追番记录',
      );
    }

    return _buildGrid(items.length, (context, index) {
      final item = items[index];
      return _CollectionCard(
        collection: item,
        heroTag: 'collection_${_heroScope}_$index',
        onTap: () => _handleCollectionCardTap(item),
      );
    });
  }

  Widget _buildEmptyState(IconData icon, String text) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 56, color: color.withValues(alpha: 0.4)),
            const SizedBox(height: 16),
            Text(text, style: TextStyle(fontSize: 15, color: color)),
          ],
        ),
      ),
    );
  }

  int _getGridCrossAxisCount(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 1200) return 6;
    if (width >= 900) return 5;
    if (width >= 600) return 4;
    return 3;
  }

  Future<void> _openHistoryEpisodes(
    List<HistoryRecord> episodes,
    int? bgmId,
  ) async {
    final record = await showModalBottomSheet<HistoryRecord>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                trimmed(episodes.first['title']) ?? '分集记录',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: episodes.length,
                itemBuilder: (context, index) {
                  final record = episodes[index];
                  final episode = _historyEpisodeNumber(record);
                  final info = resolveProgressInfo(record);
                  final detail = [
                    ?trimmed(record['sourceDisplayName']),
                    if (info.positionText.isNotEmpty) info.positionText,
                    if (info.watchTimeText.isNotEmpty) info.watchTimeText,
                  ].join(' · ');
                  return ListTile(
                    leading: Icon(
                      index == 0
                          ? Icons.play_circle_filled_rounded
                          : Icons.play_circle_outline_rounded,
                      color: index == 0
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    title: Text(episode == null ? '播放记录' : '第$episode集'),
                    subtitle: detail.isEmpty ? null : Text(detail),
                    onTap: () => Navigator.pop(context, record),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && record != null) {
      await _navigateToPlayer(
        PlaybackRequest.fromHistory(record, bgmId: bgmId),
      );
    }
  }

  void _handleCollectionCardTap(AnimeCollection collection) {
    if ((collection.postId ?? 0) <= 0 && (collection.bgmId ?? 0) <= 0) return;
    _navigateToPlayer(PlaybackRequest.fromMap(collection.toDetailData()));
  }

  Future<void> _navigateToPlayer(PlaybackRequest request) =>
      NavigationService.toPlayback(context, request, autoMatch: false);
}

int? _historyEpisodeNumber(HistoryRecord record) {
  final index = toInt(record['index']);
  return toInt(record['episodeNumber']) ?? (index == null ? null : index + 1);
}

class _HistoryCard extends StatelessWidget {
  final HistoryRecord data;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  final int episodeCount;
  final VoidCallback onEpisodes;

  const _HistoryCard({
    required this.data,
    required this.onTap,
    required this.onDelete,
    required this.episodeCount,
    required this.onEpisodes,
  });

  @override
  Widget build(BuildContext context) {
    final progressInfo = resolveProgressInfo(data);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final episode = _historyEpisodeNumber(data);
    final detail = [
      if (progressInfo.watchTimeText.isNotEmpty) progressInfo.watchTimeText,
      if (progressInfo.positionText.isNotEmpty) progressInfo.positionText,
    ].join(' · ');
    return GestureDetector(
      onLongPress: onDelete,
      behavior: HitTestBehavior.opaque,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PostCard(data, onTap: onTap),
          Semantics(
            label: '分集记录 · $episodeCount',
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onEpisodes,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 5,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              episode == null ? '分集记录' : '看到第$episode集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                          Icon(
                            Icons.expand_more_rounded,
                            size: 17,
                            color: colors.onSurfaceVariant,
                          ),
                        ],
                      ),
                      if (detail.isNotEmpty)
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      const SizedBox(height: 4),
                      LinearProgressIndicator(
                        value: progressInfo.progress,
                        minHeight: 2,
                        borderRadius: BorderRadius.circular(2),
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  final AnimeCollection collection;
  final String heroTag;
  final VoidCallback onTap;

  const _CollectionCard({
    required this.collection,
    required this.heroTag,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: onTap,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 2 / 3,
          child: CollectionPoster(collection: collection, heroTag: heroTag),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 7, 2, 0),
          child: Text(
            trimmed(collection.displayTitle) ?? '未知番剧',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
      ],
    ),
  );
}
