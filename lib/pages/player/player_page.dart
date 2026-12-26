import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/features/cast/dlna_cast_panel.dart';
import 'package:baka/features/danmaku/danmaku_list_sheet.dart';
import 'package:baka/features/enhancement/enhancement_player_buttons.dart';
import 'package:baka/features/watch_party/watch_party_sheet.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/pages/anime_detail/bgm_detail_page.dart';
import 'package:baka/pages/player/tv_player_layout.dart';
import 'package:baka/pages/player/windows_player_layout.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/pages/source/ai_rule_authoring_page.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/session/playback_content.dart';
import 'package:baka/playback/session/playback_session.dart';
import 'package:baka/playback/ui/details/download_indicators.dart';
import 'package:baka/playback/ui/details/video_detail_card.dart';
import 'package:baka/playback/ui/panels/player_settings_page.dart';
import 'package:baka/playback/ui/player_scope.dart';
import 'package:baka/playback/ui/player_view.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/comment/comment_widget.dart';
import 'package:baka/widgets/common/retained_tab.dart';
import 'package:baka/widgets/common/scale_button.dart';
import 'package:baka/widgets/episode/episode_list_dialog.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/widgets/source/video_source_search_sheet.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    required this.request,
    super.key,
    this.posIndex,
    this.autoMatch = false,
    this.searchController,
  });

  final PlaybackRequest request;
  final int? posIndex;
  final bool autoMatch;

  /// The player owns the search that produced this request.
  final VideoSourceSearchController? searchController;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  static const _immersiveStatusBar = SystemUiOverlayStyle(
    statusBarColor: Colors.black,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemStatusBarContrastEnforced: false,
  );

  late final _runtime = AppScope.of(context);
  late final PlaybackSession _session = _runtime.createPlayback(
    request: widget.request,
    posIndex: widget.posIndex,
    searchController: widget.searchController,
  );
  PlaybackContent get _content => _session.content;
  PlaybackController get ctr => _session.controller;
  bool _sortAscending = true;
  SystemUiOverlayStyle? _appOverlayStyle;

  /// 状态卡还开着时不再弹第二张；写入过程不拦下一次点击。
  bool _collectionSheetOpen = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFollowState());
    _session.start(autoMatch: widget.autoMatch);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _appOverlayStyle = Theme.of(context).appBarTheme.systemOverlayStyle;
  }

  @override
  void dispose() {
    unawaited(_runtime.closePlayback(_session));
    if (_appOverlayStyle case final style?) {
      SystemChrome.setSystemUIOverlayStyle(
        style.copyWith(systemStatusBarContrastEnforced: false),
      );
    }
    super.dispose();
  }

  Future<void> _openAiRepair() async {
    final failure = _session.failure;
    if (failure == null || Instances.isTV) return;
    await _content.sources.init();
    final key = failure.sourceKey;
    final config = _content.sources.catalog.sourceForKey(key);
    if (!mounted) return;
    final repairing = config != null;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AiRuleAuthoringPage(
          source: config,
          keyword: failure.title,
          seriesId: failure.seriesId,
          episodeId: failure.episodeId,
          failureMessage: failure.message,
        ),
      ),
    );
    if (!mounted || saved != true) return;
    _session.clearFailure();
    if (repairing) {
      await _session.reopen();
    } else {
      await _openSourceSheet();
    }
  }

  Future<void> _openSourceSheet() async {
    final content = _content;
    if (content.isLocalSource) return;
    final seedData = content.detailData;
    final search = _session.manualSearch
      ..targetEpisodeNumber = content.currentEpisodeNumber;
    final selection = await VideoSourceSearchSheet.show(
      context,
      seedData: seedData,
      currentEpisodeIndex: content.currPlayIndex,
      currentEpisodeTitle: content.currentEpisodeInfo.title,
      currentLineIndex: content.currUrl,
      currentSource: content.request.source,
      searchController: search,
    );
    if (!mounted || selection == null) return;
    await _session.selectSource(selection);
  }

  /// Episode picking and caching share one panel; only the mode differs.
  Future<void> _showEpisodePicker({
    bool downloadMode = false,
    bool fullscreen = false,
  }) async {
    final content = _content;
    final request = content.request;
    final index = await showEpisodeListDialog(
      context: context,
      content: content,
      isFullScreen:
          fullscreen && (downloadMode || !Instances.isDesktopPlatform),
      startInDownloadMode: downloadMode,
      onLineChanged: _session.changeLine,
      onSetEpisodeWatched: _session.quickMarkGrid
          ? _session.setEpisodeWatched
          : null,
    );
    if (mounted && index != null && identical(request, content.request)) {
      await _session.switchEpisode(index);
    }
  }

  void _showCast() {
    if (_session.castUrl.isEmpty && !_session.cast.connected) {
      showSnackBar('无法获取视频地址，无法投屏');
      return;
    }
    DlnaCastPanel.show(context, _session.cast, url: () => _session.castUrl);
  }

  void _showWatchParty() => WatchPartySheet.show(
    context,
    _session.party,
    avatarUrl: _runtime.profile.avatarUrl,
  );

  void _showSettings() => PlayerSettingsPage.show(
    context,
    ctr,
    overlay: _session.overlay,
    skips: _session.skips,
  );

  void _searchSource() {
    final title = ctr.mediaInfo.value.title;
    if (title.isEmpty) return;
    NavigationService.toSearch(
      context,
      keyword: title,
      initialSource: AnimeSearchController.aggregateSourceIndex,
    );
  }

  Future<void> _loadFollowState() async {
    try {
      await _content.refreshCollection();
    } catch (error) {
      Log.w('Player', '读取追番状态失败: $error');
    }
  }

  Future<void> _showCollectionSheet() async {
    if (_collectionSheetOpen) return;
    _collectionSheetOpen = true;
    try {
      final current = _content.collectionStatus;
      final wide = MediaQuery.sizeOf(context).width >= 700;
      HapticFeedback.selectionClick();
      final request = _content.request;
      final picked = await CollectionStatusSheet.show(
        context,
        currentStatus: current,
        canRemove: !_content.collections.isBangumiMode,
        constraints: wide ? const BoxConstraints(maxWidth: 460) : null,
      );
      if (!mounted || picked == null || !identical(request, _content.request)) {
        return;
      }
      final status = picked.status;
      if (status == current) {
        showSnackBar(current == null ? '还没有收藏' : '已经是「${current.label}」了');
        return;
      }

      await _content.setCollectionStatus(status);
      if (mounted) {
        showSnackBar(status == null ? '已取消收藏' : '已标记为「${status.label}」');
      }
    } catch (e) {
      if (mounted) showSnackBar(e.toString(), isError: true);
    } finally {
      _collectionSheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) => PlayerScope(
    session: _session,
    child: ListenableBuilder(
      listenable: _session,
      child: Instances.isDesktopPlatform || Instances.isTV || context.isTablet
          ? null
          : _mobileTabBar(context),
      builder: (context, tabBar) {
        final layout = _buildLayout(context, tabBar);
        return Instances.isDesktopPlatform || Instances.isTV || _session.hidden
            ? layout
            : AnnotatedRegion<SystemUiOverlayStyle>(
                value: _immersiveStatusBar,
                child: layout,
              );
      },
    ),
  );

  Widget _buildLayout(BuildContext context, Widget? mobileTabBar) {
    if (_session.hidden) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('已隐藏 NSFW 内容')),
      );
    }
    final content = _content;
    if (content.isLocalSource) {
      return Scaffold(backgroundColor: Colors.black, body: _buildPlayer());
    }
    if (Instances.isTV) {
      return TvPlayerLayout(
        session: _session,
        onWatchPartyPressed: _showWatchParty,
        initialFailure: _session.failure == null
            ? null
            : _buildPlaybackStatus(),
      );
    }
    final postId = content.commentPostId;
    final comments = postId == null
        ? null
        : EpisodeComments(
            postId: postId,
            episode: content.currentEpisodeInfo,
            onSeek: _session.seekFromComment,
          );
    if (mobileTabBar == null) {
      return WindowsPlayerLayout(
        session: _session,
        comments: comments,
        onSourceTap: _openSourceSheet,
        onCastPressed: _showCast,
        onWatchPartyPressed: _showWatchParty,
        onPickEpisode: _showEpisodePicker,
        onFollowPressed: _showCollectionSheet,
        onSearchSource: _searchSource,
        playbackStatus: !_session.hasOpenedMedia || _session.failure != null
            ? _buildPlaybackStatus()
            : null,
        // 详情面板里改过追番状态的话，侧栏的追番胶囊要跟上。
        onDetailClosed: _loadFollowState,
      );
    }
    return Material(
      color: Colors.black,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AspectRatio(aspectRatio: 16 / 9, child: _buildPlayer()),
            Expanded(
              // Keep the inline panels below the video.
              child: DefaultTabController(
                length: 2,
                child: Scaffold(
                  body: Column(
                    children: [
                      mobileTabBar,
                      Expanded(
                        child: SelectionArea(
                          child: TabBarView(
                            physics: const BouncingScrollPhysics(),
                            children: [
                              RetainedTab(
                                child: Builder(builder: _buildEpisodeTab),
                              ),
                              comments ??
                                  const Center(child: Text('此视频没有关联评论')),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showMobilePanel(
    BuildContext panel,
    Widget Function(VoidCallback close) buildPanel,
  ) {
    late final PersistentBottomSheetController sheet;
    sheet = Scaffold.of(panel).showBottomSheet(
      (_) => GestureDetector(
        onHorizontalDragEnd: (details) {
          if ((details.primaryVelocity ?? 0) > 300) sheet.close();
        },
        child: ListenableBuilder(
          listenable: _session,
          builder: (_, _) => buildPanel(sheet.close),
        ),
      ),
      constraints: const BoxConstraints.expand(),
      shape: const RoundedRectangleBorder(),
      enableDrag: false,
      showDragHandle: false,
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(panel)
          ? AnimationStyle.noAnimation
          : null,
    );
  }

  Widget _buildDetailPanel(VoidCallback close) {
    // 贴文 content 中 `>` 之前是站点信息，之后才是简介。
    final raw = _content.data['content'] as String?;
    final cut = raw?.indexOf('>') ?? -1;
    return BgmDetailPage(
      key: ValueKey(_content.bgmInfo.subjectId),
      subjectId: _content.bgmInfo.subjectId,
      title: _content.title,
      imageUrl: _content.coverImageUrl ?? '',
      fixedSummary: cut < 0 ? raw : raw!.substring(cut + 1).trim(),
      initialScore: _content.bgmInfo.score,
      onClose: close,
    );
  }

  Widget _buildDanmakuPanel(VoidCallback close) => DanmakuListSheet(
    key: ValueKey((_content.request, _content.currPlayIndex)),
    controller: _session.danmaku,
    defaultTitle: _content.title,
    defaultEpisode: _content.currentEpisodeNumber,
    onClose: close,
  );

  Widget _mobileTabBar(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
      child: Row(
        children: [
          Expanded(
            child: TabBar(
              tabAlignment: TabAlignment.start,
              tabs: const [Text('选集'), Text('BAKA')],
              labelPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 4,
              ),
              isScrollable: true,
              labelStyle: theme.textTheme.titleMedium?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
              unselectedLabelStyle: theme.textTheme.titleMedium?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.normal,
              ),
              indicatorColor: primary,
              dividerColor: Colors.transparent,
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            onPressed: () => _showEpisodePicker(downloadMode: true),
            icon: const Icon(Icons.download_rounded, size: 20),
            visualDensity: VisualDensity.compact,
            color: primary,
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodeTab(BuildContext context) {
    final content = _content;
    final wide = MediaQuery.sizeOf(context).width > 600;
    final header = Column(
      children: [
        VideoDetailCard(
          content: content,
          onFollowPressed: _showCollectionSheet,
          onShowDetail: () => _showMobilePanel(context, _buildDetailPanel),
          onShowDanmaku: () => _showMobilePanel(context, _buildDanmakuPanel),
          danmakuController: _session.danmaku,
          onSourceTap: _openSourceSheet,
          isSearching: _session.isMatching,
        ),
        ActiveDownloadIndicator(
          taskIdPrefix: content.request.downloadTaskPrefix,
        ),
        BtProgressIndicator(torrent: content.torrent),
        Divider(
          height: 1,
          indent: 16,
          endIndent: 16,
          color: Theme.of(context).dividerColor.withValues(alpha: 0.08),
        ),
      ],
    );
    return StatefulBuilder(
      builder: (context, setSortState) => CustomScrollView(
        physics: const ClampingScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: header),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
            sliver: SliverToBoxAdapter(
              child: buildEpisodeToolbar(
                context: context,
                sortAscending: _sortAscending,
                onSortDirectionChanged: () =>
                    setSortState(() => _sortAscending = !_sortAscending),
                onShowVideoList: _showEpisodePicker,
                episodeCount: content.videoList.length,
                updateTime: content.data['time'],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: buildEpisodeList(
              content: content,
              wide: wide,
              ascending: _sortAscending,
              onMark: _session.quickMarkGrid
                  ? (i) => _session.setEpisodeWatched(
                      i,
                      !content.isEpisodeWatched(i),
                    )
                  : null,
              onEpisodeChanged: _session.switchEpisode,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayer() {
    final local = _content.isLocalSource;
    if (!_session.hasOpenedMedia) {
      if (!local) return _buildPlaybackStatus();
      return Center(
        child: _session.failure == null
            ? const CircularProgressIndicator(color: Colors.white)
            : const Text('视频打开失败', style: TextStyle(color: Colors.white)),
      );
    }
    Widget button(IconData icon, VoidCallback onTap) => ScaleButton(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
    return BakaPlayer(
      controller: ctr,
      overlay: _session.overlay,
      danmaku: _session.danmaku,
      skips: _session.skips,
      full: local,
      onSearchSource: local ? null : _searchSource,
      bottomActionsBuilder:
          (
            context, {
            required isWide,
            required isFullscreen,
            required captureFrame,
          }) => buildEnhancementPlayerButtons(
            context,
            controller: ctr,
            animeJaNai: _session.animeJaNai,
            isWide: isWide,
            isFullscreen: isFullscreen,
            captureFrame: captureFrame,
          ),
      onNextEpisode: _session.nextEpisodeAction,
      onPickEpisode: local ? null : _showEpisodePicker,
      showPlaybackError: local || _session.failure != null,
      onAiRepair: local ? null : _openAiRepair,
      headerControl: Padding(
        padding: EdgeInsets.only(right: local ? 16 : 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: local ? 8 : 12,
          children: [
            if (!local)
              button(Icons.group_rounded, _showWatchParty)
            else if (_content.videoList.length > 1)
              button(Icons.video_library_rounded, _showEpisodePicker),
            button(Icons.cast_connected_rounded, _showCast),
            button(Icons.more_horiz_rounded, _showSettings),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaybackStatus() {
    final failure = _session.failure;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: failure != null
            ? [
                const Icon(
                  Icons.error_outline_rounded,
                  color: Colors.redAccent,
                ),
                const SizedBox(height: 8),
                Text(
                  failure.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _openSourceSheet,
                      child: const Text('手动换源'),
                    ),
                    FilledButton.icon(
                      onPressed: _openAiRepair,
                      icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                      label: const Text('AI 修复'),
                    ),
                  ],
                ),
              ]
            : [
                const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _session.isMatching ? '正在自动匹配源中...' : '正在加载播放器...',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
      ),
    );
  }
}
