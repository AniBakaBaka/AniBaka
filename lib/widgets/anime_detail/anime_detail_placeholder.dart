import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/utils/json_values.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/utils/toast_utils.dart';

import 'dart:async';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:baka/widgets/common/scale_button.dart';

import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/anime_detail/character_detail_sheet.dart';
import 'package:baka/widgets/anime_detail/anime_detail_header.dart';
import 'package:baka/widgets/anime_detail/anime_detail_comments.dart';
import 'package:baka/widgets/anime_detail/anime_detail_related.dart';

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

  /// 播放按钮上的字，默认「开始观看」。
  final String searchLabel;

  const AnimeDetailPlaceholder({
    required this.data,
    this.heroTag,
    this.episodeIndex,
    this.onPickEpisode,
    this.onSearchTap,
    this.onRelatedTap,
    this.searchLabel = '开始观看',
    super.key,
  });

  @override
  State<AnimeDetailPlaceholder> createState() => _AnimeDetailPlaceholderState();
}

class _AnimeDetailPlaceholderState extends State<AnimeDetailPlaceholder> {
  late final _collections = AppScope.of(context).collections;
  int _loadGeneration = 0;
  late Future<AnimeCollection?> _collection;
  bool _isStatusUpdating = false;

  late BgmInfo _bgmInfo;
  Map<String, dynamic>? _detailData;
  Map<String, dynamic>? _anibakaData;
  AnimeDetailViewData? _cachedDetail;

  int? get _subjectId => _bgmInfo.subjectId;
  int? get _postId => toInt(widget.data['id']);
  int? get _validPostId => AnimeCollection.postIdFrom(widget.data);

  AnimeDetailViewData get _detail => _cachedDetail ??= AnimeDetailViewData.from(
    source: widget.data,
    bgmInfo: _bgmInfo,
    anibaka: _anibakaData,
    bgm: _detailData,
    heroTag: widget.heroTag,
  );

  @override
  void initState() {
    super.initState();
    _initializeData(BgmInfo.fromData(widget.data));
  }

  @override
  void didUpdateWidget(covariant AnimeDetailPlaceholder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) {
      _initializeData(BgmInfo.fromData(widget.data));
    } else if (widget.heroTag != oldWidget.heroTag) {
      _cachedDetail = null;
    }
  }

  void _initializeData(BgmInfo bgmInfo) {
    _loadGeneration++;
    _isStatusUpdating = false;
    final subjectId = bgmInfo.subjectId;
    _anibakaData = subjectId == null
        ? null
        : AniBakaApi.peekAnimeDetail(subjectId);
    _detailData =
        (widget.data['bgmDetailData'] as Map<String, dynamic>?) ??
        (subjectId == null ? null : peekBgmSubject(subjectId));
    _bgmInfo = bgmInfo;
    _cachedDetail = null;

    _collection = _loadInitialData(_loadGeneration)..ignore();
  }

  void _startWatching() {
    final request = PlaybackRequest.fromMap(
      widget.data,
      metadataUpdates: {
        'nsfw': _detail.nsfw,
        if (_subjectId != null) 'bgmId': _subjectId,
        if (_bgmInfo.score != null) 'score': _bgmInfo.score,
        if (_bgmInfo.imageUrl != null) 'bgmImageUrl': _bgmInfo.imageUrl,
        if (_detailData != null) 'bgmDetailData': _detailData,
        if (_detail.logoUrl.isNotEmpty) 'logoUrl': _detail.logoUrl,
      },
    );
    if (widget.episodeIndex case final index?) request.episodeIndex = index;
    NavigationService.toPlayback(context, request);
  }

  void _apply(int generation, VoidCallback update) {
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      update();
      _cachedDetail = null;
    });
  }

  Future<AnimeCollection?> _loadInitialData(int generation) async {
    var bgmId = _subjectId;
    if (bgmId == null) {
      try {
        final resolved = await resolveBgmSubject(
          title: widget.data['title'] as String? ?? '',
        );
        if (!mounted || generation != _loadGeneration) return null;
        if (resolved != null) {
          bgmId = resolved.subjectId;
          _apply(generation, () => _bgmInfo = resolved);
        }
      } catch (e) {
        if (!mounted || generation != _loadGeneration) return null;
        Log.w('Detail', '解析bgmId失败: $e');
      }
    }
    if (bgmId != null && _anibakaData == null) {
      unawaited(
        AniBakaApi.getAnimeDetail(bgmId).then((data) {
          if (data != null) _apply(generation, () => _anibakaData = data);
        }, onError: (Object e) => Log.w('Detail', '获取 AniBaka 详情失败: $e')),
      );
    }

    if (bgmId != null && _detailData == null) {
      unawaited(
        getBgmSubject(bgmId).then(
          (data) => _apply(generation, () => _detailData = data),
          onError: (Object e) => Log.w('Detail', '获取 BGM 条目失败: $e'),
        ),
      );
    }

    return _collections.find(bgmId: bgmId, postId: _validPostId);
  }

  Future<void> _editCollection(AsyncSnapshot<AnimeCollection?> snapshot) async {
    if (_isStatusUpdating) return;
    _isStatusUpdating = true;
    final generation = _loadGeneration;
    try {
      if (snapshot.hasError) {
        setState(() {
          _collection = _collections.find(
            bgmId: _subjectId,
            postId: _validPostId,
          )..ignore();
        });
        return;
      }
      final collection = snapshot.data;
      final current = CollectionStatus.fromValue(collection?.status);
      CollectionStatus? status = CollectionStatus.doing;
      if (collection != null) {
        final picked = await CollectionStatusSheet.show(
          context,
          currentStatus: current,
          canRemove: !_collections.isBangumiMode,
        );
        if (!mounted || generation != _loadGeneration || picked == null) return;
        status = picked.status;
        if (status == current) return;
      }

      if (status == null) {
        final removed = await _collections.delete(collection!);
        if (!mounted || generation != _loadGeneration || !removed) return;
        setState(() {
          _collection = Future.value();
        });
        showSnackBar('已取消收藏');
      } else {
        if (_validPostId == null && _subjectId == null) {
          showSnackBar('缺少条目标识，无法收藏', isError: true);
          return;
        }
        final result = await _collections.addOrUpdate(
          AnimeCollection(
            postId: _validPostId ?? collection?.postId,
            bgmId: _subjectId,
            status: status.value,
            nsfw: _detail.nsfw || (collection?.nsfw ?? false),
            postTitle: widget.data['title'] as String? ?? '',
            postCover: _detail.coverUrl,
            bgmImage: _bgmInfo.imageUrl,
            bgmTitle: _detail.bgmTitle,
          ),
          statusOnly: true,
        );
        if (!mounted || generation != _loadGeneration) return;
        setState(() {
          _collection = Future.value(result);
        });
        showSnackBar('已标记为「${status.label}」');
      }
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      Log.w('Detail', '更新收藏状态失败: $e');
      showSnackBar('操作失败: $e', isError: true);
    } finally {
      if (generation == _loadGeneration) _isStatusUpdating = false;
    }
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _textColor => _isDark ? Colors.white : Colors.black;
  Color get _subtitleColor =>
      _isDark ? Colors.white54 : const Color(0xFF8E8E93);
  Color get _cardColor =>
      _isDark ? Colors.white.withValues(alpha: 0.05) : const Color(0xFFF2F2F7);
  Color get _dividerColor => _isDark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.05);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: contentFilter,
    builder: (context, _) {
      if (contentFilter.value && _detail.nsfw) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('已隐藏 NSFW 内容')),
        );
      }
      final isWide = MediaQuery.sizeOf(context).width > 800;
      final theme = Theme.of(context);
      final platform = theme.platform;
      final useBackdrop =
          isWide &&
          (platform == TargetPlatform.windows ||
              platform == TargetPlatform.macOS ||
              platform == TargetPlatform.linux);
      final tabs = _buildTabs(isWide);
      final surfaceColor = theme.scaffoldBackgroundColor;

      return Scaffold(
        backgroundColor: surfaceColor,
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value: _isDark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: isWide ? 560 : 420,
                child: _AnimeDetailBackground(
                  url: useBackdrop ? _detail.backgroundUrl : _detail.coverUrl,
                  cacheWidth: isWide ? 1280 : 300,
                ),
              ),
              SafeArea(
                bottom: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1200),
                    child: DefaultTabController(
                      length: tabs.length,
                      child: NestedScrollView(
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        headerSliverBuilder: (context, innerBoxIsScrolled) {
                          final tabBar = TabBar(
                            isScrollable: true,
                            tabAlignment: TabAlignment.start,
                            labelColor: _textColor,
                            unselectedLabelColor: _subtitleColor,
                            indicatorColor: _textColor,
                            indicatorWeight: 3,
                            indicatorPadding: const EdgeInsets.only(top: 44),
                            labelPadding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            labelStyle: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0,
                            ),
                            unselectedLabelStyle: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0,
                            ),
                            dividerColor: Colors.transparent,
                            splashFactory: NoSplash.splashFactory,
                            overlayColor: const WidgetStatePropertyAll(
                              Colors.transparent,
                            ),
                            tabs: [for (final tab in tabs) Tab(text: tab.$1)],
                          );

                          return [
                            SliverAppBar(
                              backgroundColor: Colors.transparent,
                              elevation: 0,
                              pinned: false,
                              foregroundColor: Colors.white,
                              actions: [
                                if (widget.onPickEpisode != null)
                                  IconButton(
                                    tooltip: '选集',
                                    icon: const Icon(
                                      Icons.video_library_outlined,
                                    ),
                                    onPressed: widget.onPickEpisode,
                                  ),
                              ],
                              title: Text(
                                _detail.title,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 18,
                                  letterSpacing: -0.5,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                              sliver: SliverToBoxAdapter(
                                child: AnimeDetailHeader(
                                  key: ObjectKey(widget.data),
                                  detail: _detail,
                                  collection: _collection,
                                  onCollectionTap: _editCollection,
                                  onSearchTap:
                                      widget.onSearchTap ?? _startWatching,
                                  searchLabel: widget.searchLabel,
                                ),
                              ),
                            ),
                            PinnedHeaderSliver(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: surfaceColor,
                                  borderRadius: isWide
                                      ? const BorderRadius.vertical(
                                          top: Radius.circular(24),
                                        )
                                      : null,
                                  border: Border(
                                    bottom: BorderSide(
                                      color: _dividerColor,
                                      width: 0.5,
                                    ),
                                  ),
                                ),
                                child: tabBar,
                              ),
                            ),
                          ];
                        },
                        body: ColoredBox(
                          color: surfaceColor,
                          child: ScrollConfiguration(
                            behavior: ScrollConfiguration.of(
                              context,
                            ).copyWith(scrollbars: false),
                            child: TabBarView(
                              physics: const BouncingScrollPhysics(),
                              children: [
                                for (final tab in tabs)
                                  Builder(
                                    key: PageStorageKey((
                                      _postId,
                                      _subjectId,
                                      tab.$1,
                                    )),
                                    builder: tab.$2,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  List<(String title, WidgetBuilder builder)> _buildTabs(bool isWide) {
    final tabs = <(String title, WidgetBuilder builder)>[
      (
        '概览',
        (_) {
          final summary = _buildSummarySection(_detail.summary);
          return _wrapTabContent(
            isWide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 2, child: summary),
                      if (_detail.infobox.isNotEmpty) ...[
                        const SizedBox(width: 32),
                        Expanded(
                          flex: 1,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              vertical: 20,
                              horizontal: 16,
                            ),
                            decoration: BoxDecoration(
                              color: _cardColor,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 20),
                                  child: Text(
                                    '基本信息',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _buildInfoSection(preview: true),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      summary,
                      const SizedBox(height: 24),
                      _detail.genres.isEmpty
                          ? const SizedBox.shrink()
                          : _buildGenresSection(_detail.genres),
                    ],
                  ),
          );
        },
      ),
    ];

    tabs.add((
      '评论',
      (_) => _subjectId != null
          ? AnimeCommentsTab(subjectId: _subjectId!)
          : _buildEmptySection('暂无评论数据'),
    ));

    if (_detail.infobox.isNotEmpty) {
      tabs.add(('信息', (_) => _buildInfoSection()));
    }

    if (_detail.backdrops.isNotEmpty || _detail.posters.length > 1) {
      tabs.add(('图集', (_) => _buildGalleryTab()));
    }

    tabs.add((
      '角色',
      (_) => _subjectId == null
          ? _buildEmptySection('暂无角色信息')
          : CharactersSection(subjectId: _subjectId!),
    ));

    final subjectId = _subjectId;
    if (subjectId != null) {
      tabs.add((
        '相关',
        (_) => _wrapTabContent(
          AnimeDetailRelatedSection(
            subjectId: subjectId,
            onAnimeTap:
                widget.onRelatedTap ??
                (data) => NavigationService.toPlayback(
                  context,
                  PlaybackRequest.fromMap(data),
                ),
          ),
        ),
      ));
    }

    return tabs;
  }

  Widget _wrapTabContent(Widget child) {
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 16),
      child: child,
    );
  }

  Widget _buildEmptySection(String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Center(
        child: Text(message, style: TextStyle(color: _subtitleColor)),
      ),
    );
  }

  Widget _buildGenresSection(List<String> genres) {
    final cardColor = _cardColor;
    final genreStyle = TextStyle(
      color: _isDark ? Colors.white70 : const Color(0xFF3A3A3C),
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '分类',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: _textColor,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 10,
            children: [
              for (final genre in genres)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                  ),
                  child: Text(genre, style: genreStyle),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGalleryTab() {
    final backdrops = _detail.backdrops;
    final posters = _detail.posters;
    final imageWidth = MediaQuery.sizeOf(context).width > 800 ? 960 : 720;
    final sectionStyle = TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w800,
      color: _textColor,
      letterSpacing: -0.4,
    );

    return CustomScrollView(
      physics: const BouncingScrollPhysics(),
      slivers: [
        if (backdrops.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text('剧照 / 背景图', style: sectionStyle),
                  );
                }
                final url = backdrops[index - 1];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: CachedNetworkImage(
                        imageUrl: url,
                        fit: BoxFit.cover,
                        memCacheWidth: imageWidth,
                        placeholder: (context, url) => Container(
                          width: double.infinity,
                          height: double.infinity,
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                        ),
                        errorWidget: (context, url, error) =>
                            const SizedBox.shrink(),
                      ),
                    ),
                  ),
                );
              }, childCount: backdrops.length + 1),
            ),
          ),
        if (posters.length > 1)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              20,
              backdrops.isEmpty ? 16 : 8,
              20,
              24,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('海报', style: sectionStyle),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 220,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      itemExtent: 162,
                      itemCount: posters.length,
                      itemBuilder: (context, index) {
                        final url = posters[index];
                        return Align(
                          alignment: Alignment.centerLeft,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: CachedNetworkImage(
                              imageUrl: url,
                              width: 150,
                              height: 220,
                              fit: BoxFit.cover,
                              memCacheWidth: 400,
                              placeholder: (context, url) => Container(
                                width: 150,
                                height: 220,
                                color: Theme.of(
                                  context,
                                ).colorScheme.surfaceContainerHighest,
                              ),
                              errorWidget: (context, url, error) =>
                                  const SizedBox.shrink(),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildInfoSection({bool preview = false}) {
    final infobox = _detail.infobox;
    final labelStyle = TextStyle(
      color: _subtitleColor,
      fontSize: 14,
      fontWeight: FontWeight.w500,
      letterSpacing: 0,
    );
    final valueStyle = TextStyle(
      color: _textColor,
      fontSize: 14,
      height: 1.5,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.2,
    );
    final divider = Divider(
      color: _dividerColor,
      height: 1,
      thickness: 0.5,
      indent: 106,
    );
    Widget row(Map<String, dynamic> item) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(item['key'] as String, style: labelStyle),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(_formatInfoboxValue(item['value']), style: valueStyle),
          ),
        ],
      ),
    );
    if (preview) {
      return Column(
        children: [
          for (var i = 0; i < infobox.length && i < 30; i++) ...[
            if (i > 0) divider,
            row(infobox[i]),
          ],
        ],
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      itemCount: infobox.length,
      itemBuilder: (_, index) => row(infobox[index]),
      separatorBuilder: (_, _) => divider,
    );
  }

  Widget _buildSummarySection(String summary) {
    final externalLinks = _buildExternalLinks();
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '剧情简介',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: _textColor,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              summary,
              style: TextStyle(
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white.withValues(alpha: 0.8)
                    : const Color(0xFF3A3A3C),
                fontSize: 15,
                height: 1.65,
                letterSpacing: 0.2,
              ),
            ),
            if (externalLinks.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text(
                '外部链接',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: _textColor,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 10, runSpacing: 10, children: externalLinks),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _buildExternalLinks() {
    final bgmId = _subjectId ?? _detail.bgmId;
    final imdbId = _detail.imdbId;
    final tmdbId = _detail.tmdbId;
    final tvdbId = _detail.tvdbId;

    final links = <(String label, String url)>[];

    if (bgmId != null && bgmId > 0) {
      links.add(('Bangumi', 'https://bgm.tv/subject/$bgmId'));
    }

    if (imdbId != null && imdbId.isNotEmpty) {
      final formattedImdb = imdbId.startsWith('tt') ? imdbId : 'tt$imdbId';
      links.add(('IMDb', 'https://www.imdb.com/title/$formattedImdb/'));
    }

    if (tmdbId != null && tmdbId > 0) {
      links.add(('TMDB', 'https://www.themoviedb.org/tv/$tmdbId'));
    }

    if (tvdbId != null && tvdbId.isNotEmpty) {
      links.add(('TVDB', 'https://thetvdb.com/dereferer/series/$tvdbId'));
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF2C2C2E) : const Color(0xFFF2F2F7);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : const Color(0xFFE5E5EA);
    final textColor = isDark
        ? Colors.white.withValues(alpha: 0.9)
        : const Color(0xFF1C1C1E);
    final iconColor = isDark ? Colors.white70 : const Color(0xFF636366);

    return [
      for (final (label, url) in links)
        ScaleButton(
          onTap: () {
            HapticFeedback.lightImpact();
            unawaited(
              launchUrlString(url, mode: LaunchMode.externalApplication),
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_rounded, size: 16, color: iconColor),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: textColor,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  String _formatInfoboxValue(dynamic value) => value is String
      ? value
      : (value as List<dynamic>)
            .map((item) => (item as Map<String, dynamic>)['v'] as String)
            .join('、');
}

class _AnimeDetailBackground extends StatelessWidget {
  const _AnimeDetailBackground({required this.url, required this.cacheWidth});

  final String url;
  final int cacheWidth;

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return const SizedBox.shrink();

    final surface = Theme.of(context).scaffoldBackgroundColor;
    return RepaintBoundary(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              surface.withValues(alpha: 0.2),
              surface.withValues(alpha: 0.8),
              surface,
            ],
          ),
        ),
        child: Image(
          image: ResizeImage.resizeIfNeeded(
            cacheWidth,
            null,
            CachedNetworkImageProvider(url),
          ),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}
