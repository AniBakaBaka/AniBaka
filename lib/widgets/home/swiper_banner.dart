import 'dart:async';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';

import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';

/// 首页横幅的隐藏偏好。隐藏 14 天后自动恢复，移动端与桌面端共用。
abstract final class BannerVisibility {
  static const _hiddenUntilKey = 'swiper_hidden_until';

  static DateTime? get _hiddenUntil =>
      DateTime.tryParse(Instances.sp.getString(_hiddenUntilKey) ?? '');

  static bool get isHidden {
    final hiddenUntil = _hiddenUntil;
    if (hiddenUntil == null) return false;
    if (hiddenUntil.isAfter(DateTime.now())) {
      return true;
    }
    Instances.sp.remove(_hiddenUntilKey);
    return false;
  }

  static void setHidden(bool hidden) {
    if (!hidden) {
      Instances.sp.remove(_hiddenUntilKey);
      return;
    }
    Instances.sp.setString(
      _hiddenUntilKey,
      DateTime.now().add(const Duration(days: 14)).toIso8601String(),
    );
  }

  /// 询问是否切换横幅的显示状态，用户确认时返回 true。
  static Future<bool> confirmToggle(
    BuildContext context, {
    required bool hidden,
  }) {
    HapticFeedback.mediumImpact();
    final remainingDays = _hiddenUntil?.difference(DateTime.now()).inDays ?? 0;
    return showAppConfirmDialog(
      context,
      title: 'Banner 设置',
      content: hidden ? '已隐藏，还剩 ${remainingDays + 1} 天。' : '隐藏此横幅 14 天以专注于内容？',
      confirmText: hidden ? '显示横幅' : '隐藏横幅',
      cancelText: '取消',
    );
  }
}

/// 首页控制器提供的 Bangumi 条目，移动端与桌面端共用。
void openBannerItem(BuildContext context, Map data) {
  HapticFeedback.lightImpact();
  NavigationService.toDetail(context, data);
}

class HomeBannerImage extends StatefulWidget {
  HomeBannerImage({
    required this.item,
    required this.cacheWidth,
    this.alignment = Alignment.center,
  }) : super(key: ValueKey((item['bgmId'] ?? item, item['backdropUrl'])));

  final Map item;
  final int cacheWidth;
  final Alignment alignment;

  @override
  State<HomeBannerImage> createState() => _HomeBannerImageState();
}

class _HomeBannerImageState extends State<HomeBannerImage> {
  late final _backdrop =
      widget.item['backdropUrl'] == null && widget.item['bgmId'] is int
      ? AniBakaApi.getAnimeDetail(
          widget.item['bgmId'] as int,
        ).then(AnimeDetailViewData.pickTmdbBackdrop)
      : null;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _backdrop,
    builder: (_, snapshot) {
      final url =
          snapshot.data ??
          widget.item['backdropUrl'] as String? ??
          widget.item['bannerImageUrl'] as String? ??
          resolveCoverImage(widget.item);
      return url == null
          ? const SizedBox.expand()
          : buildNetworkImage(
              url,
              double.infinity,
              double.infinity,
              cacheWidth: widget.cacheWidth,
              alignment: widget.alignment,
            );
    },
  );
}

/// 移动端与桌面端首页横幅共用的自动轮播、可见性检测与隐藏偏好逻辑。
mixin HomeBannerMixin<T extends StatefulWidget> on State<T> {
  Timer? _autoplayTimer;
  bool bannerHidden = BannerVisibility.isHidden;

  int get bannerItemCount;
  Duration get bannerInterval;
  bool get bannerAutoplayPaused => false;

  void onBannerAutoAdvance();
  void onBannerVisibilityChanged(bool hidden) {}

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncBannerAutoplay();
  }

  @override
  void dispose() {
    _autoplayTimer?.cancel();
    super.dispose();
  }

  void syncBannerAutoplay() {
    if (!TickerMode.valuesOf(context).enabled ||
        MediaQuery.disableAnimationsOf(context) ||
        bannerHidden ||
        bannerAutoplayPaused ||
        bannerItemCount < 2) {
      _autoplayTimer?.cancel();
      _autoplayTimer = null;
      return;
    }

    _autoplayTimer ??= Timer.periodic(bannerInterval, (_) {
      if (bannerAutoplayPaused) return;
      // 外层首页滚动或横幅离屏时，不再发起轮播布局和图片切换。
      // 只在定时器触发时读取现有状态，避免为每一帧增加滚动监听。
      final pageScroll = Scrollable.maybeOf(context, axis: Axis.vertical);
      if (pageScroll?.position.isScrollingNotifier.value ?? false) return;
      final sliver = context.findAncestorRenderObjectOfType<RenderSliver>();
      if (sliver?.geometry?.visible == false) return;
      onBannerAutoAdvance();
    });
  }

  void resetBannerAutoplay() {
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    syncBannerAutoplay();
  }

  Future<void> toggleBannerVisibility() async {
    final confirmed = await BannerVisibility.confirmToggle(
      context,
      hidden: bannerHidden,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      bannerHidden = !bannerHidden;
      onBannerVisibilityChanged(bannerHidden);
    });
    BannerVisibility.setHidden(bannerHidden);
    syncBannerAutoplay();
  }
}

class SwiperBanner extends StatefulWidget {
  final List<Map> swiperData;

  const SwiperBanner({required this.swiperData, super.key});

  @override
  State<SwiperBanner> createState() => _SwiperBannerState();
}

class _SwiperBannerState extends State<SwiperBanner> with HomeBannerMixin {
  CarouselController _carouselController = CarouselController();
  final ValueNotifier<int> _currentIndexNotifier = ValueNotifier<int>(0);
  bool _isInteracting = false;

  @override
  int get bannerItemCount => widget.swiperData.length;

  @override
  Duration get bannerInterval => const Duration(seconds: 6);

  @override
  bool get bannerAutoplayPaused =>
      _isInteracting ||
      !_carouselController.hasClients ||
      _carouselController.position.isScrollingNotifier.value;

  @override
  void onBannerAutoAdvance() {
    unawaited(
      _carouselController.animateToItem(
        (_currentIndexNotifier.value + 1) % widget.swiperData.length,
        duration: const Duration(milliseconds: 600),
        curve: Curves.fastOutSlowIn,
      ),
    );
  }

  @override
  void onBannerVisibilityChanged(bool hidden) {
    _resetCarousel(_currentIndexNotifier.value);
  }

  @override
  void didUpdateWidget(covariant SwiperBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.swiperData.length == widget.swiperData.length) return;

    final index = widget.swiperData.isEmpty
        ? 0
        : _currentIndexNotifier.value.clamp(0, widget.swiperData.length - 1);
    _resetCarousel(index);
    syncBannerAutoplay();
  }

  @override
  void dispose() {
    _carouselController.dispose();
    _currentIndexNotifier.dispose();
    super.dispose();
  }

  void _resetCarousel(int index) {
    _carouselController.dispose();
    _carouselController = CarouselController(initialItem: index);
    _currentIndexNotifier.value = index;
    _isInteracting = false;
  }

  @override
  Widget build(BuildContext context) {
    if (bannerHidden) {
      return InkWell(
        onTap: toggleBannerVisibility,
        onLongPress: toggleBannerVisibility,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Chip(
              backgroundColor: Colors.transparent,
              side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              avatar: Icon(
                Icons.visibility_off_outlined,
                size: 18,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              label: Text(
                '横幅已隐藏',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (widget.swiperData.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;
    return GestureDetector(
      onLongPress: toggleBannerVisibility,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Listener(
            onPointerDown: (_) => _isInteracting = true,
            onPointerUp: (_) => _isInteracting = false,
            onPointerCancel: (_) => _isInteracting = false,
            child: CarouselView.builder(
              key: ObjectKey(_carouselController),
              controller: _carouselController,
              itemExtent: double.infinity,
              itemSnapping: true,
              infinite: widget.swiperData.length > 1,
              itemCount: widget.swiperData.length,
              onIndexChanged: (index) {
                _currentIndexNotifier.value = index;
              },
              itemBuilder: (_, index) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  MobileRouteBinding.useClip(context);
                  openBannerItem(context, widget.swiperData[index]);
                },
                child: HomeBannerImage(
                  item: widget.swiperData[index],
                  cacheWidth: 1080,
                ),
              ),
            ),
          ),

          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 120,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.85),
                    ],
                  ),
                ),
              ),
            ),
          ),

          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: IgnorePointer(
              child: ValueListenableBuilder<int>(
                valueListenable: _currentIndexNotifier,
                builder: (context, currentIndex, child) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Text(
                          widget.swiperData[currentIndex]['title'] as String,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            height: 1.2,
                            fontWeight: FontWeight.w900,
                            fontStyle: FontStyle.italic,
                            letterSpacing: 0.5,
                            shadows: [
                              Shadow(
                                color: Colors.black87,
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 24),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(widget.swiperData.length, (
                          idx,
                        ) {
                          final isActive = idx == currentIndex;
                          return Container(
                            margin: const EdgeInsets.only(left: 4, bottom: 6),
                            height: 4,
                            width: isActive ? 18 : 6,
                            decoration: BoxDecoration(
                              color: isActive
                                  ? primaryColor
                                  : Colors.white.withValues(alpha: 0.4),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          );
                        }),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
