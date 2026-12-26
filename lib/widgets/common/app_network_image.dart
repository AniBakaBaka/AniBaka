import 'package:baka/utils/reg_utils.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// 统一的网络图片组件。
///
/// 无淡入动画且不保留旧图时，直接使用原生 [Image] + [ResizeImage] +
/// [CachedNetworkImageProvider]，保留快速滚动延迟解码与零动画开销；
/// 需要平滑过渡（如背景图切换）时使用 [CachedNetworkImage]。
class AppNetworkImage extends StatelessWidget {
  final String imageUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Alignment alignment;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final ResizeImagePolicy resizePolicy;
  final FilterQuality filterQuality;
  final BorderRadiusGeometry? borderRadius;
  final Duration? fadeInDuration;
  final Duration fadeOutDuration;
  final bool useOldImageOnUrlChange;
  final Widget? placeholder;
  final Widget? errorWidget;

  const AppNetworkImage({
    required this.imageUrl,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.memCacheWidth,
    this.memCacheHeight,
    this.resizePolicy = ResizeImagePolicy.exact,
    this.filterQuality = FilterQuality.low,
    this.borderRadius,
    this.fadeInDuration,
    this.fadeOutDuration = Duration.zero,
    this.useOldImageOnUrlChange = false,
    this.placeholder,
    this.errorWidget,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    Widget buildDefaultPlaceholder() => SizedBox(
      width: width,
      height: height,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
    );

    Widget buildDefaultError() {
      final theme = Theme.of(context);
      return SizedBox(
        width: width,
        height: height,
        child: ColoredBox(
          color: theme.cardColor.withValues(alpha: 0.5),
          child: Center(
            child: Icon(
              Icons.broken_image_outlined,
              color: theme.disabledColor,
              size: 24,
            ),
          ),
        ),
      );
    }

    Widget child;
    if (imageUrl.isEmpty) {
      child = errorWidget ?? buildDefaultError();
    } else if (useOldImageOnUrlChange ||
        (fadeInDuration != null && fadeInDuration! > Duration.zero)) {
      child = CachedNetworkImage(
        imageUrl: imageUrl,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        memCacheWidth: memCacheWidth,
        memCacheHeight: memCacheHeight,
        filterQuality: filterQuality,
        useOldImageOnUrlChange: useOldImageOnUrlChange,
        fadeInDuration: fadeInDuration ?? Duration.zero,
        fadeOutDuration: fadeOutDuration,
        placeholder: (_, _) => placeholder ?? buildDefaultPlaceholder(),
        errorWidget: (_, _, _) => errorWidget ?? buildDefaultError(),
      );
    } else {
      final baseProvider = CachedNetworkImageProvider(imageUrl);
      final provider = resizePolicy == ResizeImagePolicy.exact
          ? ResizeImage.resizeIfNeeded(
              memCacheWidth,
              memCacheHeight,
              baseProvider,
            )
          : ResizeImage(
              baseProvider,
              width: memCacheWidth,
              height: memCacheHeight,
              policy: resizePolicy,
            );
      child = Image(
        image: provider,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        gaplessPlayback: true,
        filterQuality: filterQuality,
        frameBuilder: (_, frameChild, frame, wasSynchronouslyLoaded) =>
            wasSynchronouslyLoaded || frame != null
            ? frameChild
            : (placeholder ?? buildDefaultPlaceholder()),
        errorBuilder: (_, _, _) => errorWidget ?? buildDefaultError(),
      );
    }

    return borderRadius != null
        ? ClipRRect(borderRadius: borderRadius!, child: child)
        : child;
  }
}

/// 统一的用户圆形头像组件（支持直链 [url] 或账号/QQ [account] 自动解析）。
class UserAvatar extends StatelessWidget {
  final String? url;
  final String? account;
  final double size;
  final Color? backgroundColor;
  final Color? iconColor;
  final IconData fallbackIcon;
  final double? iconSize;
  final Widget? fallbackChild;
  final BoxBorder? border;
  final EdgeInsetsGeometry? borderPadding;
  final List<BoxShadow>? boxShadow;
  final int? memCacheWidth;
  final Duration? fadeInDuration;

  const UserAvatar({
    required this.size,
    this.url,
    this.account,
    this.backgroundColor,
    this.iconColor,
    this.fallbackIcon = Icons.person_outline_rounded,
    this.iconSize,
    this.fallbackChild,
    this.border,
    this.borderPadding,
    this.boxShadow,
    this.memCacheWidth,
    this.fadeInDuration,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final pixels =
        memCacheWidth ?? (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    final resolvedUrl = (url != null && url!.isNotEmpty)
        ? url!
        : account != null
        ? getAvatar(avatar: account!, size: pixels <= 40 ? 40 : 100)
        : '';
    final colors = Theme.of(context).colorScheme;
    final bgColor = backgroundColor ?? colors.primary.withValues(alpha: 0.12);
    final fallback = Container(
      width: size,
      height: size,
      color: bgColor,
      alignment: Alignment.center,
      child:
          fallbackChild ??
          Icon(
            fallbackIcon,
            size: iconSize ?? size * 0.55,
            color: iconColor ?? colors.primary,
          ),
    );
    final avatar = ClipOval(
      child: resolvedUrl.isEmpty
          ? fallback
          : AppNetworkImage(
              imageUrl: resolvedUrl,
              width: size,
              height: size,
              memCacheWidth: pixels,
              fadeInDuration: fadeInDuration,
              placeholder: fallback,
              errorWidget: fallback,
            ),
    );
    if (border == null && borderPadding == null && boxShadow == null) {
      return avatar;
    }
    return Container(
      padding: borderPadding,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: border,
        boxShadow: boxShadow,
      ),
      child: avatar,
    );
  }
}

/// 统一的番剧标题 / 透明 Logo 组件（Logo 加载失败或为空时回退至标题文本）。
class AnimeTitleLogo extends StatelessWidget {
  final String title;
  final String logoUrl;
  final TextStyle textStyle;
  final int maxLines;
  final double? logoHeight;
  final BoxConstraints? logoConstraints;
  final Alignment logoAlignment;
  final TextAlign textAlign;
  final int? memCacheHeight;

  const AnimeTitleLogo({
    required this.title,
    required this.logoUrl,
    required this.textStyle,
    this.maxLines = 2,
    this.logoHeight,
    this.logoConstraints,
    this.logoAlignment = Alignment.centerLeft,
    this.textAlign = TextAlign.start,
    this.memCacheHeight,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Text(
      title,
      style: textStyle,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: textAlign,
      textHeightBehavior: logoAlignment.y < 0
          ? const TextHeightBehavior(applyHeightToFirstAscent: false)
          : null,
    );
    if (logoUrl.isEmpty) return fallback;
    final cacheHeight =
        memCacheHeight ??
        (logoHeight != null
            ? (logoHeight! * MediaQuery.devicePixelRatioOf(context)).ceil()
            : 170);
    return Container(
      height: logoHeight,
      constraints: logoConstraints,
      alignment: logoAlignment,
      child: AppNetworkImage(
        key: ValueKey(logoUrl),
        imageUrl: logoUrl,
        memCacheHeight: cacheHeight,
        fit: BoxFit.contain,
        alignment: logoAlignment,
        placeholder: const SizedBox.shrink(),
        errorWidget: fallback,
      ),
    );
  }
}
