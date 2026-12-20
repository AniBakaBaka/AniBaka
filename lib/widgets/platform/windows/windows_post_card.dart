import 'package:baka/widgets/anime/post_card.dart';
import 'package:flutter/material.dart';

class WindowsCard extends StatelessWidget {
  final String title, subtitle;
  final String tagText;
  final String? scoreText;
  final Object heroTag;
  final Widget image;

  const WindowsCard({
    required this.title,
    required this.subtitle,
    required this.tagText,
    required this.scoreText,
    required this.heroTag,
    required this.image,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 2 / 3,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Hero(tag: heroTag, child: image),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        height: 1.2,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (scoreText != null)
              Positioned(
                right: 6,
                top: 6,
                child: PosterBadge(
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.9),
                  borderRadius: 4,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2.5,
                  ),
                  fontSize: 10.5,
                  child: Text(scoreText!),
                ),
              ),
            if (tagText.isNotEmpty)
              Positioned(
                left: 6,
                top: 6,
                child: PosterBadge(
                  backgroundColor: Colors.black54,
                  borderRadius: 4,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2.5,
                  ),
                  fontSize: 10.5,
                  child: Text(tagText),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
