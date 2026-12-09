import 'package:flutter/material.dart';

import 'package:baka/models/bgm.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/pages/anime_detail/bgm_detail_page.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';

class BgmFollowPill extends StatelessWidget {
  final String title;
  final BgmInfo bgmInfo;
  final CollectionStatus? status;
  final VoidCallback onFollowPressed;

  const BgmFollowPill({
    required this.title,
    required this.bgmInfo,
    required this.onFollowPressed,
    this.status,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final score = bgmInfo.score;
    final subjectId = bgmInfo.subjectId;
    final visual = collectionStatusVisuals[status];
    final followColor = visual?.$1 ?? theme.colorScheme.primary;
    final followIcon = visual?.$2 ?? Icons.add_rounded;
    final followLabel = status?.label ?? '追番';

    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      foregroundColor: followColor,
      iconSize: 15,
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );
    return Material(
      color: followColor.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: followColor.withValues(alpha: 0.14)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (score != null) ...[
            PlatformTooltip(
              message: subjectId == null ? 'Bangumi 评分' : '查看 Bangumi 详情',
              child: TextButton.icon(
                style: buttonStyle.copyWith(
                  foregroundColor: const WidgetStatePropertyAll(Colors.orange),
                ),
                onPressed: subjectId == null
                    ? null
                    : () => BgmDetailPage.show(
                        context,
                        subjectId: subjectId,
                        title: title,
                        imageUrl: bgmInfo.imageUrl,
                        initialScore: score,
                      ),
                icon: const Icon(Icons.star_rounded),
                label: Text(score.toStringAsFixed(1)),
              ),
            ),
            Container(
              width: 1,
              height: 16,
              color: theme.dividerColor.withValues(alpha: 0.32),
            ),
          ],
          PlatformTooltip(
            message: status == null ? '追番' : '已标记为「${status!.label}」，点击修改',
            child: TextButton.icon(
              style: buttonStyle,
              onPressed: onFollowPressed,
              icon: Icon(followIcon),
              label: Text(followLabel),
            ),
          ),
        ],
      ),
    );
  }
}
