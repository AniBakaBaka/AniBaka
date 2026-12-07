import 'package:baka/app/navigation.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/services/playback/playback_content.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'package:baka/pages/search/tag_page.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/reg_utils.dart';
import 'package:baka/widgets/common/scale_button.dart';
import 'package:baka/widgets/player/bgm_follow_pill.dart';

import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/widgets/danmaku/danmaku_list_sheet.dart';

/// 播放页视频详情卡片
class VideoDetailCard extends StatelessWidget {
  final PlaybackContent content;
  final ValueNotifier<CollectionStatus?> followNotifier;
  final VoidCallback onFollowPressed;
  final VoidCallback onShowDetail;
  final DanmakuController danmakuController;
  final VoidCallback onSourceTap;
  final bool isSearching;

  const VideoDetailCard({
    required this.content,
    required this.followNotifier,
    required this.onFollowPressed,
    required this.onShowDetail,
    required this.danmakuController,
    required this.onSourceTap,
    this.isSearching = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actionStyle = TextButton.styleFrom(
      backgroundColor: theme.cardColor,
      foregroundColor: theme.colorScheme.onSurfaceVariant,
      textStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      minimumSize: const Size(0, 36),
      side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.1)),
    );
    final mutedColor = theme.textTheme.bodyMedium?.color?.withValues(
      alpha: 0.4,
    );
    final airDate = content.bgmDetailData?['date'] as String?;
    final postId = content.validPostId;
    final avatar = content.data['uqq'] as String?;
    final time = formatDate(
      airDate == null || airDate.isEmpty
          ? content.data['time'] as String? ?? ''
          : airDate,
    );
    final mutedStyle = TextStyle(
      color: mutedColor,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    );
    final metadata = [
      if (time.isNotEmpty) time,
      if (postId != null) 'gv$postId',
    ].join(' · ');
    final hasMetadata =
        metadata.isNotEmpty || (avatar != null && avatar.isNotEmpty);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  content.title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                    color: theme.textTheme.titleLarge?.color,
                    height: 1.3,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<CollectionStatus?>(
                valueListenable: followNotifier,
                builder: (context, status, _) => BgmFollowPill(
                  title: content.title,
                  bgmInfo: content.bgmInfo,
                  status: status,
                  onFollowPressed: onFollowPressed,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          OverflowBar(
            alignment: hasMetadata
                ? MainAxisAlignment.spaceBetween
                : MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            children: [
              if (hasMetadata)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [
                    if (avatar != null && avatar.isNotEmpty)
                      ClipOval(
                        child: CachedNetworkImage(
                          memCacheWidth: 80,
                          imageUrl: getAvatar(avatar: avatar),
                          width: 18,
                          height: 18,
                        ),
                      ),
                    if (metadata.isNotEmpty) Text(metadata, style: mutedStyle),
                  ],
                ),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                children: [
                  ListenableBuilder(
                    listenable: danmakuController,
                    builder: (context, _) => TextButton.icon(
                      style: actionStyle,
                      onPressed: () => DanmakuListSheet.show(
                        context,
                        danmakuController,
                        defaultTitle: content.title,
                        defaultEpisode: content.currentEpisodeNumber,
                      ),
                      icon: const Icon(Icons.subtitles_outlined, size: 14),
                      label: Text(
                        danmakuController.loading
                            ? '弹幕加载中'
                            : '弹幕 ${danmakuController.items.length}',
                      ),
                    ),
                  ),
                  TextButton.icon(
                    style: actionStyle,
                    onPressed: onShowDetail,
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 14,
                    ),
                    label: const Text('简介'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 2),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              spacing: 6,
              children: [
                _SourceChip(
                  sourceName: content.sourceName,
                  lineName: content.lineName,
                  isSearching: isSearching,
                  onTap: onSourceTap,
                ),
                for (final tag in content.tags) _TagChip(tag: tag),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.tag});

  final String tag;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    return ScaleButton(
      onTap: () => NavigationService.push<void>(context, TagPage(tag, 0)),
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: primary.withValues(alpha: isDark ? 0.1 : 0.06),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '#',
              style: TextStyle(
                color: primary.withValues(alpha: 0.5),
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 2),
            Text(
              tag,
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color?.withValues(
                  alpha: 0.75,
                ),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({
    required this.sourceName,
    required this.onTap,
    this.lineName,
    this.isSearching = false,
  });

  final String sourceName;
  final String? lineName;
  final VoidCallback onTap;
  final bool isSearching;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    final label = isSearching
        ? '正在匹配播放源'
        : (lineName != null ? '$sourceName · $lineName' : sourceName);

    return ScaleButton(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: primary.withValues(alpha: isDark ? 0.15 : 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sensors_rounded, size: 14, color: primary),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: primary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.keyboard_arrow_right_rounded,
              size: 13,
              color: primary.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }
}
