import 'package:baka/api/bgm.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:flutter/material.dart';

/// 详情页的相关动画。只读取关系列表，不为每个条目额外预取详情。
class AnimeDetailRelatedSection extends StatefulWidget {
  const AnimeDetailRelatedSection({
    required this.subjectId,
    required this.onAnimeTap,
    this.padding,
    this.tvFocusable = false,
    super.key,
  });

  final int subjectId;
  final ValueChanged<Map<String, dynamic>> onAnimeTap;
  final EdgeInsetsGeometry? padding;
  final bool tvFocusable;

  @override
  State<AnimeDetailRelatedSection> createState() =>
      _AnimeDetailRelatedSectionState();
}

class _AnimeDetailRelatedSectionState extends State<AnimeDetailRelatedSection> {
  late Future<List<Map<String, dynamic>>> _items = getRelatedAnimeCards(
    widget.subjectId,
  );

  @override
  void didUpdateWidget(covariant AnimeDetailRelatedSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.subjectId != widget.subjectId) {
      _items = getRelatedAnimeCards(widget.subjectId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: contentFilter,
      builder: (context, _) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _items,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SizedBox(
              height: 260,
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            if (widget.tvFocusable) {
              return Padding(
                padding: widget.padding ?? EdgeInsets.zero,
                child: TvFocusableChip(
                  label: '关联条目加载失败，点击重试',
                  icon: Icons.refresh_rounded,
                  fontSize: 14,
                  onPressed: () => setState(
                    () => _items = getRelatedAnimeCards(widget.subjectId),
                  ),
                ),
              );
            }
            return const Center(child: Text('相关动画加载失败'));
          }
          final items = contentFilter.visibleItems(snapshot.data!);
          if (items.isEmpty) {
            return Padding(
              padding: widget.padding ?? EdgeInsets.zero,
              child: widget.tvFocusable
                  ? const Text('暂无相关动画')
                  : const Center(child: Text('暂无相关动画')),
            );
          }
          return SizedBox(
            height: 260,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: widget.padding,
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (context, index) {
                final item = items[index];
                final card = SizedBox(
                  width: 140,
                  child: PostCard(
                    item,
                    useCoverHero: !widget.tvFocusable,
                    onTap: () => widget.onAnimeTap(item),
                  ),
                );
                if (!widget.tvFocusable) return card;
                return TvFocusable(
                  onPressed: () => widget.onAnimeTap(item),
                  borderRadius: BorderRadius.circular(12),
                  focusScale: 1.06,
                  focusBorderWidth: 2.5,
                  child: IgnorePointer(child: card),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
