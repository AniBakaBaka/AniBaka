import 'dart:math' as math;

import 'package:baka/api/bgm.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/widgets/anime_detail/anime_detail_controller.dart';
import 'package:baka/widgets/common/app_network_image.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/anime_detail/anime_detail_related.dart';
import 'package:baka/widgets/anime_detail/score_distribution_chart.dart';
import 'package:baka/widgets/anime_detail/video_source_search_sheet.dart';
import 'package:baka/widgets/platform/tv/tv_anime_detail_sections.dart';
import 'package:baka/widgets/platform/tv/tv_anime_header.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TvAnimeDetailPlaceholder extends StatefulWidget {
  final Map data;

  /// The episode playback starts from, when the card remembers one.
  final int? episodeIndex;

  const TvAnimeDetailPlaceholder({
    required this.data,
    this.episodeIndex,
    super.key,
  });

  @override
  State<TvAnimeDetailPlaceholder> createState() =>
      _TvAnimeDetailPlaceholderState();
}

class _TvAnimeDetailPlaceholderState extends State<TvAnimeDetailPlaceholder> {
  static const _focusScrollDuration = Duration(milliseconds: 280);
  static const _focusScrollCurve = Curves.easeOutCubic;

  late final _runtime = AppScope.of(context);
  late final AnimeDetailController _controller;
  late final _request = PlaybackRequest.fromMap(widget.data);
  late final _focusPolicy = ReadingOrderTraversalPolicy(
    requestFocusCallback: _requestFocus,
  );

  final _scrollController = ScrollController();
  final _heroKey = GlobalKey();

  PlaybackRequest? _episodeCatalogData;
  List<Map<String, dynamic>> _bgmEpisodes = const [];
  bool _episodesLoading = false;
  Object? _episodesError;

  bool _belowFoldActivated = false;
  Future<List<Map<String, dynamic>>>? _charactersFuture;
  Future<List<Map<String, dynamic>>>? _staffFuture;

  AnimeDetailViewData get _detail => _controller.detail;
  int? get _subjectId => _controller.subjectId;
  AsyncSnapshot<AnimeCollection?> get _collection =>
      _controller.collectionSnapshot;

  // Enrich only at the navigation boundary; rendering shares the input data.
  PlaybackRequest _playbackRequest({int? index, int? number}) =>
      _controller.buildPlaybackRequest(
        base: _request,
        episodeIndex: index ?? widget.episodeIndex,
        episodeNumber: number,
        clearResumeNext: index != null,
      );

  Future<void> _openPlayback(PlaybackRequest request) async {
    await NavigationService.toPlayback(context, request);
    if (mounted) setState(() {});
  }

  Future<void> _selectSource() async {
    final request = _playbackRequest();
    final episode = request.episodeIndex ?? 0;
    final search = VideoSourceSearchController(
      repository: _runtime.sources,
      seedData: request.metadata,
      targetEpisodeIndex: episode,
    )..targetEpisodeNumber = request.numbering.numberAt(episode);
    final selection = await VideoSourceSearchSheet.show(
      context,
      seedData: request.metadata,
      currentEpisodeIndex: episode,
      searchController: search,
    );
    if (!mounted || selection == null) {
      search.dispose();
      return;
    }
    await NavigationService.toPlayback(
      context,
      selection,
      autoMatch: false,
      searchController: search,
    );
    if (mounted) setState(() {});
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
    if ((_belowFoldActivated ||
            _controller.bgmData != null ||
            _controller.anibakaData != null) &&
        _episodeCatalogData == null &&
        !_episodesLoading) {
      _loadEpisodes();
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimeDetailController(
      collections: _runtime.collections,
      data: widget.data,
      logTag: 'TvDetail',
    )..addListener(_onControllerChanged);
    if (_request.episodes.isNotEmpty) {
      _episodeCatalogData = _request.copyWith(
        episodeIndex: widget.episodeIndex,
      );
    }
    _scrollController.addListener(_onScroll);
    if (_controller.bgmData != null || _controller.anibakaData != null) {
      _loadEpisodes();
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onControllerChanged)
      ..dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_belowFoldActivated &&
        _scrollController.hasClients &&
        _scrollController.offset > 2) {
      _activateBelowFold();
    }
  }

  void _activateBelowFold() {
    if (_belowFoldActivated) return;
    setState(() {
      _belowFoldActivated = true;
      _charactersFuture = _loadCharacters();
      _staffFuture = _loadStaff();
    });
    if (_episodeCatalogData == null && !_episodesLoading) {
      _loadEpisodes();
    }
  }

  void _requestFocus(
    FocusNode node, {
    ScrollPositionAlignmentPolicy? alignmentPolicy,
    double? alignment,
    Duration? duration,
    Curve? curve,
  }) {
    node.requestFocus();
    final ctx = node.context;
    if (ctx == null) return;
    final policy = alignmentPolicy ?? ScrollPositionAlignmentPolicy.explicit;
    final scrollDuration = MediaQuery.disableAnimationsOf(ctx)
        ? Duration.zero
        : (duration ?? _focusScrollDuration);
    final scrollCurve = curve ?? _focusScrollCurve;
    final nodeRenderObject = ctx.findRenderObject();

    // 横向卡片栏平滑跟焦到当前卡片。
    final horizontal = Scrollable.maybeOf(ctx, axis: Axis.horizontal);
    if (horizontal != null && nodeRenderObject != null) {
      horizontal.position.ensureVisible(
        nodeRenderObject,
        alignment: alignment ?? 0.5,
        alignmentPolicy: policy,
        duration: scrollDuration,
        curve: scrollCurve,
      );
    }

    // 纵向页面按所属分区/首屏渐进滚动，既避免整屏硬切，也不裁切分区标题与首屏顶部。
    RenderObject? sectionTarget;
    ctx.visitAncestorElements((element) {
      if (element.widget is TvDetailSection || element.widget.key == _heroKey) {
        sectionTarget = element.renderObject;
        return false;
      }
      return true;
    });
    final vertical = Scrollable.maybeOf(ctx, axis: Axis.vertical);
    final verticalTarget = sectionTarget ?? nodeRenderObject;
    if (vertical != null && verticalTarget != null) {
      vertical.position.ensureVisible(
        verticalTarget,
        alignment: alignment ?? 0.0,
        alignmentPolicy: policy,
        duration: scrollDuration,
        curve: scrollCurve,
      );
    }
  }

  Future<PlaybackRequest> _episodeCatalog() async {
    final request = _request.copyWith(episodeIndex: widget.episodeIndex);
    final id = (await _controller.subjectFuture).subjectId;
    if (request.episodes.isNotEmpty) {
      if (id != null && _bgmEpisodes.isEmpty) {
        try {
          final bgmEpisodes = await getBgmEpisodes(id);
          if (mounted) setState(() => _bgmEpisodes = bgmEpisodes);
        } catch (error) {
          Log.w('TvDetail', '获取 Bangumi 分集信息失败: $error');
        }
      }
      return request;
    }
    if (id == null) return request;
    final episodes = await getBgmEpisodes(id);
    if (mounted) _bgmEpisodes = episodes;
    return request.copyWith(
      episodes: episodes
          .map((episode) {
            final sort = episode['sort'] as num;
            final name = episode['name_cn'] as String? ?? '';
            final fallbackName = episode['name'] as String? ?? '';
            return PlaybackEpisode(
              title:
                  '第${sort == sort.truncate() ? sort.truncate() : sort}集 ${name.isEmpty ? fallbackName : name}',
              lines: const [],
            );
          })
          .toList(growable: false),
    );
  }

  Future<void> _loadEpisodes() async {
    if (_episodesLoading) return;
    setState(() {
      _episodesLoading = true;
      _episodesError = null;
    });
    try {
      final catalog = await _episodeCatalog();
      if (!mounted) return;
      setState(() {
        _episodeCatalogData = catalog;
        _episodesLoading = false;
      });
    } catch (error) {
      Log.w('TvDetail', '加载剧集列表失败: $error');
      if (!mounted) return;
      setState(() {
        _episodesError = error;
        _episodesLoading = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _loadCharacters() =>
      _controller.loadCharacters();

  Future<List<Map<String, dynamic>>> _loadStaff() => _controller.loadStaff();

  Future<void> _chooseEpisode() async {
    late final catalog = _episodeCatalogData != null
        ? Future.value(_episodeCatalogData!)
        : _episodeCatalog();
    final selected = await showDialog<PlaybackRequest>(
      context: context,
      useSafeArea: false,
      builder: (context) => Material(
        type: MaterialType.transparency,
        child: FutureBuilder(
          future: catalog,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return AppDialog(
                title: '加载剧集失败',
                actions: AppDialogActions(
                  confirmText: '关闭',
                  onConfirm: () => Navigator.pop(context),
                ),
              );
            }
            final request = snapshot.data;
            if (request == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return TvEpisodeSelector(
              request: request,
              bgmId: _subjectId ?? _detail.bgmId,
              tmdbId: _detail.tmdbId,
              tvdbId: _detail.tvdbId,
              onEpisodeSelected: (index) => Navigator.pop(
                context,
                _playbackRequest(
                  index: index,
                  number: request.numbering.numberAt(index),
                ),
              ),
              onClose: () => Navigator.pop(context),
            );
          },
        ),
      ),
    );
    if (mounted && selected != null) {
      await _openPlayback(selected);
    }
  }

  Future<void> _toggleCollection() async {
    final previous = _collection;
    if (previous.connectionState == ConnectionState.waiting) return;
    if (previous.hasError) {
      await _controller.refreshCollection();
      return;
    }
    await _controller.applyCollectionStatus(
      previous.data == null ? CollectionStatus.doing : null,
    );
  }

  EpisodePlaybackProgress? _currentPlaybackProgress() {
    final catalog = _episodeCatalogData ?? _request;
    return _runtime.history.getCurrentPlaybackProgress(
      catalog,
      bgmId: _subjectId ?? _detail.bgmId,
      episodeIndex: widget.episodeIndex,
    );
  }

  EpisodePlaybackProgress _episodeProgress(
    int episodeIndex,
    int? episodeNumber,
  ) {
    final catalog = _episodeCatalogData ?? _request;
    return _runtime.history.getEpisodeProgress(
      catalog,
      episodeIndex: episodeIndex,
      episodeNumber: episodeNumber,
      bgmId: _subjectId ?? _detail.bgmId,
    );
  }

  bool _isEpisodeWatched(int episodeIndex, int? episodeNumber) {
    return _runtime.history.isEpisodeWatched(
      _request.metadata['id']?.toString() ?? '',
      episodeIndex,
      bgmId: _subjectId ?? _detail.bgmId,
      episodeNumber: episodeNumber,
    );
  }

  String _collectionStatusText() {
    if (_collection.connectionState == ConnectionState.waiting) return '加载中...';
    if (_collection.hasError) return '收藏读取失败，重试';
    if (!_collection.hasData) return '未收藏';
    return CollectionStatus.fromValue(_collection.data!.status)?.label ?? '已收藏';
  }

  String _buildAirDateText() {
    final date = _detail.airDate;
    if (date != null && date.isNotEmpty) {
      final parts = date.split('-');
      if (parts.length >= 2) {
        final year = parts[0];
        final month = int.tryParse(parts[1]) ?? parts[1];
        return '$year 年 $month 月';
      }
      return date;
    }
    return '';
  }

  String _buildEpisodeStatusText() {
    final status = _detail.status;
    final eps = _detail.episodeCount;
    if (eps != null && eps > 0) {
      return status.isEmpty ? '全 $eps 话' : '$status · 全 $eps 话';
    }
    return status;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: contentFilter,
    builder: (context, _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    if (contentFilter.value && _detail.nsfw) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('已隐藏 NSFW 内容')),
      );
    }
    final title = _detail.title;
    final alias = _detail.alias;
    final bgUrl = _detail.backgroundUrl;
    final resolvedBgmId = _subjectId ?? _detail.bgmId;

    return Scaffold(
      backgroundColor: context.tvBgColor,
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): Navigator.of(
            context,
          ).maybePop,
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (bgUrl.isNotEmpty)
              Positioned.fill(
                child: AppNetworkImage(
                  imageUrl: bgUrl,
                  memCacheWidth: 1920,
                  alignment: Alignment.topCenter,
                  filterQuality: FilterQuality.medium,
                  placeholder: ColoredBox(color: context.tvBgColor),
                  errorWidget: ColoredBox(color: context.tvShadowColor(0.87)),
                ),
              ),

            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent, // 上方 100% 透明
                      context.tvBgColor.withValues(alpha: 0.1),
                      context.tvBgColor.withValues(alpha: 0.4),
                      context.tvBgColor.withValues(alpha: 0.75),
                      context.tvBgColor.withValues(alpha: 0.95), // 底部阴影沉淀
                    ],
                    stops: const [0.0, 0.35, 0.60, 0.82, 1.0],
                  ),
                ),
              ),
            ),

            // 下滑时随滚动位置渐进压暗背景幕布；未下滑（offset == 0）时完全透明以保持原样。
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _scrollController,
                  builder: (context, _) {
                    if (!_scrollController.hasClients) {
                      return const SizedBox.shrink();
                    }
                    final position = _scrollController.position;
                    final ramp = math.max(position.viewportDimension, 360.0);
                    final factor = (position.pixels / ramp).clamp(0.0, 1.0);
                    if (factor <= 0) return const SizedBox.shrink();
                    return ColoredBox(
                      color: context.tvBgColor.withValues(alpha: factor * 0.84),
                    );
                  },
                ),
              ),
            ),

            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final heroHeight = constraints.maxHeight;
                  return FocusTraversalGroup(
                    policy: _focusPolicy,
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 首屏：占满当前视口高度，不下滑时仅展示首屏原布局。
                          SizedBox(
                            key: _heroKey,
                            height: heroHeight,
                            child: _buildHeroViewport(title, alias),
                          ),

                          // 下滑后依次展示：选集 → 角色 → 制作人员 → 评价 → 关联条目
                          ListenableBuilder(
                            listenable: _runtime.history.revision,
                            builder: (context, _) {
                              final currentProgress =
                                  _currentPlaybackProgress();
                              return TvDetailEpisodesSection(
                                active: _belowFoldActivated,
                                catalog: _episodeCatalogData,
                                loading: _episodesLoading,
                                error: _episodesError,
                                onRetry: _loadEpisodes,
                                bgmEpisodes: _bgmEpisodes,
                                bgmId: resolvedBgmId,
                                tmdbId: _detail.tmdbId,
                                tvdbId: _detail.tvdbId,
                                fallbackImageUrl: _detail.backgroundUrl,
                                currentEpisodeIndex:
                                    currentProgress?.episodeIndex,
                                currentEpisodeNumber:
                                    currentProgress?.episodeNumber,
                                progressForEpisode: _episodeProgress,
                                isWatched: _isEpisodeWatched,
                                onEpisodeSelected: (index, number) =>
                                    _openPlayback(
                                      _playbackRequest(
                                        index: index,
                                        number: number,
                                      ),
                                    ),
                                onFocused: _activateBelowFold,
                              );
                            },
                          ),

                          TvDetailCharactersSection(
                            active: _belowFoldActivated,
                            future: _charactersFuture,
                            onRetry: () => setState(
                              () => _charactersFuture = _loadCharacters(),
                            ),
                            onFocused: _activateBelowFold,
                          ),

                          TvDetailStaffSection(
                            active: _belowFoldActivated,
                            future: _staffFuture,
                            onRetry: () =>
                                setState(() => _staffFuture = _loadStaff()),
                            onFocused: _activateBelowFold,
                          ),

                          TvDetailCommentsSection(
                            active: _belowFoldActivated,
                            subjectId: resolvedBgmId,
                            onFocused: _activateBelowFold,
                          ),

                          TvDetailSection(
                            title: '关联条目',
                            onFocused: _activateBelowFold,
                            child: !_belowFoldActivated
                                ? const SizedBox(height: 260)
                                : resolvedBgmId == null
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 40,
                                      vertical: 14,
                                    ),
                                    child: Text(
                                      '暂无关联条目',
                                      style: TextStyle(
                                        color: context.tvTextHintColor,
                                        fontSize: 14,
                                      ),
                                    ),
                                  )
                                : AnimeDetailRelatedSection(
                                    subjectId: resolvedBgmId,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 40,
                                      vertical: 10,
                                    ),
                                    tvFocusable: true,
                                    onAnimeTap: (item) =>
                                        NavigationService.toDetail(
                                          context,
                                          item,
                                        ),
                                  ),
                          ),

                          const SizedBox(height: 36),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroViewport(String title, String alias) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 36),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLeftSidebar(),

          const SizedBox(width: 36),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TvAnimeTitle(title, _detail.logoUrl),

                if (alias.isNotEmpty && alias != title)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      alias.toUpperCase(),
                      style: TextStyle(
                        color: context.tvTextSecondaryColor.withValues(
                          alpha: 0.8,
                        ),
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),

                const SizedBox(height: 16),

                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _buildAirDateText(),
                          style: TextStyle(
                            color: context.tvTextColor,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _buildEpisodeStatusText(),
                          style: TextStyle(
                            color: context.tvTextSecondaryColor.withValues(
                              alpha: 0.8,
                            ),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 28),
                    _buildStatCounter(count: _detail.collectCount, label: '收藏'),
                    const SizedBox(width: 20),
                    _buildStatCounter(count: _detail.doingCount, label: '在看'),
                    const SizedBox(width: 20),
                    _buildStatCounter(count: _detail.wishCount, label: '想看'),
                  ],
                ),

                const Spacer(),

                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: TvFocusable(
                            onPressed: _toggleCollection,
                            borderRadius: BorderRadius.circular(6),
                            focusScale: 1,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: Text(
                                _collectionStatusText(),
                                style: TextStyle(
                                  color: context.tvTextSecondaryColor
                                      .withValues(alpha: 0.9),
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            ListenableBuilder(
                              listenable: _runtime.history.revision,
                              builder: (context, _) => TvPlayProgressButton(
                                autofocus: true,
                                progress: _currentPlaybackProgress(),
                                fallbackEpisodeNumber:
                                    widget.episodeIndex != null
                                    ? (_episodeCatalogData?.numbering.numberAt(
                                            widget.episodeIndex!,
                                          ) ??
                                          widget.episodeIndex! + 1)
                                    : null,
                                onPressed: () =>
                                    _openPlayback(_playbackRequest()),
                              ),
                            ),
                            const SizedBox(width: 14),
                            _buildIconButton(
                              icon: Icons.grid_view_rounded,
                              onPressed: _chooseEpisode,
                            ),
                            const SizedBox(width: 14),
                            _buildIconButton(
                              icon: Icons.open_in_new_rounded,
                              onPressed: _selectSource,
                            ),
                          ],
                        ),
                      ],
                    ),

                    const SizedBox(width: 20),

                    Expanded(child: _buildRightBottomPanel()),
                  ],
                ),
              ],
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
          icon: Icons.arrow_back_rounded,
          onPressed: () {
            Navigator.of(context).maybePop();
          },
        ),
        const SizedBox(height: 20),
        _buildSideIcon(
          icon: _collection.hasData
              ? Icons.star_rounded
              : Icons.star_outline_rounded,
          color: _collection.hasData ? Colors.amber : null,
          onPressed: _toggleCollection,
        ),
      ],
    );
  }

  Widget _buildSideIcon({
    required IconData icon,
    required VoidCallback onPressed,
    Color? color,
  }) {
    return TvFocusable(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(20),
      focusScale: 1.15,
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Icon(
          icon,
          color: color ?? context.tvTextSecondaryColor.withValues(alpha: 0.8),
          size: 22,
        ),
      ),
    );
  }

  Widget _buildIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    bool autofocus = false,
  }) {
    return TvFocusable(
      autofocus: autofocus,
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(30),
      focusScale: 1.1,
      child: Container(
        width: 58,
        height: 58,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: context.tvTextColor.withValues(alpha: 0.1),
          border: Border.all(
            color: context.tvTextColor.withValues(alpha: 0.2),
            width: 1.5,
          ),
        ),
        child: Icon(icon, color: context.tvTextColor, size: 30),
      ),
    );
  }

  Widget _buildStatCounter({required int count, required String label}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          MaterialLocalizations.of(context).formatDecimal(count),
          style: TextStyle(
            color: context.tvTextColor,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            color: context.tvTextSecondaryColor.withValues(alpha: 0.8),
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  Widget _buildRightBottomPanel() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scoreMinWidth = _detail.hasScoreDistribution ? 420.0 : 210.0;
        final tagsSpace = constraints.maxWidth - scoreMinWidth - 24;
        if (tagsSpace >= 120 && _detail.tags.isNotEmpty) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: math.min(420, tagsSpace)),
                child: _buildTagsWall(),
              ),
              const SizedBox(width: 24),
              _buildScorePanel(),
            ],
          );
        }
        return Align(
          alignment: Alignment.bottomRight,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (_detail.tags.isNotEmpty) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.min(420, constraints.maxWidth),
                  ),
                  child: _buildTagsWall(),
                ),
                const SizedBox(height: 12),
              ],
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomRight,
                child: _buildScorePanel(),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTagsWall() {
    final tags = _detail.tags;
    if (tags.isEmpty) return const SizedBox.shrink();

    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: tags.take(8).map((tag) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: context.tvTextColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            tag,
            style: TextStyle(
              color: context.tvTextColor.withValues(alpha: 0.9),
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildScorePanel() {
    final score = _detail.score ?? 0.0;
    final scoreCount = _detail.scoreCount;
    final rank = _detail.rank;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_detail.hasScoreDistribution) ...[
          ScoreDistributionChart(
            counts: _detail.scoreDistribution,
            barHeight: 58,
          ),
          const SizedBox(width: 24),
        ],
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  score > 0 ? score.toStringAsFixed(1) : 'N/A',
                  style: TextStyle(
                    color: context.tvTextColor,
                    fontSize: 48,
                    fontWeight: FontWeight.w900,
                    height: 1.0,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TvRatingStars(score),
                    const SizedBox(height: 4),
                    Text(
                      '${rank != null && rank > 0 ? '#$rank · ' : ''}${MaterialLocalizations.of(context).formatDecimal(scoreCount)} 人评分',
                      style: TextStyle(
                        color: context.tvTextSecondaryColor.withValues(
                          alpha: 0.8,
                        ),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
