import 'package:baka/models/bgm.dart';
import 'package:baka/widgets/anime_detail/anime_detail_comments.dart';
import 'package:baka/widgets/anime_detail/anime_detail_overview.dart';
import 'package:baka/widgets/anime_detail/anime_detail_people.dart';
import 'package:baka/widgets/platform/tv/tv_detail_section.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

/// The character and staff rows load independently once they are visible.
class TvPeopleSections extends StatelessWidget {
  const TvPeopleSections({
    required this.active,
    required this.loadCharacters,
    required this.loadStaff,
    required this.onFocused,
    super.key,
  });

  final bool active;
  final Future<List<Map<String, dynamic>>> Function() loadCharacters;
  final Future<List<BgmStaffMember>> Function() loadStaff;
  final VoidCallback onFocused;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      characterSection(loadCharacters, active: active, onFocused: onFocused),
      staffSection(loadStaff, active: active, onFocused: onFocused),
    ],
  );
}

class TvDetailCommentsSection extends StatelessWidget {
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
  Widget build(BuildContext context) {
    if (!active || subjectId == null) {
      return TvDetailSection(
        title: '评价',
        onFocused: onFocused,
        child: active
            ? const _TvEmptyHint('暂无评价')
            : const SizedBox(height: 196),
      );
    }
    return SubjectCommentsBuilder(
      subjectId: subjectId!,
      builder: (context, page) => TvDetailSection(
        title: '评价',
        subtitle: page.total == 0
            ? null
            : '共 ${MaterialLocalizations.of(context).formatDecimal(page.total)} 条',
        onFocused: onFocused,
        child: _buildBody(context, page),
      ),
    );
  }

  Widget _buildBody(BuildContext context, SubjectCommentsState page) {
    final isDark = context.isTvDark;
    if (page.loading && page.items.isEmpty) {
      return const SizedBox(
        height: 196,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (page.failed && page.items.isEmpty) {
      return _TvRetryChip(label: '评价加载失败，点击重试', onPressed: page.loadNext);
    }
    if (page.items.isEmpty && page.done) {
      return const _TvEmptyHint('暂无评价');
    }

    final showTail = !page.done;
    return SizedBox(
      height: 136 + MediaQuery.textScalerOf(context).scale(60),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
        itemCount: page.items.length + (showTail ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: 16),
        itemBuilder: (context, index) {
          if (index >= page.items.length) {
            return Center(
              child: TvFocusableChip(
                label: page.loading
                    ? '加载中...'
                    : (page.failed ? '点击重试' : '加载更多'),
                icon: page.failed
                    ? Icons.refresh_rounded
                    : Icons.more_horiz_rounded,
                fontSize: 14,
                onPressed: page.loadNext,
              ),
            );
          }

          final comment = page.items[index];
          return TvFocusable(
            onPressed: () => showDetailDialog(
              context,
              SingleChildScrollView(
                primary: true,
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
