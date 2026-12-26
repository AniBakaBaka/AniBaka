import 'package:flutter/material.dart';

import 'package:baka/features/watch_party/watch_party_models.dart';
import 'package:baka/widgets/common/app_network_image.dart';

class PartyMediaCard extends StatelessWidget {
  const PartyMediaCard({
    required this.media,
    required this.caption,
    this.coverUrl,
    this.statusIcon,
  });
  final WatchPartyMedia? media;
  final String caption;
  final String? coverUrl;
  final IconData? statusIcon;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final data = media;
    final episode = data == null
        ? ''
        : data.episodeTitle.isNotEmpty
        ? data.episodeTitle
        : '第 ${data.episodeIndex + 1} 集';
    final cover = Container(
      width: 64,
      height: 52,
      alignment: Alignment.center,
      color: colors.primaryContainer,
      child: Icon(Icons.movie_rounded, color: colors.onPrimaryContainer),
    );
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            if (MediaQuery.sizeOf(context).width >= 360) ...[
              AppNetworkImage(
                imageUrl: coverUrl ?? '',
                width: 64,
                height: 52,
                borderRadius: BorderRadius.circular(16),
                memCacheWidth: (64 * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                placeholder: cover,
                errorWidget: cover,
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    data == null ? '还没有播放视频' : '${data.title} · $episode',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (statusIcon != null) ...[
                        Icon(statusIcon, size: 16, color: colors.primary),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          caption,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PartyAvatar extends StatelessWidget {
  const PartyAvatar({required this.name, this.imageUrl, this.radius = 20});
  final String name;
  final String? imageUrl;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    return UserAvatar(
      url: imageUrl,
      size: radius * 2,
      backgroundColor: colors.secondaryContainer,
      fallbackChild: Text(
        trimmed.isEmpty ? '?' : trimmed.characters.first,
        style: TextStyle(
          fontSize: radius,
          fontWeight: FontWeight.w500,
          color: colors.onSecondaryContainer,
        ),
      ),
    );
  }
}

class PartyNotice extends StatelessWidget {
  const PartyNotice({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(message, style: TextStyle(color: colors.onErrorContainer)),
      ),
    );
  }
}

String partyErrorText(Object error) =>
    error is StateError ? error.message : error.toString();
