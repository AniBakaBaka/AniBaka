import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/app/navigation.dart';
import 'package:baka/features/enhancement/enhancement_player_buttons.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/playback/session/playback_session.dart';
import 'package:baka/playback/ui/panels/player_settings_page.dart';
import 'package:baka/playback/ui/player_view.dart';
import 'package:baka/services/torrent/torrent_engine.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/anime_detail/anime_detail_placeholder.dart';
import 'package:baka/widgets/common/desktop_player_colors.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';
import 'package:baka/widgets/common/retained_tab.dart';
import 'package:baka/widgets/platform/windows/windows_episode_list.dart';
import 'package:baka/widgets/platform/windows/windows_title_bar.dart';

class WindowsPlayerLayout extends StatefulWidget {
  final PlaybackSession session;
  final Widget? comments;
  final VoidCallback onSourceTap;
  final VoidCallback onCastPressed;
  final VoidCallback onWatchPartyPressed;
  final void Function({bool downloadMode, bool fullscreen}) onPickEpisode;
  final VoidCallback onFollowPressed;
  final VoidCallback? onSearchSource;
  final Widget? playbackStatus;

  /// 番剧详情面板关掉以后调用；面板里可能改过追番状态。
  final VoidCallback? onDetailClosed;

  const WindowsPlayerLayout({
    required this.session,
    required this.comments,
    required this.onSourceTap,
    required this.onCastPressed,
    required this.onWatchPartyPressed,
    required this.onPickEpisode,
    required this.onFollowPressed,
    this.onSearchSource,
    this.playbackStatus,
    this.onDetailClosed,
    super.key,
  });

  @override
  State<WindowsPlayerLayout> createState() => _WindowsPlayerLayoutState();
}

class _WindowsPlayerLayoutState extends State<WindowsPlayerLayout> {
  bool _showSidebar = true;
  bool _isFullScreen = false;
  bool get _buttonsOverVideo =>
      Platform.isWindows && !_isFullScreen && !_showSidebar;
  static const _windowButtons = WindowsTitleBar(
    backgroundColor: Colors.transparent,
    foregroundColor: Colors.white70,
  );

  Future<void> _showDetail() async {
    final size = MediaQuery.sizeOf(context);
    final action = await showModalBottomSheet<VoidCallback>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      clipBehavior: Clip.antiAlias,
      constraints: BoxConstraints(maxWidth: size.width * 0.8),
      builder: (sheetContext) {
        final navigator = Navigator.of(sheetContext);
        return SizedBox(
          height: size.height * 0.75,
          child: AnimeDetailPlaceholder(
            data: widget.session.content.detailData,
            onPickEpisode: () => navigator.pop(widget.onPickEpisode),
            onSearchTap: () => navigator.pop(widget.onSourceTap),
            searchLabel: '切换播放源',
            onRelatedTap: (data) => navigator.pop<VoidCallback>(() {
              NavigationService.toPlayback(
                context,
                PlaybackRequest.fromMap(data),
                popFirst: true,
              );
            }),
          ),
        );
      },
    );
    if (!mounted) return;
    widget.onDetailClosed?.call();
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final shouldShowSidebar = _showSidebar && !_isFullScreen;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Row(
        children: [
          Expanded(child: _buildPlayerArea(context)),
          Visibility(
            visible: shouldShowSidebar,
            maintainState: true,
            child: _buildSidebar(),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerArea(BuildContext context) {
    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.session.hasOpenedMedia)
            BakaPlayer(
              controller: widget.session.controller,
              overlay: widget.session.overlay,
              danmaku: widget.session.danmaku,
              skips: widget.session.skips,
              onSearchSource: widget.onSearchSource,
              bottomActionsBuilder:
                  (
                    context, {
                    required isWide,
                    required isFullscreen,
                    required captureFrame,
                  }) => buildEnhancementPlayerButtons(
                    context,
                    controller: widget.session.controller,
                    animeJaNai: widget.session.animeJaNai,
                    isWide: isWide,
                    isFullscreen: isFullscreen,
                    captureFrame: captureFrame,
                  ),
              headerControl: _buildHeaderControls(context),
              headerTopInset: _buttonsOverVideo ? WindowsTitleBar.height : 0,
              full: false,
              onPickEpisode: widget.onPickEpisode,
              onNextEpisode: widget.session.nextEpisodeAction,
              onFullScreenChanged: (full) =>
                  setState(() => _isFullScreen = full),
              showPlaybackError: false,
            ),
          if (widget.playbackStatus case final status?)
            _buildPlaybackStatus(context, status),
          if (_buttonsOverVideo)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IconTheme.merge(
                data: const IconThemeData(
                  shadows: [
                    Shadow(
                      color: Colors.black,
                      blurRadius: 3,
                      offset: Offset(0, 1),
                    ),
                  ],
                ),
                child: const WindowsTitleBar(
                  backgroundColor: Colors.transparent,
                  foregroundColor: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTopHeaderBar(BuildContext context) {
    final title = widget.session.content.title;

    return Container(
      padding: EdgeInsets.fromLTRB(
        14,
        10 + (_buttonsOverVideo ? WindowsTitleBar.height : 0),
        14,
        10,
      ),
      color: Colors.black54,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
              size: 18,
            ),
            onPressed: () => Navigator.of(context).pop(),
            tooltip: '返回',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          _buildNetworkSpeedBadge(),
          _buildSidebarButton(),
        ],
      ),
    );
  }

  Widget _buildHeaderControls(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildNetworkSpeedBadge(),
        _buildHeaderIconButton(
          icon: Icons.group_rounded,
          tooltip: '一起看',
          onTap: widget.onWatchPartyPressed,
        ),
        _buildHeaderIconButton(
          icon: Icons.cast_connected_rounded,
          tooltip: '投屏',
          onTap: widget.onCastPressed,
        ),
        _buildSidebarButton(),
        _buildHeaderIconButton(
          icon: Icons.settings_outlined,
          tooltip: '播放设置',
          onTap: () => PlayerSettingsPage.show(
            context,
            widget.session.controller,
            overlay: widget.session.overlay,
            skips: widget.session.skips,
          ),
        ),
      ],
    );
  }

  Widget _buildSidebarButton() => _buildHeaderIconButton(
    icon: _showSidebar
        ? Icons.splitscreen_rounded
        : Icons.view_sidebar_outlined,
    tooltip: _showSidebar ? '隐藏侧边栏' : '显示侧边栏',
    isActive: _showSidebar,
    onTap: () => setState(() => _showSidebar = !_showSidebar),
  );

  Widget _buildNetworkSpeedBadge() {
    final torrent = widget.session.content.torrent;
    final primaryColor = Theme.of(context).colorScheme.primary;

    return ValueListenableBuilder<TorrentStats?>(
      valueListenable: torrent.statsNotifier,
      builder: (context, stats, _) {
        final speed = stats?.downloadSpeed ?? 0.0;
        if (speed <= 0) return const SizedBox.shrink();
        final speedText = formatBytesPerSecond(speed);

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.arrow_downward_rounded, size: 13, color: primaryColor),
              const SizedBox(width: 2),
              Text(
                speedText,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: primaryColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeaderIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool isActive = false,
  }) {
    return PlatformTooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            icon,
            size: 19,
            color: isActive ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }

  Widget _buildPlaybackStatus(BuildContext context, Widget status) {
    // 加载与失败状态的退出通道：Esc 返回。
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).maybePop();
        },
      },
      child: Focus(
        autofocus: true,
        child: Container(
          color: Colors.black,
          child: Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _buildTopHeaderBar(context),
              ),
              status,
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar() {
    return Container(
      width: 380,
      decoration: const BoxDecoration(
        color: DesktopPlayerColors.sidebar,
        border: Border(left: BorderSide(color: DesktopPlayerColors.border)),
      ),
      child: DefaultTabController(
        length: 2,
        animationDuration: Duration.zero,
        child: Column(
          children: [
            if (Platform.isWindows && !_isFullScreen && _showSidebar)
              _windowButtons,
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: DesktopPlayerColors.tabTrack,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: TabBar(
                  labelColor: Colors.white,
                  unselectedLabelColor: Colors.white60,
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: DesktopPlayerColors.activeTab,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  tabs: const [
                    Tab(text: '简介', height: 36),
                    Tab(text: '互动评论', height: 36),
                  ],
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  RetainedTab(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: WindowsEpisodeList(
                        content: widget.session.content,
                        onEpisodeSelected: widget.session.switchEpisode,
                        onDetailTap: _showDetail,
                        onSetEpisodeWatched: widget.session.quickMarkGrid
                            ? widget.session.setEpisodeWatched
                            : null,
                        onDownloadPressed: () => widget.onPickEpisode(
                          downloadMode: true,
                          fullscreen: _isFullScreen,
                        ),
                        onUrlChanged: widget.session.changeLine,
                        onFollowPressed: widget.onFollowPressed,
                        onSourceTap: widget.onSourceTap,
                        isSearching: widget.session.isMatching,
                        danmakuController: widget.session.danmaku,
                      ),
                    ),
                  ),
                  Builder(builder: _buildCommentTab),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCommentTab(BuildContext context) {
    final comments = widget.comments;
    if (comments == null) {
      return const Center(
        child: Text('此视频没有关联评论', style: TextStyle(color: Colors.white54)),
      );
    }
    final theme = Theme.of(context);
    return Theme(
      key: const ValueKey('comment_tab'),
      data: ThemeData.dark().copyWith(
        textTheme: theme.textTheme.apply(
          bodyColor: Colors.white,
          displayColor: Colors.white,
        ),
        scaffoldBackgroundColor: DesktopPlayerColors.sidebar,
        colorScheme: ColorScheme.dark(
          primary: theme.colorScheme.primary,
          surface: const Color(0xFF1E1E22),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: SelectionArea(child: comments),
      ),
    );
  }
}
