import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/bgm.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:baka/widgets/platform/tv/tv_anime_header.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/playback/episode_numbering.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/anime_detail/video_source_search_sheet.dart';
import 'package:baka/widgets/anime_detail/controller/video_source_search_controller.dart';
import 'package:baka/widgets/anime_detail/score_distribution_chart.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';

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
  late BgmInfo _bgmInfo;
  late AnimeDetailViewData _detail;
  late final _seedBgm = (widget.data['bgmDetailData'] as Map?)
      ?.cast<String, dynamic>();
  late final _request = PlaybackRequest.fromMap(widget.data);
  late final Future<BgmInfo> _subject = _resolveSubject();

  AsyncSnapshot<AnimeCollection?> _collection = const AsyncSnapshot.waiting();

  int? get _subjectId => _bgmInfo.subjectId;

  // Enrich only at the navigation boundary; rendering shares the input data.
  PlaybackRequest _playbackRequest({int? index, int? number}) {
    return _request.copyWith(
      episodeIndex: index ?? widget.episodeIndex,
      metadataUpdates: {
        if (index != null) ...{
          'episodeNumber': number,
          'resumeNextEpisode': false,
        },
        'nsfw': _detail.nsfw,
        if (_subjectId != null) 'bgmId': _subjectId,
        if (_bgmInfo.score != null) 'score': _bgmInfo.score,
        if (_bgmInfo.imageUrl != null) 'bgmImageUrl': _bgmInfo.imageUrl,
        if (_detail.logoUrl.isNotEmpty) 'logoUrl': _detail.logoUrl,
      },
    );
  }

  int? get _validPostId => AnimeCollection.postIdFrom(widget.data);

  Future<void> _selectSource() async {
    final request = _playbackRequest();
    final episode = request.episodeIndex ?? 0;
    final search =
        VideoSourceSearchController(
            seedData: request.metadata,
            targetEpisodeIndex: episode,
          )
          ..targetEpisodeNumber = EpisodeNumbering.forEpisodes(
            request.episodes,
          ).numberAt(episode);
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
  }

  @override
  void initState() {
    super.initState();
    _bgmInfo = BgmInfo.fromData(widget.data);
    _detail = AnimeDetailViewData.from(
      source: widget.data,
      bgmInfo: _bgmInfo,
      bgm: _seedBgm,
      anibaka: _subjectId == null
          ? null
          : AniBakaApi.peekAnimeDetail(_subjectId!),
    );
    _fetchBgmData();
  }

  Future<BgmInfo> _resolveSubject() async {
    if (_subjectId != null) return _bgmInfo;
    try {
      return await resolveBgmSubject(title: _request.title) ?? _bgmInfo;
    } catch (error) {
      Log.w('TvDetail', '解析 Bangumi 条目失败: $error');
      return _bgmInfo;
    }
  }

  Future<void> _fetchBgmData() async {
    _bgmInfo = await _subject;
    if (!mounted) return;
    _fetchCollectionStatus();
    final id = _subjectId;
    if (id == null) return;
    final seed = _seedBgm;
    final (bgm, anibaka) = await (
      seed != null
          ? Future.value(seed)
          : getBgmSubject(id).then<Map<String, dynamic>?>(
              (data) => data,
              onError: (Object error) {
                Log.w('TvDetail', '获取 Bangumi 详情失败: $error');
                return null;
              },
            ),
      AniBakaApi.getAnimeDetail(id).catchError((Object error) {
        Log.w('TvDetail', '获取 AniBaka 详情失败: $error');
        return null;
      }),
    ).wait;
    if (!mounted) return;
    setState(
      () => _detail = AnimeDetailViewData.from(
        source: widget.data,
        bgmInfo: _bgmInfo,
        bgm: bgm,
        anibaka: anibaka,
      ),
    );
  }

  Future<PlaybackRequest> _episodeCatalog() async {
    final request = _request.copyWith(episodeIndex: widget.episodeIndex);
    if (request.episodes.isNotEmpty) return request;
    final id = (await _subject).subjectId;
    if (id == null) return request;
    final episodes = await getBgmEpisodes(id);
    return request.copyWith(
      episodes: episodes
          .map((episode) {
            final sort = episode['sort'] as num;
            final name = episode['name_cn'] as String;
            return PlaybackEpisode(
              title:
                  '第${sort == sort.truncate() ? sort.truncate() : sort}集 ${name.isEmpty ? episode['name'] : name}',
              lines: const [],
            );
          })
          .toList(growable: false),
    );
  }

  Future<void> _chooseEpisode() async {
    late final catalog = _episodeCatalog();
    final selected = await showDialog<PlaybackRequest>(
      context: context,
      useSafeArea: false,
      builder: (context) => Material(
        type: MaterialType.transparency,
        child: FutureBuilder(
          future: catalog,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return AlertDialog(
                title: const Text('加载剧集失败'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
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
                  number: EpisodeNumbering.forEpisodes(
                    request.episodes,
                  ).numberAt(index),
                ),
              ),
              onClose: () => Navigator.pop(context),
            );
          },
        ),
      ),
    );
    if (mounted && selected != null) {
      await NavigationService.toPlayback(context, selected);
    }
  }

  Future<void> _fetchCollectionStatus() async {
    try {
      final item = await collections.find(
        bgmId: _subjectId,
        postId: _validPostId,
      );
      if (mounted) {
        setState(
          () =>
              _collection = AsyncSnapshot.withData(ConnectionState.done, item),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _collection = AsyncSnapshot.withError(
            ConnectionState.done,
            error,
          ),
        );
      }
    }
  }

  Future<void> _toggleCollection() async {
    final previous = _collection;
    if (previous.connectionState == ConnectionState.waiting) return;
    final current = previous.data;
    if (!previous.hasError &&
        current == null &&
        _validPostId == null &&
        _subjectId == null) {
      showSnackBar('缺少条目标识，无法收藏', isError: true);
      return;
    }
    setState(() => _collection = previous.inState(ConnectionState.waiting));
    if (previous.hasError) return _fetchCollectionStatus();
    var result = current;
    try {
      if (current == null) {
        result = await collections.addOrUpdate(
          AnimeCollection(
            postId: _validPostId,
            bgmId: _subjectId,
            status: CollectionStatus.doing.value,
            nsfw: _detail.nsfw,
            postTitle: _detail.title,
            postCover: _detail.coverUrl,
            bgmImage: _bgmInfo.imageUrl,
            bgmTitle: _detail.bgmTitle,
          ),
          statusOnly: true,
        );
        if (!mounted) return;
        showSnackBar('已标记为「在看」');
      } else if (await collections.delete(current) && mounted) {
        result = null;
        showSnackBar('已取消收藏');
      }
    } catch (error) {
      if (mounted) showSnackBar(error.toString(), isError: true);
    } finally {
      if (mounted) {
        setState(
          () => _collection = AsyncSnapshot.withData(
            ConnectionState.done,
            result,
          ),
        );
      }
    }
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

    return Scaffold(
      backgroundColor: context.tvBgColor,
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): Navigator.of(
            context,
          ).maybePop,
          const SingleActivator(LogicalKeyboardKey.goBack): Navigator.of(
            context,
          ).maybePop,
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (bgUrl.isNotEmpty)
              Positioned.fill(
                child: CachedNetworkImage(
                  imageUrl: bgUrl,
                  memCacheWidth: 1920,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  filterQuality: FilterQuality.medium,
                  placeholder: (_, _) => ColoredBox(color: context.tvBgColor),
                  errorWidget: (_, _, _) =>
                      ColoredBox(color: context.tvShadowColor(0.87)),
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

            SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 40,
                  vertical: 36,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildLeftSidebar(),

                    const SizedBox(width: 36),

                    Expanded(
                      child: FocusTraversalGroup(
                        policy: ReadingOrderTraversalPolicy(),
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
                                    color: context.tvTextSecondaryColor
                                        .withValues(alpha: 0.8),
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
                                        color: context.tvTextSecondaryColor
                                            .withValues(alpha: 0.8),
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 28),
                                _buildStatCounter(
                                  count: _detail.collectCount,
                                  label: '收藏',
                                ),
                                const SizedBox(width: 20),
                                _buildStatCounter(
                                  count: _detail.doingCount,
                                  label: '在看',
                                ),
                                const SizedBox(width: 20),
                                _buildStatCounter(
                                  count: _detail.wishCount,
                                  label: '想看',
                                ),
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
                                              color: context
                                                  .tvTextSecondaryColor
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
                                        _buildIconButton(
                                          icon: Icons.play_arrow_rounded,
                                          autofocus: true,
                                          onPressed: () =>
                                              NavigationService.toPlayback(
                                                context,
                                                _playbackRequest(),
                                              ),
                                        ),
                                        const SizedBox(width: 16),
                                        _buildIconButton(
                                          icon: Icons.grid_view_rounded,
                                          onPressed: _chooseEpisode,
                                        ),
                                        const SizedBox(width: 16),
                                        _buildIconButton(
                                          icon: Icons.open_in_new_rounded,
                                          onPressed: _selectSource,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),

                                const Spacer(),

                                _buildRightBottomPanel(),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 420),
            child: _buildTagsWall(),
          ),
        ),
        const SizedBox(width: 24),
        _buildScorePanel(),
      ],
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
