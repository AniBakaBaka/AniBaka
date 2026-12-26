import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/widgets/anime_detail/anime_detail_comments.dart';
import 'package:baka/widgets/anime_detail/anime_detail_controller.dart';
import 'package:baka/widgets/anime_detail/anime_detail_episodes.dart';
import 'package:baka/widgets/anime_detail/anime_detail_header.dart';
import 'package:baka/widgets/anime_detail/anime_detail_overview.dart';
import 'package:baka/widgets/anime_detail/anime_detail_people.dart';
import 'package:baka/widgets/anime_detail/anime_detail_related.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/anime_detail/detail_dynamic_theme.dart';
import 'package:baka/widgets/common/retained_tab.dart';
import 'package:baka/widgets/episode/episode_widgets.dart' show resolveEpisodeDisplayMeta;
import 'package:baka/widgets/platform/tv/tv_anime_detail.dart';
import 'package:baka/widgets/source/video_source_search_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AnimeDetailPlaceholder extends StatefulWidget {
  /// The item that opened the page; read only, never copied.
  final Map data;

  /// The desktop cover flight's tag; defaults to the card's own.
  final Object? heroTag;

  /// The episode playback starts from, when the card remembers one.
  final int? episodeIndex;

  final VoidCallback? onPickEpisode;

  /// 播放页的详情面板用：播放与相关推荐由播放页处理。
  final VoidCallback? onSearchTap;
  final ValueChanged<Map<String, dynamic>>? onRelatedTap;

  /// 播放按钮上的字，默认「开始播放」。
  final String searchLabel;

  const AnimeDetailPlaceholder({
    required this.data,
    this.heroTag,
    this.episodeIndex,
    this.onPickEpisode,
    this.onSearchTap,
    this.onRelatedTap,
    this.searchLabel = '开始播放',
    super.key,
  });

  @override
  State<AnimeDetailPlaceholder> createState() => _AnimeDetailPlaceholderState();
}

class _AnimeDetailPlaceholderState extends State<AnimeDetailPlaceholder> {
  late final _runtime = AppScope.of(context);
  late final _controller = AnimeDetailController(
    collections: _runtime.collections,
    data: widget.data,
    heroTag: widget.heroTag,
  );
  late final _changes = Listenable.merge([
    contentFilter,
    _controller,
    _runtime.history.revision,
  ]);

  @override
  void didUpdateWidget(covariant AnimeDetailPlaceholder oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.updateSource(widget.data, heroTag: widget.heroTag);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _play([int? index, int? number]) => _openPlayer(
    _controller.buildPlaybackRequest(
      episodeIndex: index ?? widget.episodeIndex,
      episodeNumber: number,
      explicitSelection: index != null,
    ),
  );

  Future<void> _openPlayer(
    PlaybackRequest request, {
    VideoSourceSearchController? search,
  }) async {
    final generation = _controller.generation;
    await NavigationService.toPlayback(
      context,
      request,
      autoMatch: search == null,
      searchController: search,
    );
    if (mounted && generation == _controller.generation) {
      await _controller.refreshCollection();
    }
  }

  Future<void> _selectSource() async {
    final generation = _controller.generation;
    final request = _controller.buildPlaybackRequest(
      episodeIndex: widget.episodeIndex,
    );
    final progress = _progress;
    final episode = progress?.episodeIndex ?? request.episodeIndex ?? 0;
    final number = progress?.episodeNumber ?? request.numbering.numberAt(episode);
    final meta = resolveEpisodeDisplayMeta(
      bgmEpisode: _controller.bgmEpisodes.byNumber(number ?? episode + 1),
    );
    final search =
        VideoSourceSearchController(
            repository: _runtime.sources,
            seedData: request.metadata,
            targetEpisodeIndex: episode,
          )
          ..targetEpisodeNumber = number;
    final selection = await VideoSourceSearchSheet.show(
      context,
      detail: _controller.detail,
      seedData: request.metadata,
      currentEpisodeIndex: episode,
      currentEpisodeTitle: meta.name ?? request.episodeAt(episode)?.title,
      currentLineIndex: request.lineIndex ?? 1,
      currentSource: request.source,
      searchController: search,
    );
    if (!mounted || generation != _controller.generation || selection == null) {
      search.dispose();
      return;
    }
    await _openPlayer(selection, search: search);
  }

  Future<void> _editCollection() async {
    final snapshot = _controller.collectionSnapshot;
    if (snapshot.hasError) {
      await _controller.refreshCollection();
      return;
    }
    final collection = snapshot.data;
    final current = CollectionStatus.fromValue(collection?.status);
    CollectionStatus? status = CollectionStatus.doing;
    if (collection != null) {
      final generation = _controller.generation;
      final picked = await CollectionStatusSheet.show(
        context,
        currentStatus: current,
        canRemove: !_controller.isBangumiCollectionMode,
      );
      if (!mounted || generation != _controller.generation || picked == null) {
        return;
      }
      status = picked.status;
      if (status == current) return;
    }
    await _controller.applyCollectionStatus(status);
  }

  EpisodePlaybackProgress? get _progress =>
      _runtime.history.getCurrentPlaybackProgress(
        _controller.catalog ?? _controller.request,
        bgmId: _controller.subjectId,
        episodeIndex: widget.episodeIndex ?? _controller.request.episodeIndex,
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // 请求照常启动，入场结束后一次读取最新资料、收藏和进度。
    listenable: ContainerPageTransitionsBuilder.isEntering(context)
        ? contentFilter
        : _changes,
    builder: (context, _) {
      final detail = _controller.detail;
      if (contentFilter.value && detail.nsfw) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('已隐藏 NSFW 内容')),
        );
      }
      final progress = _progress;
      final id = _controller.subjectId;
      final episodes = DetailEpisodes(
        controller: _controller,
        progress: progress,
        onPlay: _play,
      );
      final related = id == null
          ? const Center(child: Text('暂无相关动画'))
          : AnimeDetailRelatedSection(
              subjectId: id,
              tvFocusable: Instances.isTV,
              onAnimeTap:
                  widget.onRelatedTap ??
                  (item) => NavigationService.toDetail(context, item),
            );
      final actions = DetailActions(
        collection: _controller.collectionSnapshot,
        onCollection: _editCollection,
        progress: widget.onSearchTap == null ? progress : null,
        onPlay: widget.onSearchTap ?? _play,
        playLabel: widget.searchLabel,
        onSource: widget.onSearchTap == null ? _selectSource : null,
        onPickEpisode: Instances.isTV
            ? () => episodes.showSelector(context)
            : widget.onPickEpisode,
        onOverview: () => showDetailDialog(context, DetailOverview(detail)),
      );
      final key = ValueKey(_controller.generation);
      final Widget page;
      if (Instances.isTV) {
        page = TvAnimeDetail(
          key: key,
          controller: _controller,
          actions: actions,
          episodes: episodes,
          related: related,
        );
      } else {
        // 可选内容只追加到末尾，异步返回的资料不能改变已选页的含义。
        final tabs = <String, Widget>{
          '评论': id == null
              ? const Center(child: Text('暂无评论'))
              : AnimeCommentsTab(subjectId: id),
          '角色': characterSection(_controller.loadCharacters),
          '制作人员': staffSection(_controller.loadStaff),
          '相关': related,
          if (detail.hasGallery) '图集': DetailGallery(detail),
        };
        page = _TabbedDetail(
          key: key,
          tabs: tabs,
          header: AnimeDetailHeader(detail: detail, actions: actions),
          episodes: widget.onPickEpisode == null ? episodes : null,
        );
      }
      final mobileScreen =
          !Instances.isTV && MediaQuery.sizeOf(context).width < 760;
      final themeImageUrl = mobileScreen && detail.coverUrl.isNotEmpty
          ? detail.coverUrl
          : detail.backgroundUrl;
      return DetailDynamicTheme(
        key: ValueKey(('theme', _controller.generation)),
        imageUrl: themeImageUrl,
        child: page,
      );
    },
  );
}

class _TabbedDetail extends StatefulWidget {
  const _TabbedDetail({
    required this.tabs,
    required this.header,
    required this.episodes,
    super.key,
  });

  final Map<String, Widget> tabs;
  final AnimeDetailHeader header;
  final DetailEpisodes? episodes;

  @override
  State<_TabbedDetail> createState() => _TabbedDetailState();
}

class _TabbedDetailState extends State<_TabbedDetail> {
  final _scroll = ScrollController();
  String? _selectedTab;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final detail = widget.header.detail;
    final panelColor = colors.surface.withValues(alpha: isDark ? .72 : .82);
    final panelBorder = colors.onSurface.withValues(alpha: isDark ? .08 : .07);
    final panelShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: panelBorder),
    );
    return Scaffold(
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 760;
            final compactMobile = !wide && box.maxHeight < 540;
            // 宽屏把海报、播放操作、资料与分集移到两侧，中间只切换社区内容。
            final desktop =
                box.maxWidth >= (widget.episodes == null ? 880 : 1040) &&
                box.maxHeight >= 480;
            final outerPad = (box.maxWidth * .02).clamp(20.0, 36.0);
            final posterWidth = (box.maxWidth * .165).clamp(200.0, 252.0);
            final posterHeight = posterWidth * 1.45;
            final logoHeight = (posterHeight * .29).clamp(84.0, 108.0);
            final frostedBack = desktop || (!wide && !compactMobile);
            final backStyle = frostedBack
                ? IconButton.styleFrom(
                    backgroundColor: colors.surface.withValues(
                      alpha: isDark ? .50 : .72,
                    ),
                    side: BorderSide(color: panelBorder),
                    fixedSize: const Size(38, 38),
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                  )
                : null;
            final backButton = widget.episodes == null
                ? CloseButton(style: backStyle)
                : BackButton(style: backStyle);
            final mobileHeroBar = !desktop && !wide && !compactMobile;
            final toolbar = AnimatedBuilder(
              animation: _scroll,
              builder: (_, _) {
                final offset = _scroll.hasClients ? _scroll.offset : 0.0;
                final progress = mobileHeroBar
                    ? ((offset - 30) / 90).clamp(0.0, 1.0)
                    : (offset / 90).clamp(0.0, 1.0);
                return ColoredBox(
                  color: mobileHeroBar
                      ? theme.scaffoldBackgroundColor.withValues(
                          alpha: progress,
                        )
                      : Colors.transparent,
                  child: SafeArea(
                    top: mobileHeroBar,
                    bottom: false,
                    child: Padding(
                      padding: desktop
                          ? EdgeInsets.fromLTRB(outerPad, 8, outerPad, 4)
                          : mobileHeroBar
                          ? const EdgeInsets.fromLTRB(12, 6, 16, 6)
                          : EdgeInsets.zero,
                      child: Row(
                        spacing: frostedBack ? 12 : 0,
                        children: [
                          backButton,
                          Expanded(
                            child: Opacity(
                              opacity: progress,
                              child: Text(
                                detail.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
            final tabs = <String, Widget>{
              if (!desktop) ...{
                '概览': DetailOverview(detail),
                if (widget.episodes != null) '选集': widget.episodes!,
              },
              ...widget.tabs,
            };
            final header = desktop
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: posterHeight),
                      child: DetailStory(
                        detail,
                        preview: true,
                        leading: DetailHeading(
                          detail,
                          wide: true,
                          desktop: true,
                          logoHeight: logoHeight,
                          showRating: widget.episodes == null,
                        ),
                      ),
                    ),
                  )
                : AnimeDetailHeader(
                    detail: detail,
                    actions: widget.header.actions,
                    compact: compactMobile,
                  );
            final tabSection = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TabBar(
                  onTap: (index) => _selectedTab = tabs.keys.elementAt(index),
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  padding: desktop
                      ? const EdgeInsets.symmetric(horizontal: 4)
                      : const EdgeInsets.symmetric(horizontal: 6),
                  splashBorderRadius: desktop
                      ? BorderRadius.circular(8)
                      : null,
                  indicatorSize: TabBarIndicatorSize.label,
                  dividerColor: panelBorder,
                  labelStyle: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: desktop ? 14.5 : 15,
                  ),
                  unselectedLabelStyle: desktop
                      ? const TextStyle(
                          fontWeight: FontWeight.w500,
                          fontSize: 14.5,
                        )
                      : null,
                  unselectedLabelColor: colors.onSurfaceVariant,
                  labelPadding: EdgeInsets.symmetric(
                    horizontal: desktop ? 12 : (wide ? 22 : 15),
                  ),
                  tabs: [
                    for (final title in tabs.keys)
                      Tab(height: desktop ? 42 : null, text: title),
                  ],
                ),
                Expanded(
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(scrollbars: false),
                    child: NotificationListener<ScrollEndNotification>(
                      onNotification: (event) {
                        if (event.metrics case PageMetrics(
                          page: final page?,
                        )) {
                          _selectedTab = tabs.keys.elementAtOrNull(
                            page.round(),
                          );
                        }
                        return false;
                      },
                      child: TabBarView(
                        children: [
                          for (final entry in tabs.entries)
                            RetainedTab(
                              key: PageStorageKey((widget.key, entry.key)),
                              child: entry.value,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
            final view = NestedScrollView(
              controller: _scroll,
              headerSliverBuilder: (_, _) => [
                SliverToBoxAdapter(child: header),
              ],
              body: Material(
                color: desktop ? panelColor : theme.scaffoldBackgroundColor,
                shape: desktop ? panelShape : null,
                clipBehavior: desktop ? Clip.antiAlias : Clip.none,
                child: tabSection,
              ),
            );
            final content = DefaultTabController(
              key: ValueKey(desktop),
              initialIndex: tabs.containsKey(_selectedTab)
                  ? tabs.keys.toList().indexOf(_selectedTab!)
                  : 0,
              length: tabs.length,
              animationDuration: reduce
                  ? Duration.zero
                  : const Duration(milliseconds: 210),
              child: view,
            );
            final backdropUrl = !wide && detail.coverUrl.isNotEmpty
                ? detail.coverUrl
                : detail.backgroundUrl;
            return Stack(
              fit: StackFit.expand,
              children: [
                DetailBackdrop(
                  url: backdropUrl,
                  wide: wide,
                  fullPage: desktop,
                  compact: compactMobile,
                ),
                SafeArea(
                  top: !mobileHeroBar,
                  child: Column(
                    children: [
                      toolbar,
                      Expanded(
                        child: desktop
                            ? _desktop(
                                context,
                                width: box.maxWidth,
                                outerPad: outerPad,
                                posterWidth: posterWidth,
                                panelColor: panelColor,
                                panelBorder: panelBorder,
                                panelShape: panelShape,
                                content: content,
                              )
                            : content,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _desktop(
    BuildContext context, {
    required double width,
    required double outerPad,
    required double posterWidth,
    required Color panelColor,
    required Color panelBorder,
    required ShapeBorder panelShape,
    required Widget content,
  }) {
    final gap = (width * .016).clamp(16.0, 26.0);
    final episodesWidth = (width * .235).clamp(268.0, 356.0);
    final detail = widget.header.detail;
    final short = widget.episodes?.fitsAboveFacts ?? false;
    final leftFacts = DetailFacts(detail, compact: true);
    final embeddedFacts = DetailFacts(detail, compact: true, embedded: true);
    final scoreRank = DetailScoreRank(detail);
    return Padding(
      padding: EdgeInsets.fromLTRB(outerPad, 8, outerPad, 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: gap,
        children: [
          SizedBox(
            width: posterWidth,
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                spacing: 14,
                children: [
                  widget.header.poster(context, posterWidth),
                  widget.header.actions,
                  if (!short) leftFacts,
                ],
              ),
            ),
          ),
          Expanded(child: content),
          if (widget.episodes case final episodes?)
            SizedBox(
              width: episodesWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (scoreRank.hasData)
                    scoreRank
                  else
                    const SizedBox(height: 20),
                  Expanded(
                    child: Material(
                      color: panelColor,
                      shape: panelShape,
                      clipBehavior: Clip.antiAlias,
                      child: short
                          ? SingleChildScrollView(
                              primary: false,
                              child: Column(
                                children: [
                                  episodes,
                                  if (embeddedFacts.hasData) ...[
                                    Divider(
                                      height: 1,
                                      thickness: 1,
                                      color: panelBorder,
                                    ),
                                    embeddedFacts,
                                  ],
                                ],
                              ),
                            )
                          : episodes,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
