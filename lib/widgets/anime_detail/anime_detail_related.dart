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
    this.tvFocusable = false,
    super.key,
  });

  final int subjectId;
  final ValueChanged<Map<String, dynamic>> onAnimeTap;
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
          final tv = widget.tvFocusable;
          if (snapshot.hasError) {
            void retry() =>
                setState(() => _items = getRelatedAnimeCards(widget.subjectId));
            return Center(
              child: tv
                  ? TvFocusableChip(
                      label: '相关动画加载失败，重试',
                      icon: Icons.refresh_rounded,
                      onPressed: retry,
                    )
                  : TextButton(
                      onPressed: retry,
                      child: const Text('相关动画加载失败，重试'),
                    ),
            );
          }
          final items = contentFilter.visibleItems(snapshot.data!);
          if (items.isEmpty) return const Center(child: Text('暂无相关动画'));
          Widget item(BuildContext context, int i) {
            void open() => widget.onAnimeTap(items[i]);
            final card = IgnorePointer(
              child: PostCard(items[i], useCoverHero: !tv, onTap: open),
            );
            return tv
                ? TvFocusable(
                    onPressed: open,
                    child: SizedBox(width: 140, child: card),
                  )
                : InkWell(
                    onTap: open,
                    borderRadius: BorderRadius.circular(12),
                    child: card,
                  );
          }

          if (!tv) {
            return GridView.builder(
              padding: const EdgeInsets.all(16),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 192,
                childAspectRatio: .57,
                crossAxisSpacing: 14,
                mainAxisSpacing: 16,
              ),
              itemCount: items.length,
              itemBuilder: item,
            );
          }
          return SizedBox(
            height: 268,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: item,
            ),
          );
        },
      ),
    );
  }
}
