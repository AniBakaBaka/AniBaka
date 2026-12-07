import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class TvAnimeTitle extends StatelessWidget {
  const TvAnimeTitle(this.title, this.logoUrl, {this.fontSize = 40, super.key});

  final String title, logoUrl;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.tvTextColor,
        fontSize: fontSize,
        fontWeight: FontWeight.w900,
        letterSpacing: -0.5,
        height: 1.1,
      ),
    );
    if (logoUrl.isEmpty) return text;
    return SizedBox(
      height: 85,
      child: CachedNetworkImage(
        imageUrl: logoUrl,
        memCacheHeight: (85 * MediaQuery.devicePixelRatioOf(context)).ceil(),
        alignment: Alignment.centerLeft,
        fit: BoxFit.contain,
        errorWidget: (_, _, _) => text,
      ),
    );
  }
}

class TvRatingStars extends StatelessWidget {
  const TvRatingStars(this.score, {this.size = 18, super.key});

  final double score, size;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var value = 2; value <= 10; value += 2)
        Icon(
          score >= value
              ? Icons.star_rounded
              : score >= value - 1
              ? Icons.star_half_rounded
              : Icons.star_outline_rounded,
          size: size,
          color: const Color(0xFFFFB300),
        ),
    ],
  );
}
