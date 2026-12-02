import 'dart:async';
import 'dart:math' as math;

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/playback/history_repository.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/common/skeletonizer.dart';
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
  List<Map<String, dynamic>> _historyList = [];
  List<AnimeCollection> _collectionList = [];
  CollectionStats? _stats;
  late int _selectedIndex = widget.initialIndex;
  bool _isCollectionLoading = false;
  int _collectionGeneration = 0;
  int? _collectionStatusFilter;
  int _collectionPage = 1;
  bool _hasMoreCollection = true;
  final ScrollController _scrollController = ScrollController();
  Timer? _collectionRefreshTimer;
  bool _collectionStale = false;

  bool get _isLoggedIn =>
      Instances.sp.getString('usertoken')?.isNotEmpty == true;

  @override
  void initState() {
    super.initState();
    _historyList = historyRepository.getHistoryList();
    final cached = collections.cachedCloudCollections;
    if (cached.isNotEmpty) {
      _collectionList = cached.take(20).toList();
      HistoryRepository.prefetchWatchedCounts(
        _collectionList.map((item) => item.bgmId).whereType<int>(),
      );
    }
    _scrollController.addListener(_onScroll);
    collections.revision.addListener(_onCollectionChanged);
    _loadInitialData();
  }

  @override
  void dispose() {
    collections.revision.removeListener(_onCollectionChanged);
    _collectionRefreshTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// 收藏在别处被改动时重新取统计与列表。
  void _onCollectionChanged() {
    if (!mounted) return;
    _collectionStale = true;
    _scheduleCollectionRefresh();
  }

  /// 合并 200ms 内的连续改动，只刷新一次。
  void _scheduleCollectionRefresh() {
    _collectionRefreshTimer?.cancel();
    _collectionRefreshTimer = Timer(const Duration(milliseconds: 200), () {
      if (!mounted || _selectedIndex != 1) return;
      _collectionStale = false;
      _fetchStats();
      _reloadCollectionInPlace();
    });
  }

  /// 收藏在别处改了以后重取列表，保留已经翻到的页数和滚动位置。
  Future<void> _reloadCollectionInPlace() async {
    final generation = ++_collectionGeneration;
    final status = _collectionStatusFilter;
    final merged = <AnimeCollection>[];
    var total = 0;
    var failed = false;
    for (var page = 1; page <= _collectionPage; page++) {
      try {
        final response = await collections.getList(
          page: page,
          pageSize: 20,
          status: status,
        );
        total = response.total;
        merged.addAll(response.list);
        if (response.list.isEmpty || merged.length >= total) break;
      } catch (e) {
        Log.w('Library', '刷新收藏列表失败: $e');
        failed = true;
        break;
      }
    }
    if (!mounted ||
        generation != _collectionGeneration ||
        status != _collectionStatusFilter) {
      return;
    }
    if (failed) {
      // 保留原来的列表，只收掉可能被这次刷新顶掉的加载状态。
      setState(() => _isCollectionLoading = false);
      return;
    }
    HistoryRepository.prefetchWatchedCounts(
      merged.map((item) => item.bgmId).whereType<int>(),
    );
    setState(() {
      _isCollectionLoading = false;
      _collectionList = merged;
      _hasMoreCollection = merged.length < total;
    });
  }

  void _onScroll() {
    if (_selectedIndex != 1 || !_hasMoreCollection || _isCollectionLoading) {
      return;
    }
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _fetchCollectionData(reset: false);
    }
  }

  Future<void> _loadInitialData() async {
    // Each resource handles its own failure and can update without the others.
    await Future.wait<void>([
      _fetchStats(),
      _fetchCollectionData(),
      if (_isLoggedIn)
        historyRepository.syncRemoteToLocal().then((_) {
          if (mounted) {
            setState(() => _historyList = historyRepository.getHistoryList());
          }
        }),
    ]);
  }

  Future<void> _fetchStats() async {
    try {
      final newStats = await collections.getStats();
      if (mounted) setState(() => _stats = newStats);
    } catch (error) {
      Log.w('Library', '刷新收藏统计失败: $error');
    }
  }

  Future<void> _fetchCollectionData({bool reset = true}) async {
    if (!reset && _isCollectionLoading) return;
    final generation = reset ? ++_collectionGeneration : _collectionGeneration;
    final status = _collectionStatusFilter;
    final page = reset ? 1 : _collectionPage + 1;
    setState(() => _isCollectionLoading = true);
    try {
      final response = await collections.getList(
        page: page,
        pageSize: 20,
        status: status,
      );
      // 列表出来时一次算好已看集数，卡片只读结果。
      HistoryRepository.prefetchWatchedCounts(
        response.list.map((item) => item.bgmId).whereType<int>(),
      );
      if (!mounted ||
          generation != _collectionGeneration ||
          status != _collectionStatusFilter) {
        return;
      }
      setState(() {
        // API pages can contain fixed-length lists, so merge into a new list.
        _collectionList = reset
            ? response.list
            : [..._collectionList, ...response.list];
        _collectionPage = page;
        _hasMoreCollection = _collectionList.length < response.total;
      });
    } catch (e) {
      Log.w('Library', '获取收藏列表失败: $e');
    } finally {
      if (mounted && generation == _collectionGeneration) {
        setState(() => _isCollectionLoading = false);
      }
    }
  }

  void _onStatusFilterChanged(int? status) {
    if (_collectionStatusFilter == status) return;
    HapticFeedback.selectionClick();
    _collectionStatusFilter = status;
    _fetchCollectionData();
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
    if (confirmed) {
      await historyRepository.clearHistory();
      if (_isLoggedIn) {
        AniBakaApi.clearPlayHistory().catchError((_) => false);
      }
      if (mounted) setState(() => _historyList = const []);
    }
  }

  int? _getFilterCount(int? statusValue) {
    if (_stats == null) return null;
    if (statusValue == null) return _stats!.total > 0 ? _stats!.total : null;
    final status = CollectionStatus.fromValue(statusValue);
    if (status == null) return null;
    final c = _stats!.countForStatus(status);
    return c > 0 ? c : null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: contentFilter,
    builder: (context, _) => _buildContent(context),
  );

  Widget _buildContent(BuildContext context) {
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
              if (_selectedIndex == 0 && _historyList.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: _clearHistory,
                  tooltip: '清空历史',
                ),
              if (_selectedIndex == 1)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () {
                    // 手动刷新要跳过冷却，先向 Bangumi 拉一次再读本地。
                    unawaited(
                      collections.refreshFromBangumi().then((_) {
                        if (!mounted) return;
                        _fetchCollectionData();
                        _fetchStats();
                      }),
                    );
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
                child: _buildSegmentedControl(),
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
                valueListenable: collections.servingCache,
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
              ? _buildHistoryContent()
              : _buildCollectionContent(),
          if (_selectedIndex == 1 &&
              _isCollectionLoading &&
              _collectionList.isNotEmpty)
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
          const SliverPadding(padding: EdgeInsets.only(bottom: 80)),
        ],
      ),
    );
  }

  Widget _buildSegmentedControl() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildSegmentTab(
              label: '历史记录',
              isSelected: _selectedIndex == 0,
              onTap: () {
                if (_selectedIndex == 0) return;
                HapticFeedback.selectionClick();
                setState(() => _selectedIndex = 0);
              },
            ),
          ),
          Expanded(
            child: _buildSegmentTab(
              label: '我的追番',
              isSelected: _selectedIndex == 1,
              onTap: () {
                if (_selectedIndex == 1) return;
                HapticFeedback.selectionClick();
                setState(() => _selectedIndex = 1);
                if (_collectionList.isEmpty) {
                  _fetchCollectionData();
                  _fetchStats();
                } else if (_collectionStale) {
                  _scheduleCollectionRefresh();
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentTab({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: isSelected
              ? (isDark
                    ? theme.colorScheme.primaryContainer
                    : theme.colorScheme.primary)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
            color: isSelected
                ? (isDark
                      ? theme.colorScheme.onPrimaryContainer
                      : theme.colorScheme.onPrimary)
                : (isDark ? Colors.white60 : Colors.black54),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusFilterChips() {
    const filters = <(int?, String)>[
      (null, '全部'),
      (3, '在看'),
      (1, '想看'),
      (2, '看过'),
      (4, '搁置'),
      (5, '抛弃'),
    ];
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: filters.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final (statusValue, label) = filters[index];
          final count = _getFilterCount(statusValue);
          final isSelected = _collectionStatusFilter == statusValue;

          return ChoiceChip(
            label: Text(
              count != null ? '$label $count' : label,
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
    final items = contentFilter.visibleItems(_historyList);
    if (items.isEmpty) {
      return _buildEmptyState(Icons.history_toggle_off, '暂无历史记录');
    }
    return _buildGrid(items.length, (context, index) {
      final item = items[index];
      return _HistoryCard(data: item, onTap: () => _handleHistoryCardTap(item));
    });
  }

  static const _dummyCollection = AnimeCollection(
    status: 3,
    postTitle: '动画名称占位符',
    rating: 8,
  );

  Widget _buildCollectionContent() {
    final items = contentFilter.value
        ? _collectionList.where((item) => !item.nsfw).toList(growable: false)
        : _collectionList;
    if (_isCollectionLoading && _collectionList.isEmpty) {
      return _buildGrid(
        _getGridCrossAxisCount(context) * 3,
        (context, index) => AppSkeletonizer(
          enabled: true,
          child: _CollectionCard(
            collection: _dummyCollection,
            heroTag: 'collection_loading_${_heroScope}_$index',
            onTap: () {},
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

  void _handleHistoryCardTap(Map data) {
    _navigateToPlayer(PlaybackRequest.fromHistory(data));
  }

  void _handleCollectionCardTap(AnimeCollection collection) {
    final hasPostId = collection.postId != null && collection.postId! > 0;
    final id = hasPostId ? collection.postId : collection.bgmId;
    if (id == null || id <= 0) return;

    final title = collection.displayTitle;
    _navigateToPlayer(
      PlaybackRequest.fromMap({
        'id': id,
        'title': title.isEmpty && !hasPostId ? '加载中...' : title,
        'content': collection.displayCover,
        'nsfw': collection.nsfw,
        'image': collection.displayCover,
        if (collection.bgmId != null) 'bgmId': collection.bgmId,
        if (!hasPostId) 'source': 'bgm',
      }),
    );
  }

  Future<void> _navigateToPlayer(PlaybackRequest request) async {
    await NavigationService.toPlayback(context, request, autoMatch: false);
    if (mounted) {
      setState(() => _historyList = historyRepository.getHistoryList());
    }
  }
}

class _HistoryCard extends StatelessWidget {
  final Map data;
  final VoidCallback onTap;

  const _HistoryCard({required this.data, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final progressInfo = resolveProgressInfo(data);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final episodeIndex = int.tryParse(data['index']?.toString() ?? '');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Stack(
          children: [
            PostCard(data, onTap: onTap),
            if (episodeIndex != null)
              Positioned(
                top: 8,
                right: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '看到第${episodeIndex + 1}集',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              progressInfo.watchTimeText,
              style: TextStyle(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 10,
              ),
            ),
            Text(
              progressInfo.positionText,
              style: TextStyle(
                color: theme.colorScheme.primary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: progressInfo.progress,
            backgroundColor: isDark
                ? Colors.white12
                : Colors.black.withValues(alpha: 0.08),
            valueColor: AlwaysStoppedAnimation<Color>(
              theme.colorScheme.primary,
            ),
            minHeight: 3,
          ),
        ),
      ],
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

  static const _statusColors = {
    1: Color(0xFF34D399),
    2: Color(0xFFA78BFA),
    3: Color(0xFF60A5FA),
    4: Color(0xFFFBBF24),
    5: Color(0xFFF87171),
  };

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: historyRepository.revision,
    builder: (context, _, _) => _buildCard(context),
  );

  Widget _buildCard(BuildContext context) {
    final statusColor = _statusColors[collection.status] ?? Colors.grey;
    final statusText =
        CollectionStatus.fromValue(collection.status)?.label ?? '';
    final title = collection.displayTitle;
    final bgmId = collection.bgmId;
    final localWatched = bgmId == null
        ? 0
        : HistoryRepository.watchedCountForBgm(bgmId);
    final epWatched = math.max(collection.epWatched ?? 0, localWatched);
    final hasEp = epWatched > 0;
    final hasTotal = collection.epTotal != null && collection.epTotal! > 0;

    final mapData = {
      'title': title.isNotEmpty ? title : '未知番剧',
      'content': collection.displayCover,
      'url': collection.displayCover,
      '_heroTag': heroTag,
    };

    String? remainingText;
    if (hasTotal && hasEp && collection.epTotal! >= epWatched) {
      final remain = collection.epTotal! - epWatched;
      remainingText = remain > 0 ? '剩 $remain 集' : '已看完';
    } else if (hasTotal) {
      remainingText = '全 ${collection.epTotal} 集';
    } else if (hasEp) {
      remainingText = '已看 $epWatched 集';
    }

    return Stack(
      children: [
        PostCard(mapData, onTap: onTap),
        Positioned(
          top: 8,
          left: 8,
          right: 8,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (statusText.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        statusText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (collection.bgmRating != null &&
                      collection.bgmRating! > 0) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.star_rounded,
                            size: 10,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            collection.bgmRating!.toStringAsFixed(1),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              if (remainingText != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    remainingText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
