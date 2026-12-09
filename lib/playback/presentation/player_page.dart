import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart' hide ContextExtensionss;

import 'package:baka/app/app_runtime.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/pages/source/ai_rule_authoring_page.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/layouts/mobile_player_layout.dart';
import 'package:baka/playback/presentation/layouts/tv_player_layout.dart';
import 'package:baka/playback/presentation/layouts/windows_player_layout.dart';
import 'package:baka/playback/presentation/panels/dlna_cast_panel.dart';
import 'package:baka/playback/presentation/panels/player_settings_page.dart';
import 'package:baka/playback/presentation/panels/watch_party_sheet.dart';
import 'package:baka/playback/presentation/player_view.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/anime_detail/collection_sheet.dart';
import 'package:baka/widgets/anime_detail/video_source_search_sheet.dart';
import 'package:baka/widgets/common/scale_button.dart';
import 'package:baka/widgets/episode/episode_list_dialog.dart';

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
  State<StatefulWidget> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _immersiveStatusBar = SystemUiOverlayStyle(
    statusBarColor: Colors.black,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
    systemStatusBarContrastEnforced: false,
  );

  late final _runtime = Get.find<AppRuntime>();
  late final PlaybackSession _session = _runtime.createPlayback(
    request: widget.request,
    posIndex: widget.posIndex,
    searchController: widget.searchController,
  );
  PlaybackContent get _content => _session.content;
  PlaybackController get ctr => _session.controller;
  late final TabController _tabs;
  final _followed = ValueNotifier<CollectionStatus?>(null);
  final _showDetail = ValueNotifier(false);
  final _sortAscending = ValueNotifier(true);
  bool _fullscreen = false;
  bool _darkTheme = false;

  /// 状态卡还开着时不再弹第二张；写入过程不拦下一次点击。
  bool _collectionSheetOpen = false;

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    WidgetsBinding.instance.addObserver(this);
    if (WidgetsBinding.instance.lifecycleState case final state?) {
      _session.handleLifecycleState(state);
    }
    _session.addListener(_refresh);
    unawaited(_loadFollowState());
    _session.start(autoMatch: widget.autoMatch);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _darkTheme = Theme.of(context).brightness == Brightness.dark;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _session.handleLifecycleState(state);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_refresh);
    unawaited(_runtime.closePlayback(_session));
    _tabs.dispose();
    _followed.dispose();
    _showDetail.dispose();
    _sortAscending.dispose();
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: _darkTheme
            ? Brightness.light
            : Brightness.dark,
        statusBarBrightness: _darkTheme ? Brightness.dark : Brightness.light,
        systemStatusBarContrastEnforced: false,
      ),
    );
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
      currentLineIndex: content.currUrl,
      currentSource: content.request.source,
      searchController: search,
    );
    if (!mounted || selection == null) return;
    await _session.selectSource(selection);
  }

  /// Episode picking and caching share one panel; only the mode differs.
  Future<void> _showEpisodePicker({bool downloadMode = false}) async {
    final content = _content;
    final request = content.request;
    final index = await showEpisodeListDialog(
      context: context,
      content: content,
      isFullScreen:
          _fullscreen && (downloadMode || !Instances.isDesktopPlatform),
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

  void _showWatchParty() => WatchPartySheet.show(context, _session.party);

  void _showSettings() => PlayerSettingsPage.show(context, ctr);

  Future<void> _loadFollowState() async {
    try {
      await _content.refreshCollection();
      if (mounted) _followed.value = _collectionStatus;
    } catch (error) {
      Log.w('Player', '读取追番状态失败: $error');
    }
  }

  CollectionStatus? get _collectionStatus =>
      CollectionStatus.fromValue(_content.collection?.status);

  Future<void> _showCollectionSheet() async {
    if (_collectionSheetOpen) return;
    _collectionSheetOpen = true;
    try {
      final current = _collectionStatus;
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

      final before = _followed.value;
      final task = _content.setCollectionStatus(status);
      if (mounted) _followed.value = _collectionStatus;
      try {
        await task;
        if (mounted) {
          _followed.value = _collectionStatus;
          showSnackBar(status == null ? '已取消收藏' : '已标记为「${status.label}」');
        }
      } catch (e) {
        if (mounted) {
          _followed.value = before;
          showSnackBar(e.toString(), isError: true);
        }
      }
    } finally {
      _collectionSheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_session.hidden) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('已隐藏 NSFW 内容')),
      );
    }
    final content = _content;
    if (content.isLocalSource) return _immersive(_buildLocalLayout());
    if (Instances.isTV) {
      return TvPlayerLayout(
        session: _session,
        onWatchPartyPressed: _showWatchParty,
        initialFailure: _session.failure == null ? null : _buildFailure(),
      );
    }
    if (Instances.isDesktopPlatform || context.isTablet) {
      return _immersive(
        WindowsPlayerLayout(
          session: _session,
          followNotifier: _followed,
          onSourceTap: _openSourceSheet,
          onSetEpisodeWatched: _session.quickMarkGrid
              ? _session.setEpisodeWatched
              : null,
          onCastPressed: _showCast,
          onWatchPartyPressed: _showWatchParty,
          onPickEpisode: _showEpisodePicker,
          onFullScreenChanged: (value) => _fullscreen = value,
          onDownloadPressed: () => _showEpisodePicker(downloadMode: true),
          onFollowPressed: _showCollectionSheet,
          onAiRepair: _openAiRepair,
          // 详情面板里改过追番状态的话，侧栏的追番胶囊要跟上。
          onDetailClosed: _loadFollowState,
        ),
      );
    }
    return _immersive(
      MobilePlayerLayout(
        session: _session,
        player: _buildMobilePlayer(),
        tabs: _tabs,
        detailVisibility: _showDetail,
        sortOrder: _sortAscending,
        followNotifier: _followed,
        onFollow: _showCollectionSheet,
        onSource: _openSourceSheet,
        onPickEpisode: _showEpisodePicker,
        onMark: _session.quickMarkGrid
            ? (i) => _session.setEpisodeWatched(i, !content.isEpisodeWatched(i))
            : null,
      ),
    );
  }

  Widget _immersive(Widget child) {
    if (Instances.isDesktopPlatform || Instances.isTV) return child;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _immersiveStatusBar,
      child: child,
    );
  }

  Widget _headerButtons(
    List<(IconData, VoidCallback)> buttons, {
    double spacing = 12,
    double end = 8,
  }) {
    return Padding(
      padding: EdgeInsets.only(right: end),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: spacing,
        children: [
          for (final (icon, onTap) in buttons)
            ScaleButton(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(icon, color: Colors.white, size: 20),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLocalLayout() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _session.hasOpenedMedia
          ? BakaPlayer(
              controller: ctr,
              full: true,
              danmakuEnabled: true,
              hasNextEpisode: _session.hasNextEpisode,
              onNextEpisode: _session.playNext,
              headerControl: _headerButtons(
                [
                  if (_content.videoList.length > 1)
                    (Icons.video_library_rounded, _showEpisodePicker),
                  (Icons.cast_connected_rounded, _showCast),
                  (Icons.more_horiz_rounded, _showSettings),
                ],
                spacing: 8,
                end: 16,
              ),
            )
          : Center(
              child: _session.failure == null
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Text('视频打开失败', style: TextStyle(color: Colors.white)),
            ),
    );
  }

  Widget _buildFailure() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
          const SizedBox(height: 8),
          Text(
            _session.failure?.message ?? '播放失败，请换源或使用 AI 修复',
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
        ],
      ),
    );
  }

  Widget _buildMobilePlayer() {
    if (_session.hasOpenedMedia) {
      return BakaPlayer(
        controller: ctr,
        canSearchSource: true,
        danmakuEnabled: true,
        headerControl: _headerButtons([
          (Icons.group_rounded, _showWatchParty),
          (Icons.cast_connected_rounded, _showCast),
          (Icons.more_horiz_rounded, _showSettings),
        ]),
        onPickEpisode: _showEpisodePicker,
        hasNextEpisode: _session.hasNextEpisode,
        onNextEpisode: _session.playNext,
        onFullScreenChanged: (value) => _fullscreen = value,
        showPlaybackError: _session.failure != null,
        onAiRepair: _openAiRepair,
      );
    }
    if (_session.failure != null) return _buildFailure();
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(
            width: 24,
            height: 24,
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
