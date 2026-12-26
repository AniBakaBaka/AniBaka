import 'dart:math' as math;

import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/home/miniapp_page.dart';
import 'package:baka/pages/home/home_controller.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/common/refresh.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/home/rank_section.dart';
import 'package:baka/widgets/home/swiper_banner.dart';
import 'package:baka/widgets/search/tag_filter_sheet.dart';
import 'package:baka/widgets/platform/tv/tv_home_page.dart';
import 'package:baka/widgets/platform/windows/windows_home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/svg.dart';

/// Computes responsive banner metrics so wide/landscape screens never let the
/// home carousel expand to obscure the content below.
({double horizontalPadding, double height, BorderRadius radius})
computeHomeBannerLayout(Size screenSize, {required bool isTablet}) {
  final isWide = isTablet || screenSize.width > screenSize.height;
  final horizontalPadding = isWide ? screenSize.width * 0.15 : 20.0;
  final radius = BorderRadius.circular(isWide ? 20 : 24);
  final aspectRatio = isWide ? 24 / 9 : 16 / 9.5;
  final bannerWidth = (screenSize.width - horizontalPadding * 2).clamp(
    0.0,
    double.infinity,
  );
  final naturalHeight = bannerWidth / aspectRatio;
  final height = isWide
      ? math.min(naturalHeight, (screenSize.height * 0.36).clamp(160.0, 320.0))
      : naturalHeight;
  return (horizontalPadding: horizontalPadding, height: height, radius: radius);
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _svc = HomeController();

  final GlobalKey _rankSectionKey = GlobalKey();
  final GlobalKey _tagSectionKey = GlobalKey();
  @override
  void initState() {
    super.initState();
    _svc.refresh(force: false);
  }

  @override
  void dispose() {
    _svc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Instances.isTV) {
      return TvHomePage(svc: _svc);
    }
    if (Instances.isDesktopPlatform) {
      return WindowsHomePage(svc: _svc, onRefresh: _svc.refresh);
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        extendBodyBehindAppBar: true,
        body: RefreshWrapper(
          onLoadMore: _svc.loadMore,
          onRefresh: _svc.refresh,
          loadMoreResetListenable: _svc.filter,
          showInitialIndicator: false,
          child: CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              _buildAppBar(),
              _buildBanner(),
              _buildRankSection(),
              _buildTagRow(),
              _buildFeedGrid(),
              const SliverToBoxAdapter(child: SizedBox(height: 32)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppBar() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final appState = AppScope.of(context).appState;
    final content = Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xF21B1B1F)
            : Colors.white.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(100),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.18)
              : Colors.black.withValues(alpha: 0.08),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ValueListenableBuilder<bool>(
        valueListenable: appState.showInnerWorldButtonListenable,
        builder: (context, showInnerWorld, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildNavTabBar(),
            const SizedBox(width: 12),
            if (showInnerWorld) ...[
              _buildIconButton(
                'assets/li-font.svg',
                () => NavigationService.push<void>(
                  context,
                  const WebViewPage(url: 'https://www.bgm.tv', title: '里世界'),
                ),
              ),
              const SizedBox(width: 8),
            ],
            _buildIconButton(
              'assets/Search.svg',
              () => NavigationService.toSearch(context),
              iconSize: 22,
            ),
            const SizedBox(width: 12),
            _buildUserAvatar(),
          ],
        ),
      ),
    );

    return SliverAppBar(
      pinned: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      toolbarHeight: 64,
      centerTitle: true,
      title: RepaintBoundary(child: content),
    );
  }

  Widget _buildNavTabBar() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      width: ScreenUtils(context).isTablet ? 240.0 : 160.0,
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.black.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(100),
      ),
      child: TabBar(
        tabAlignment: TabAlignment.fill,
        padding: EdgeInsets.zero,
        indicatorPadding: EdgeInsets.zero,
        indicatorSize: TabBarIndicatorSize.tab,
        labelPadding: EdgeInsets.zero,
        isScrollable: false,
        dividerColor: Colors.transparent,
        labelColor: Colors.white,
        unselectedLabelColor: isDark
            ? Colors.white.withValues(alpha: 0.85)
            : Colors.black.withValues(alpha: 0.75),
        overlayColor: WidgetStateProperty.all(Colors.transparent),
        labelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w900,
          letterSpacing: 1.2,
        ),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
        ),
        indicator: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              theme.colorScheme.primary,
              theme.colorScheme.primary.withValues(alpha: 0.85),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(100),
        ),
        onTap: (index) {
          HapticFeedback.lightImpact();
          final target =
              (index == 0 ? _rankSectionKey : _tagSectionKey).currentContext;
          if (target != null) {
            Scrollable.ensureVisible(
              target,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 600),
              curve: Curves.easeOutQuart,
            );
          }
        },
        tabs: const [
          Tab(height: 36, child: Center(child: Text('排行'))),
          Tab(height: 36, child: Center(child: Text('分类'))),
        ],
      ),
    );
  }

  Widget _buildIconButton(
    String assetName,
    VoidCallback onTap, {
    double iconSize = 20,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(100),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.black.withValues(alpha: 0.07),
          shape: BoxShape.circle,
        ),
        child: SvgPicture.asset(
          assetName,
          height: iconSize,
          width: iconSize,
          colorFilter: ColorFilter.mode(
            isDark ? Colors.white : Colors.black87,
            BlendMode.srcIn,
          ),
        ),
      ),
    );
  }

  Widget _buildUserAvatar() {
    final session = AppScope.of(context).account;
    return ValueListenableBuilder(
      valueListenable: session.user,
      builder: (context, user, _) {
        final avatar = user.qq;
        final isLoggedIn = user.isLoggedIn;
        final theme = Theme.of(context);

        return InkWell(
          onLongPress: isLoggedIn ? _confirmLogout : null,
          onTap: () {
            HapticFeedback.selectionClick();
            if (!isLoggedIn) NavigationService.toLogin(context);
          },
          borderRadius: BorderRadius.circular(100),
          child: UserAvatar(
            account: avatar,
            size: 32,
            memCacheWidth: 80,
            backgroundColor: Colors.grey[800],
            borderPadding: const EdgeInsets.all(2),
            border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: 0.5),
              width: 1.5,
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmLogout() async {
    HapticFeedback.mediumImpact();
    final confirmed = await showLogoutConfirmDialog(context);
    if (confirmed && mounted) AppScope.of(context).account.logout();
  }

  Widget _buildBanner() {
    return ListenableBuilder(
      listenable: Listenable.merge([_svc.swipers, contentFilter]),
      builder: (context, _) {
        final swipers = contentFilter.visibleItems(_svc.swipers.value);
        if (swipers.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        final layout = computeHomeBannerLayout(
          MediaQuery.sizeOf(context),
          isTablet: ScreenUtils(context).isTablet,
        );

        return SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: layout.horizontalPadding,
              vertical: 8,
            ),
            child: RepaintBoundary(
              child: TransitionOriginClip(
                borderRadius: layout.radius,
                child: SizedBox(
                  height: layout.height,
                  child: SwiperBanner(swiperData: swipers),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRankSection() {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
        child: RepaintBoundary(
          key: _rankSectionKey,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              _svc.rankIndex,
              _svc.ranks,
              contentFilter,
            ]),
            builder: (context, _) {
              final index = _svc.rankIndex.value;
              final items = _svc.ranks.value[index];
              return RankSection(
                items: items == null ? null : contentFilter.visibleItems(items),
                selectedIndex: index,
                onTypeChanged: _svc.selectRank,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTagRow() {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
        child: ValueListenableBuilder<AnimeFilter>(
          valueListenable: _svc.filter,
          builder: (context, selected, _) {
            final theme = Theme.of(context);
            return Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    key: _tagSectionKey,
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final filter in _svc.displayFilters)
                          Padding(
                            padding: const EdgeInsets.only(right: 14),
                            child: GestureDetector(
                              onTap: () {
                                HapticFeedback.lightImpact();
                                _svc.selectFilter(filter);
                              },
                              behavior: HitTestBehavior.opaque,
                              child: AnimatedDefaultTextStyle(
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                                style: TextStyle(
                                  fontSize: filter == selected ? 17 : 15,
                                  fontWeight: filter == selected
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: filter == selected
                                      ? theme.colorScheme.primary
                                      : theme.textTheme.bodyMedium?.color
                                            ?.withValues(alpha: 0.5),
                                  letterSpacing: 0.4,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4,
                                  ),
                                  child: Text(filter.label),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () async {
                    HapticFeedback.lightImpact();
                    final next = await TagFilterSheet.show(context, selected);
                    if (next != null) await _svc.selectFilter(next);
                  },
                  icon: const Icon(Icons.keyboard_arrow_down),
                  color: theme.colorScheme.primary,
                  iconSize: 22,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  splashRadius: 20,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildFeedGrid() {
    return ValueListenableBuilder<HomeItems>(
      valueListenable: _svc.feed,
      builder: (context, items, _) {
        final width = MediaQuery.sizeOf(context).width;
        final columns = width > 1200
            ? 7
            : width > 900
            ? 5
            : 3;
        final itemWidth = (width - 40 - (columns - 1) * 12) / columns;
        final titleHeight =
            (MediaQuery.textScalerOf(context).scale(13) * 1.3).ceilToDouble() +
            4.0;

        return SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: itemWidth * 1.5 + 8 + titleHeight,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, index) {
                final item = items[index];
                return PostCard(
                  item,
                  key: ValueKey('feed_${item['bgmId'] ?? item['id'] ?? index}'),
                  useCoverHero: false,
                );
              },
              childCount: items.length,
              addAutomaticKeepAlives: false,
            ),
          ),
        );
      },
    );
  }
}
