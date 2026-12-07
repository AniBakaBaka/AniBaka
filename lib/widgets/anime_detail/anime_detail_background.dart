import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class AnimeDetailBackground extends StatelessWidget {
  const AnimeDetailBackground({
    required this.url,
    required this.cacheWidth,
    super.key,
  });

  final String url;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return const SizedBox.shrink();

    final surface = Theme.of(context).scaffoldBackgroundColor;
    return RepaintBoundary(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              surface.withValues(alpha: 0.2),
              surface.withValues(alpha: 0.8),
              surface,
            ],
          ),
        ),
        child: Image(
          image: ResizeImage.resizeIfNeeded(
            cacheWidth,
            null,
            CachedNetworkImageProvider(url),
          ),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}
