import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'package:baka/app/navigation.dart';
import 'package:baka/pages/search/tag_page.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/presentation/details/bgm_follow_pill.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/reg_utils.dart';

/// 播放页视频详情卡片
class VideoDetailCard extends StatelessWidget {
  final PlaybackContent content;
  final VoidCallback onFollowPressed;
  final VoidCallback onShowDetail;
  final VoidCallback onShowDanmaku;
  final DanmakuController danmakuController;
  final VoidCallback onSourceTap;
  final bool isSearching;

  const VideoDetailCard({
    required this.content,
    required this.onFollowPressed,
    required this.onShowDetail,
    required this.onShowDanmaku,
    required this.danmakuController,
    required this.onSourceTap,
    this.isSearching = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final line = content.lineName;
    final sourceLabel = isSearching
        ? '正在匹配播放源'
        : line == null
        ? content.sourceName
        : '${content.sourceName} · $line';
    final chipStyle = TextButton.styleFrom(
      foregroundColor: theme.colorScheme.primary,
      backgroundColor: theme.colorScheme.primary.withValues(alpha: 0.1),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 32),
      visualDensity: const VisualDensity(vertical: -1),
      textStyle: theme.textTheme.labelMedium,
    );
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final airDate = content.bgmDetailData?['date'] as String?;
    final postId = content.validPostId;
    final avatar = content.data['uqq'] as String?;
    final time = formatDate(
      airDate == null || airDate.isEmpty
          ? content.data['time'] as String? ?? ''
          : airDate,
    );
    final mutedStyle = theme.textTheme.bodySmall?.copyWith(
      color: mutedColor,
      fontWeight: FontWeight.w600,
    );
    final metadataButtonStyle = TextButton.styleFrom(
      foregroundColor: mutedColor,
      textStyle: mutedStyle,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      minimumSize: const Size(0, 32),
      visualDensity: const VisualDensity(vertical: -1),
    );
    Widget metadataItem(
      IconData icon,
      String label, {
      String? semanticsLabel,
    }) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Icon(icon, size: 14, color: mutedColor),
        Flexible(
          child: Text(label, style: mutedStyle, semanticsLabel: semanticsLabel),
        ),
      ],
    );

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 4),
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              BgmFollowPill(
                title: content.title,
                content: content,
                onFollowPressed: onFollowPressed,
              ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        if (time.isNotEmpty)
                          Flexible(
                            child: metadataItem(
                              Icons.access_time_rounded,
                              time,
                            ),
                          ),
                        ListenableBuilder(
                          listenable: danmakuController,
                          builder: (context, _) => TextButton(
                            style: metadataButtonStyle,
                            onPressed: onShowDanmaku,
                            child: metadataItem(
                              Icons.subtitles_outlined,
                              danmakuController.loading
                                  ? '…'
                                  : '${danmakuController.items.length}',
                              semanticsLabel:
                                  '弹幕管理，${danmakuController.loadStatus}',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (avatar != null && avatar.isNotEmpty)
                      ClipOval(
                        child: CachedNetworkImage(
                          memCacheWidth: 80,
                          imageUrl: getAvatar(avatar: avatar),
                          width: 18,
                          height: 18,
                        ),
                      ),
                    if (postId != null) Text('gv$postId', style: mutedStyle),
                  ],
                ),
              ),
              TextButton.icon(
                style: metadataButtonStyle,
                onPressed: onShowDetail,
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.chevron_right_rounded, size: 14),
                label: const Text('简介'),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              spacing: 6,
              children: [
                TextButton.icon(
                  style: chipStyle,
                  onPressed: onSourceTap,
                  icon: const Icon(Icons.sensors_rounded, size: 14),
                  label: Text(sourceLabel),
                ),
                for (final tag in content.tags)
                  TextButton(
                    style: chipStyle,
                    onPressed: () =>
                        NavigationService.push<void>(context, TagPage(tag, 0)),
                    child: Text('#$tag'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
