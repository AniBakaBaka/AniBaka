import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';

class TvAnimeTitle extends StatelessWidget {
  const TvAnimeTitle(
    this.title,
    this.logoUrl, {
    this.fontSize = 40,
    this.logoHeight = 85,
    super.key,
  });

  final String title, logoUrl;
  final double fontSize;
  final double logoHeight;

  @override
  Widget build(BuildContext context) => AnimeTitleLogo(
    title: title,
    logoUrl: logoUrl,
    maxLines: 1,
    logoHeight: logoHeight,
    textStyle: TextStyle(
      color: context.tvTextColor,
      fontSize: fontSize,
      fontWeight: FontWeight.w900,
      letterSpacing: -0.5,
      height: 1.1,
      shadows: [
        Shadow(
          color: context.tvBgColor.withValues(alpha: 0.5),
          blurRadius: 12,
          offset: const Offset(0, 2),
        ),
      ],
    ),
  );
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
