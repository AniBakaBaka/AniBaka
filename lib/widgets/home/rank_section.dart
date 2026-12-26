import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:flutter/material.dart';

import 'package:baka/widgets/anime/post_card.dart';

class RankSection extends StatelessWidget {
  static const double _cardWidth = 136;
  static const double _cardAspectRatio = 2 / 3;
  static const double _cardHeight = _cardWidth / _cardAspectRatio;
  static const double _titleSize = 12;
  static const int _titleLines = 2;
  static const _rankNames = ['总榜', '季榜', '月榜', '日榜'];

  final List<Map>? items;
  final int selectedIndex;
  final ValueChanged<int> onTypeChanged;

  const RankSection({
    required this.items,
    required this.selectedIndex,
    required this.onTypeChanged,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final items = this.items;
    // Round each line separately and leave room for CJK fallback fonts.
    final fontSize = MediaQuery.textScalerOf(context).scale(_titleSize);
    final titleHeight = (fontSize * 1.35).ceilToDouble() * _titleLines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(context),
        SizedBox(
          height: _cardHeight + 4 + 8 + titleHeight,
          child: items == null || items.isEmpty
              ? Center(child: Text(items == null ? '正在加载排行…' : '暂无可显示的排行'))
              : ListView.builder(
                  key: ValueKey(selectedIndex),
                  padding: EdgeInsets.zero,
                  scrollDirection: Axis.horizontal,
                  itemExtent: _cardWidth + 12,
                  physics: const BouncingScrollPhysics(),
                  itemCount: items.length,
                  itemBuilder: (context, index) =>
                      _buildRankItem(context, items[index], index),
                ),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowSpacing: 6,
        children: [
          Text(
            '热门排行',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
              color: theme.textTheme.titleLarge?.color,
            ),
          ),
          Wrap(
            children: List.generate(_rankNames.length, (index) {
              final isSelected = selectedIndex == index;
              return GestureDetector(
                onTap: isSelected ? null : () => onTypeChanged(index),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: EdgeInsets.only(left: index == 0 ? 0 : 16),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.w500,
                      color: isSelected
                          ? theme.colorScheme.primary
                          : theme.textTheme.bodyMedium?.color?.withValues(
                              alpha: 0.5,
                            ),
                    ),
                    child: Text(_rankNames[index]),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildRankItem(BuildContext context, Map item, int index) {
    final rank = index + 1;
    final rankColor = switch (rank) {
      1 => const Color(0xFFFFD700),
      2 => const Color(0xFFC0C0C0),
      3 => const Color(0xFFCD7F32),
      _ => const Color(0xCC607D8B),
    };
    final card = Padding(
      padding: const EdgeInsets.only(right: 12, top: 4),
      child: SizedBox(
        width: _cardWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: _cardHeight,
              child: Stack(
                children: [
                  TransitionOriginClip(
                    borderRadius: BorderRadius.circular(8),
                    child: AspectRatio(
                      aspectRatio: _cardAspectRatio,
                      child: buildCachedImage(
                        item,
                        double.infinity,
                        double.infinity,
                      ),
                    ),
                  ),
                  _buildRankBadge(rank, rankColor),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: Text(
                item['title'] as String,
                maxLines: _titleLines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: _titleSize,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  color: Theme.of(context).textTheme.bodyMedium?.color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Builder(
      builder: (context) => GestureDetector(
        onTap: () {
          MobileRouteBinding.useClip(context);
          NavigationService.toDetail(context, item);
        },
        child: card,
      ),
    );
  }

  Widget _buildRankBadge(int rank, Color rankColor) {
    return Positioned(
      top: 0,
      left: 0,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: rankColor,
          borderRadius: const BorderRadius.only(
            bottomRight: Radius.circular(8),
          ),
        ),
        child: Text(
          '#$rank',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontStyle: FontStyle.italic,
            fontSize: 12,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}
