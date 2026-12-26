import 'dart:collection';

import 'package:baka/app/page_routes.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// 根据番剧背景图动态生成详情页局部「轻氛围」主题。
///
/// 复用 `CachedNetworkImageProvider` 缓存并将解码宽度限制在 64px，
/// 辅以内存 LRU 缓存，兼顾视觉沉浸感与低内存/CPU 开销。
class DetailDynamicTheme extends StatefulWidget {
  const DetailDynamicTheme({
    required this.imageUrl,
    required this.child,
    this.imageProvider,
    super.key,
  });

  final String imageUrl;
  final Widget child;

  /// 测试用自定义图片源；为空时自动从 [imageUrl] 生成 64px 缩略图。
  @visibleForTesting
  final ImageProvider? imageProvider;

  static const int _maxCacheEntries = 48;
  static final LinkedHashMap<(String, Brightness), ColorScheme> _cache =
      LinkedHashMap();
  static final Map<(String, Brightness), Future<ColorScheme?>> _inFlight = {};

  @visibleForTesting
  static void clearCache() {
    _cache.clear();
    _inFlight.clear();
  }

  static ColorScheme? _peekCache((String, Brightness) key) {
    final hit = _cache.remove(key);
    if (hit != null) _cache[key] = hit;
    return hit;
  }

  static void _storeCache((String, Brightness) key, ColorScheme scheme) {
    _cache.remove(key);
    _cache[key] = scheme;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 将提取到的动态配色以「轻氛围」方式融合到基础主题中：
  /// 强调色跟随画面主色，背景遮罩与卡片表面仅带轻微色调倾向，保持字体与对比度稳定。
  @visibleForTesting
  static ThemeData mergeTheme(ThemeData base, ColorScheme derived) {
    final isDark = base.brightness == Brightness.dark;
    final colors = base.colorScheme;
    final mergedScheme = colors.copyWith(
      primary: derived.primary,
      onPrimary: derived.onPrimary,
      primaryContainer: derived.primaryContainer,
      onPrimaryContainer: derived.onPrimaryContainer,
      primaryFixed: derived.primaryFixed,
      primaryFixedDim: derived.primaryFixedDim,
      onPrimaryFixed: derived.onPrimaryFixed,
      onPrimaryFixedVariant: derived.onPrimaryFixedVariant,
      inversePrimary: derived.inversePrimary,
      secondary: derived.secondary,
      onSecondary: derived.onSecondary,
      secondaryContainer: derived.secondaryContainer,
      onSecondaryContainer: derived.onSecondaryContainer,
      tertiary: derived.tertiary,
      onTertiary: derived.onTertiary,
      tertiaryContainer: derived.tertiaryContainer,
      onTertiaryContainer: derived.onTertiaryContainer,
      surfaceTint: derived.primary,
      surface: Color.lerp(
        colors.surface,
        isDark ? derived.surfaceContainer : derived.surfaceContainerLow,
        isDark ? .55 : .50,
      )!,
    );
    final scaffoldBackground = Color.lerp(
      base.scaffoldBackgroundColor,
      derived.surface,
      isDark ? .65 : .55,
    )!;
    return base.copyWith(
      colorScheme: mergedScheme,
      scaffoldBackgroundColor: scaffoldBackground,
    );
  }

  @override
  State<DetailDynamicTheme> createState() => _DetailDynamicThemeState();
}

class _DetailDynamicThemeState extends State<DetailDynamicTheme> {
  ColorScheme? _derived;
  (String, Brightness)? _activeKey;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(Theme.of(context).brightness);
  }

  @override
  void didUpdateWidget(covariant DetailDynamicTheme oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.imageProvider != widget.imageProvider) {
      if (oldWidget.imageProvider != widget.imageProvider) _activeKey = null;
      _sync(Theme.of(context).brightness);
    }
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  void _sync(Brightness brightness) {
    final url = widget.imageUrl.trim();
    if (url.isEmpty && widget.imageProvider == null) {
      _activeKey = null;
      _generation++;
      if (_derived != null) _derived = null;
      return;
    }
    final key = (url, brightness);
    if (_activeKey == key) return;
    final cached = DetailDynamicTheme._peekCache(key);
    // 命中的配色可直接用于首帧，首次解码和取色等页面入场后再做。
    if (cached == null && ContainerPageTransitionsBuilder.isEntering(context)) {
      return;
    }
    _activeKey = key;
    if (cached != null) {
      _generation++;
      _derived = cached;
      return;
    }

    final generation = ++_generation;
    final provider =
        widget.imageProvider ??
        ResizeImage(CachedNetworkImageProvider(url), width: 64);
    final future = DetailDynamicTheme._inFlight[key] ??= _extract(
      key,
      provider,
      brightness,
    );
    future.then((scheme) {
      if (!mounted || generation != _generation || scheme == null) return;
      setState(() => _derived = scheme);
    });
  }

  static Future<ColorScheme?> _extract(
    (String, Brightness) key,
    ImageProvider provider,
    Brightness brightness,
  ) async {
    try {
      final scheme = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: brightness,
      );
      DetailDynamicTheme._storeCache(key, scheme);
      return scheme;
    } catch (_) {
      return null;
    } finally {
      DetailDynamicTheme._inFlight.remove(key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final derived = _derived;
    final data = derived != null && derived.brightness == base.brightness
        ? DetailDynamicTheme.mergeTheme(base, derived)
        : base;
    // Avoid re-theming the entire mobile detail tree on every tick just
    // after opening it. The backdrop already fades in independently.
    if (ContainerPageTransitionsBuilder.wrapsPage(context)) {
      return Theme(data: data, child: widget.child);
    }
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedTheme(
      data: data,
      duration: reduce ? Duration.zero : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      child: widget.child,
    );
  }
}
