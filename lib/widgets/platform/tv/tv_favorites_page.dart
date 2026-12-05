import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:flutter/material.dart';

import 'package:baka/models/collection.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/common/skeletonizer.dart';

class TvFavoritesPage extends StatefulWidget {
  const TvFavoritesPage({super.key});

  @override
  State<TvFavoritesPage> createState() => _TvFavoritesPageState();
}

class _TvFavoritesPageState extends State<TvFavoritesPage> {
  bool _isLoading = false;
  final _items = FilteredPages<AnimeCollection>((item) => item.nsfw);
  int _page = 0, _generation = 0;
  bool _hasMore = false;
  var _selectedStatus = CollectionStatus.doing;

  @override
  void initState() {
    super.initState();
    collections.revision.addListener(_loadData);
    collections.refreshFromBangumi();
    _loadData();
  }

  @override
  void dispose() {
    collections.revision.removeListener(_loadData);
    _items.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final generation = _generation;
    await collections.refreshFromBangumi();
    if (mounted && generation == _generation) await _loadData();
  }

  Future<void> _loadData({bool next = false}) async {
    if (next && (_isLoading || !_hasMore)) return;
    final generation = ++_generation;
    final page = next ? _page + 1 : 1;
    setState(() => _isLoading = true);
    try {
      final result = await collections.getList(
        page: page,
        pageSize: 24,
        status: _selectedStatus.value,
      );
      if (!mounted || generation != _generation) return;
      _page = page;
      _hasMore =
          result.list.isNotEmpty &&
          (page - 1) * result.pageSize + result.list.length < result.total;
      _items.addPage(result.list, reset: !next);
    } catch (e) {
      Log.w('TvFavorites', '加载追番列表错误: $e');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<List<AnimeCollection>>(
        valueListenable: _items,
        builder: (context, items, _) => _buildContent(context, items),
      );

  Widget _buildContent(BuildContext context, List<AnimeCollection> items) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.star_rounded,
                color: Theme.of(context).colorScheme.primary,
                size: 28,
              ),
              const SizedBox(width: 12),
              Text(
                '我的追番',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  color: context.tvTextColor,
                  letterSpacing: 1.2,
                ),
              ),
              const Spacer(),
              TvFocusable(
                onPressed: _refresh,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: context.tvHighlightColor(0.08),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.refresh_rounded,
                        size: 18,
                        color: context.tvTextColor,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '同步云端',
                        style: TextStyle(
                          fontSize: 14,
                          color: context.tvTextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),

          Row(
            children: CollectionStatus.filterOrder.map((tab) {
              final isSelected = _selectedStatus == tab;
              return Padding(
                padding: const EdgeInsets.only(right: 12),
                child: TvFocusableChip(
                  label: tab.label,
                  icon: switch (tab) {
                    CollectionStatus.doing => Icons.play_circle_outline_rounded,
                    CollectionStatus.wish => Icons.favorite_border_rounded,
                    CollectionStatus.collect =>
                      Icons.check_circle_outline_rounded,
                    CollectionStatus.onHold =>
                      Icons.pause_circle_outline_rounded,
                    CollectionStatus.dropped => Icons.cancel_outlined,
                  },
                  isSelected: isSelected,
                  onPressed: () {
                    if (!isSelected) {
                      _selectedStatus = tab;
                      _page = 0;
                      _hasMore = false;
                      _items.addPage(const [], reset: true);
                      _loadData();
                    }
                  },
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 24),

          Expanded(
            child: _isLoading && _page == 0
                ? _buildSkeletonGrid()
                : items.isEmpty && !_hasMore
                ? _buildEmptyView()
                : FocusTraversalGroup(
                    policy: ReadingOrderTraversalPolicy(),
                    child: GridView.builder(
                      physics: const BouncingScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 6,
                            childAspectRatio: 0.55,
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 24,
                          ),
                      key: ValueKey(_selectedStatus),
                      itemCount: items.length + (_hasMore ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == items.length) {
                          return TvFocusable(
                            onPressed: () => _loadData(next: true),
                            child: Center(
                              child: Text(_isLoading ? '加载中…' : '加载更多'),
                            ),
                          );
                        }
                        final item = items[index];
                        return _TvFavoriteCard(
                          key: ValueKey((item.bgmId, item.postId, index)),
                          item: item,
                          onPressed: () => NavigationService.toDetail(
                            context,
                            item.toDetailData(),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonGrid() {
    return AppSkeletonizer(
      enabled: true,
      child: GridView.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 6,
          childAspectRatio: 0.55,
          crossAxisSpacing: 16,
          mainAxisSpacing: 24,
        ),
        itemCount: 12,
        itemBuilder: (context, index) => Container(
          decoration: BoxDecoration(
            color: Colors.white10,
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.star_outline_rounded,
            color: context.tvTextHintColor,
            size: 64,
          ),
          const SizedBox(height: 16),
          Text(
            '这里空空如也，快去添加收藏吧',
            style: TextStyle(color: context.tvTextHintColor, fontSize: 16),
          ),
        ],
      ),
    );
  }
}

class _TvFavoriteCard extends StatelessWidget {
  final AnimeCollection item;
  final VoidCallback onPressed;

  const _TvFavoriteCard({
    required this.item,
    required this.onPressed,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final rating = item.bgmRating;

    return TvFocusable(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  buildNetworkImage(
                    item.displayCover,
                    double.infinity,
                    double.infinity,
                  ),
                  if (item.epWatched != null && item.epWatched! > 0)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: context.tvShadowColor(0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '看到第${item.epWatched}集',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  if (rating != null && rating > 0)
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: context.tvShadowColor(0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star,
                              color: Colors.amber,
                              size: 12,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              rating.toStringAsFixed(1),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            item.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tvTextColor,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}
