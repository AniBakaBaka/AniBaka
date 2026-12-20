import 'package:baka/app/navigation.dart';
import 'package:baka/widgets/common/refresh.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/widgets/platform/tv/tv_anime_header.dart';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/pages/home/home_controller.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_my_page.dart';
import 'package:baka/widgets/platform/tv/tv_search_page.dart';
import 'package:baka/widgets/platform/tv/tv_favorites_page.dart';
import 'package:baka/widgets/platform/tv/tv_settings_page.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';

typedef _FocusedHero = ({Map item, AnimeDetailViewData? detail});

String _resolveBackdropUrl(Map item, AnimeDetailViewData? detail) {
  final candidates = [
    if (detail != null && detail.backdrops.isNotEmpty) detail.backdrops.first,
    item['backdropUrl']?.toString(),
    detail?.coverUrl,
    resolveCoverImage(item),
  ];
  for (final url in candidates) {
    if (url != null && url.isNotEmpty) return url;
  }
  return '';
}

class TvHomePage extends StatefulWidget {
  const TvHomePage({required this.svc, super.key});

  final HomeController svc;

  @override
  State<TvHomePage> createState() => _TvHomePageState();
}

class _TvHomePageState extends State<TvHomePage> {
  _TvSection _selectedSection = _TvSection.home;
  final _focusedIndex = ValueNotifier(0);
  final _focusedHero = ValueNotifier<_FocusedHero?>(null);
  int _detailRequestId = 0;

  @override
  void initState() {
    super.initState();
    widget.svc.feed.addListener(_syncFocusedHero);
    _focusedIndex.addListener(_syncFocusedHero);
    _syncFocusedHero();
  }

  @override
  void didUpdateWidget(covariant TvHomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.svc != widget.svc) {
      oldWidget.svc.feed.removeListener(_syncFocusedHero);
      widget.svc.feed.addListener(_syncFocusedHero);
      _syncFocusedHero();
    }
  }

  @override
  void dispose() {
    ++_detailRequestId;
    widget.svc.feed.removeListener(_syncFocusedHero);
    _focusedIndex.removeListener(_syncFocusedHero);
    _focusedIndex.dispose();
    _focusedHero.dispose();
    super.dispose();
  }

  void _syncFocusedHero() {
    final items = widget.svc.feed.value;
    if (items.isEmpty) {
      ++_detailRequestId;
      _focusedHero.value = null;
      return;
    }
    final index = _focusedIndex.value;
    final item = items[index < items.length ? index : 0];
    final current = _focusedHero.value;
    if (current != null && identical(current.item, item)) return;

    final requestId = ++_detailRequestId;
    final subjectId = toInt(item['bgmId']);
    final cachedAnibaka = subjectId != null && subjectId > 0
        ? AniBakaApi.peekAnimeDetail(subjectId)
        : null;
    final initialDetail = cachedAnibaka == null || subjectId == null
        ? null
        : AnimeDetailViewData.from(
            source: item,
            bgmInfo: BgmInfo.fromData(item),
            bgm: peekBgmSubject(subjectId),
            anibaka: cachedAnibaka,
          );
    _focusedHero.value = (item: item, detail: initialDetail);

    if (subjectId == null || subjectId <= 0 || cachedAnibaka != null) return;
    _fetchFocusedDetail(item, subjectId, requestId);
  }

  Future<void> _fetchFocusedDetail(
    Map item,
    int subjectId,
    int requestId,
  ) async {
    try {
      final data = await AniBakaApi.getAnimeDetail(subjectId);
      if (!mounted || requestId != _detailRequestId) return;
      final bgm = peekBgmSubject(subjectId);
      if (data == null && bgm == null) return;
      _focusedHero.value = (
        item: item,
        detail: AnimeDetailViewData.from(
          source: item,
          bgmInfo: BgmInfo.fromData(item),
          bgm: bgm,
          anibaka: data,
        ),
      );
    } catch (_) {
      // 详情拉取失败时保留列表项的基础信息与默认图。
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.tvBgColor,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_selectedSection == _TvSection.home)
            Positioned.fill(
              child: _TvHomeBackdrop(heroListenable: _focusedHero),
            ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 16, 28, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _buildLeftSidebar(),
                  ),

                  const SizedBox(width: 24),

                  Expanded(child: _buildSelectedPage()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftSidebar() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.start,
      children: [
        _buildSideIcon(
          icon: Icons.person_outline_rounded,
          section: _TvSection.mine,
        ),
        const SizedBox(height: 20),
        _buildSideIcon(icon: Icons.search_rounded, section: _TvSection.search),
        const SizedBox(height: 20),
        _buildSideIcon(
          icon: Icons.explore_outlined,
          section: _TvSection.home,
          autofocus: true,
        ),
        const SizedBox(height: 20),
        _buildSideIcon(
          icon: Icons.star_outline_rounded,
          section: _TvSection.favorites,
        ),
        const SizedBox(height: 20),
        _buildSideIcon(
          icon: Icons.settings_outlined,
          section: _TvSection.settings,
        ),
      ],
    );
  }

  Widget _buildSelectedPage() => switch (_selectedSection) {
    _TvSection.mine => const TvMyPage(),
    _TvSection.search => const TvSearchPage(),
    _TvSection.home => _buildFixedHeaderWaterfallView(),
    _TvSection.favorites => const TvFavoritesPage(),
    _TvSection.settings => const TvSettingsPage(),
  };

  Widget _buildSideIcon({
    required IconData icon,
    required _TvSection section,
    bool autofocus = false,
  }) {
    final isSelected = _selectedSection == section;
    final primaryColor = Theme.of(context).colorScheme.primary;

    return TvFocusable(
      autofocus: autofocus,
      onPressed: () {
        if (!isSelected) setState(() => _selectedSection = section);
      },
      borderRadius: BorderRadius.circular(20),
      focusScale: 1.15,
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Icon(
          icon,
          color: isSelected
              ? primaryColor
              : context.tvTextSecondaryColor.withValues(alpha: 0.85),
          size: 22,
          shadows: _selectedSection == _TvSection.home
              ? [
                  Shadow(
                    color: context.tvBgColor.withValues(alpha: 0.55),
                    blurRadius: 8,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
      ),
    );
  }

  /// 主视图：全屏剧照背景 + 顶部 Header 信息展台 + 下方独立无限瀑布流网格
  Widget _buildFixedHeaderWaterfallView() {
    return ValueListenableBuilder<HomeItems>(
      valueListenable: widget.svc.feed,
      builder: (context, items, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final heroHeight = (constraints.maxHeight * 0.40).clamp(
              160.0,
              280.0,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ValueListenableBuilder<_FocusedHero?>(
                  valueListenable: _focusedHero,
                  builder: (_, hero, _) {
                    if (hero == null) return const SizedBox.shrink();
                    return _TvHomeHero(
                      item: hero.item,
                      detail: hero.detail,
                      height: heroHeight,
                    );
                  },
                ),

                const SizedBox(height: 8),

                Text(
                  '推荐',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: context.tvTextColor,
                    shadows: [
                      Shadow(
                        color: context.tvBgColor.withValues(alpha: 0.5),
                        blurRadius: 8,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),

                Expanded(
                  child: items.isEmpty
                      ? ValueListenableBuilder<bool>(
                          valueListenable: widget.svc.loadingFeed,
                          builder: (_, loading, _) {
                            final moreHidden =
                                widget.svc.hasMore &&
                                widget.svc.feed.length > 0;
                            return Center(
                              child: loading
                                  ? const CircularProgressIndicator()
                                  : TvFocusableChip(
                                      label: moreHidden
                                          ? '暂无可显示的推荐，加载更多'
                                          : '暂无推荐，重新加载',
                                      onPressed: moreHidden
                                          ? widget.svc.loadMore
                                          : () =>
                                                widget.svc.loadFeed(force: true),
                                    ),
                            );
                          },
                        )
                      : NotificationListener<ScrollNotification>(
                          onNotification: (event) {
                            if (approachesListEnd(event)) {
                              widget.svc.loadMore();
                            }
                            return false;
                          },
                          child: CustomScrollView(
                            physics: const BouncingScrollPhysics(),
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
                                sliver: SliverGrid(
                                  gridDelegate:
                                      const SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 7,
                                        crossAxisSpacing: 14,
                                        mainAxisSpacing: 16,
                                        childAspectRatio: 1 / 1.45,
                                      ),
                                  delegate: SliverChildBuilderDelegate((
                                    context,
                                    index,
                                  ) {
                                    final item = items[index];

                                    return _TvPosterCard(
                                      key: ValueKey(
                                        'waterfall_${item['bgmId'] ?? item['id'] ?? index}',
                                      ),
                                      data: item,
                                      autofocus: index == 0,
                                      onFocused: () {
                                        _focusedIndex.value = index;
                                        if (index >= items.length - 7) {
                                          widget.svc.loadMore();
                                        }
                                      },
                                    );
                                  }, childCount: items.length),
                                ),
                              ),

                              SliverToBoxAdapter(
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: widget.svc.loadingFeed,
                                  builder: (_, loading, child) => loading
                                      ? child!
                                      : const SizedBox.shrink(),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 20,
                                    ),
                                    child: Center(
                                      child: SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.5,
                                          valueColor:
                                              AlwaysStoppedAnimation<Color>(
                                                Theme.of(
                                                  context,
                                                ).colorScheme.primary,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              const SliverToBoxAdapter(
                                child: SizedBox(height: 40),
                              ),
                            ],
                          ),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _TvHomeBackdrop extends StatelessWidget {
  const _TvHomeBackdrop({required this.heroListenable});

  final ValueListenable<_FocusedHero?> heroListenable;

  @override
  Widget build(BuildContext context) {
    final bg = context.tvBgColor;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final widthPx =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .ceil()
            .clamp(960, 1920);

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ValueListenableBuilder<_FocusedHero?>(
            valueListenable: heroListenable,
            builder: (context, hero, _) {
              final backdropUrl = hero == null
                  ? ''
                  : _resolveBackdropUrl(hero.item, hero.detail);
              if (backdropUrl.isEmpty) {
                return ColoredBox(color: bg);
              }
              return AppNetworkImage(
                imageUrl: backdropUrl,
                memCacheWidth: widthPx,
                alignment: Alignment.topCenter,
                filterQuality: FilterQuality.medium,
                useOldImageOnUrlChange: true,
                fadeInDuration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 350),
                fadeOutDuration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 250),
                placeholder: ColoredBox(color: bg),
                errorWidget: ColoredBox(color: bg),
              );
            },
          ),

          // 从底部背景色向上渐隐：承托下方推荐区，并让剧照从下到上逐渐清晰。
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  bg.withValues(alpha: 0.08),
                  bg.withValues(alpha: 0.36),
                  bg.withValues(alpha: 0.72),
                  bg.withValues(alpha: 0.92),
                  bg.withValues(alpha: 0.98),
                ],
                stops: const [0.0, 0.25, 0.44, 0.64, 0.84, 1.0],
              ),
            ),
          ),

          // 左侧柔和暗角，保证侧边栏与 Header 文案在亮色剧照上依然清晰可读。
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  bg.withValues(alpha: 0.52),
                  bg.withValues(alpha: 0.24),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.34, 0.62],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TvHomeHero extends StatelessWidget {
  const _TvHomeHero({
    required this.item,
    required this.detail,
    required this.height,
  });

  final Map item;
  final AnimeDetailViewData? detail;
  final double height;

  @override
  Widget build(BuildContext context) {
    final title = detail?.title ?? item['title']?.toString() ?? '';
    final scoreNum = detail?.score ?? toDouble(item['score']) ?? 0;
    final scoreText = scoreNum.toStringAsFixed(1);
    final summary = detail?.summary ?? item['summary']?.toString() ?? '';
    final logoUrl = detail?.logoUrl ?? item['logoUrl']?.toString() ?? '';
    final rankNum = detail?.rank ?? toInt(item['rank']) ?? 0;

    final scale = (height / 250.0).clamp(0.70, 1.0);
    final titleSize = 36 * scale;
    final logoHeight = 64 * scale;
    final summarySize = (14 * scale).clamp(12.0, 14.0);
    final scoreSize = 34 * scale;
    final maxSummaryLines = height >= 220 ? 3 : 2;
    final textShadow = [
      Shadow(
        color: context.tvBgColor.withValues(alpha: 0.55),
        blurRadius: 10,
        offset: const Offset(0, 1),
      ),
    ];

    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TvAnimeTitle(
                    title,
                    logoUrl,
                    fontSize: titleSize,
                    logoHeight: logoHeight,
                  ),

                  SizedBox(height: 8 * scale),

                  Expanded(
                    child: summary.isNotEmpty
                        ? Text(
                            summary,
                            maxLines: maxSummaryLines,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tvTextSecondaryColor.withValues(
                                alpha: 0.92,
                              ),
                              fontSize: summarySize,
                              height: 1.4,
                              shadows: textShadow,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),

                  const SizedBox(height: 6),

                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          scoreText,
                          style: TextStyle(
                            color: const Color(0xFFFFB300),
                            fontSize: scoreSize,
                            fontWeight: FontWeight.w900,
                            height: 1.0,
                            shadows: textShadow,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '/10',
                          style: TextStyle(
                            color: const Color(
                              0xFFFFB300,
                            ).withValues(alpha: 0.8),
                            fontSize: 16 * scale,
                            fontWeight: FontWeight.bold,
                            shadows: textShadow,
                          ),
                        ),
                        const SizedBox(width: 10),

                        TvRatingStars(scoreNum, size: 18 * scale),

                        if (rankNum > 0) ...[
                          const SizedBox(width: 20),
                          Text(
                            'Bangumi #$rankNum',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontSize: 18 * scale,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                              shadows: textShadow,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const Expanded(flex: 5, child: SizedBox.expand()),
          ],
        ),
      ),
    );
  }
}

enum _TvSection { mine, search, home, favorites, settings }

class _TvPosterCard extends StatelessWidget {
  const _TvPosterCard({
    required this.data,
    required this.onFocused,
    this.autofocus = false,
    super.key,
  });

  final Map data;
  final VoidCallback onFocused;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(12),
      focusScale: 1.08,
      onFocusChange: (focused) {
        if (focused) onFocused();
      },
      onPressed: () =>
          NavigationService.toDetail(context, data, posIndex: data['index']),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          boxShadow: [
            BoxShadow(
              color: context.tvShadowColor(context.isTvDark ? 0.38 : 0.16),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: buildCachedImage(data, double.infinity, double.infinity),
        ),
      ),
    );
  }
}
