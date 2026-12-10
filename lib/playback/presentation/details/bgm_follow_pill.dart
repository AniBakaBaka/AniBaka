import 'package:flutter/material.dart';

import 'package:baka/playback/presentation/desktop_player_colors.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/pages/anime_detail/bgm_detail_page.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/common/value_selector.dart';

class BgmFollowPill extends StatelessWidget {
  final String title;
  final PlaybackContent content;
  final VoidCallback onFollowPressed;

  const BgmFollowPill({
    required this.title,
    required this.content,
    required this.onFollowPressed,
    super.key,
  });

  @override
  Widget build(BuildContext context) =>
      ValueSelector<AnimeCollection?, CollectionStatus?>(
        valueListenable: content.collection,
        select: (entry) => CollectionStatus.fromValue(entry?.status),
        builder: _buildPill,
      );

  Widget _buildPill(BuildContext context, CollectionStatus? status) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final mobile =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;
    final bgmInfo = content.bgmInfo;
    final score = bgmInfo.score;
    final subjectId = bgmInfo.subjectId;
    final visual = collectionStatusVisuals[status];
    final scoreColor = mobile
        ? colors.onPrimaryContainer
        : DesktopPlayerColors.score;
    final followColor = mobile
        ? colors.onPrimaryContainer
        : visual?.$1 ?? DesktopPlayerColors.accent;
    final followIcon = visual?.$2 ?? Icons.add_rounded;
    final followLabel = status?.label ?? '追番';

    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 32),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      foregroundColor: !mobile && status != null ? Colors.white70 : followColor,
      iconSize: 14,
      textStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    );
    return Material(
      color: mobile ? colors.primaryContainer : const Color(0xFF16191E),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: mobile ? colors.outlineVariant : DesktopPlayerColors.border,
          width: 0.8,
        ),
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
                  foregroundColor: WidgetStatePropertyAll(scoreColor),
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
                icon: Icon(Icons.star_rounded, color: scoreColor),
                label: Text(score.toStringAsFixed(1)),
              ),
            ),
            Container(
              width: 1,
              height: 14,
              color: mobile ? colors.outlineVariant : Colors.white12,
            ),
          ],
          PlatformTooltip(
            message: status == null ? '追番' : '已标记为「${status.label}」，点击修改',
            child: TextButton.icon(
              style: buttonStyle,
              onPressed: onFollowPressed,
              icon: Icon(followIcon, color: followColor),
              label: Text(followLabel),
            ),
          ),
        ],
      ),
    );
  }
}
