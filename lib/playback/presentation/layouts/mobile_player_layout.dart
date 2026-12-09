import 'package:flutter/material.dart';

import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/pages/anime_detail/bgm_detail_page.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/presentation/details/download_indicators.dart';
import 'package:baka/playback/presentation/details/video_detail_card.dart';
import 'package:baka/widgets/comment/comment_widget.dart';
import 'package:baka/widgets/common/retained_tab.dart';
import 'package:baka/widgets/common/tab_indicator.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';

class MobilePlayerLayout extends StatelessWidget {
  const MobilePlayerLayout({
    required this.session,
    required this.player,
    required this.tabs,
    required this.detailVisibility,
    required this.sortOrder,
    required this.followNotifier,
    required this.onFollow,
    required this.onSource,
    required this.onPickEpisode,
    this.onMark,
    super.key,
  });

  final PlaybackSession session;
  final Widget player;
  final TabController tabs;
  final ValueNotifier<bool> detailVisibility;
  final ValueNotifier<bool> sortOrder;
  final ValueNotifier<CollectionStatus?> followNotifier;
  final VoidCallback onFollow;
  final VoidCallback onSource;
  final void Function({bool downloadMode}) onPickEpisode;
  final ValueChanged<int>? onMark;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: detailVisibility,
      child: AspectRatio(aspectRatio: 16 / 9, child: player),
      builder: (context, showDetail, player) => PopScope(
        canPop: !showDetail,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) detailVisibility.value = false;
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                player!,
                Expanded(
                  child: ColoredBox(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: showDetail
                        ? _buildDetailPanel()
                        : _buildTabs(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDetailPanel() {
    // 贴文 content 中 `>` 之前是站点信息，之后才是简介。
    final raw = session.content.data['content'] as String?;
    final cut = raw?.indexOf('>') ?? -1;
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) > 300) {
          detailVisibility.value = false;
        }
      },
      child: BgmDetailPage(
        key: ValueKey(session.content.bgmInfo.subjectId),
        subjectId: session.content.bgmInfo.subjectId,
        title: session.content.title,
        imageUrl: session.content.coverImageUrl ?? '',
        fixedSummary: cut < 0 ? raw : raw!.substring(cut + 1).trim(),
        initialScore: session.content.bgmInfo.score,
        onClose: () => detailVisibility.value = false,
      ),
    );
  }

  Widget _buildTabs(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: TabBar(
                  tabAlignment: TabAlignment.start,
                  tabs: const [Text('选集'), Text('BAKA')],
                  controller: tabs,
                  labelPadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 6,
                  ),
                  isScrollable: true,
                  labelStyle: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                  unselectedLabelStyle: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.normal,
                  ),
                  indicator: ArcTabIndicator(color: primary),
                  dividerColor: Colors.transparent,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: () => onPickEpisode(downloadMode: true),
                icon: const Icon(Icons.download_rounded, size: 20),
                visualDensity: VisualDensity.compact,
                color: primary,
              ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: tabs,
            physics: const BouncingScrollPhysics(),
            children: [
              RetainedTab(child: _buildEpisodeTab(context)),
              _buildCommentTab(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCommentTab() {
    final postId = session.content.commentPostId;
    if (postId == null) return const Center(child: Text('此视频没有关联评论'));
    return EpisodeComments(
      postId: postId,
      episode: session.content.currentEpisodeInfo,
      onSeek: session.seekFromComment,
    );
  }

  Widget _buildEpisodeTab(BuildContext context) {
    final content = session.content;
    final wide =
        Instances.isDesktopPlatform || MediaQuery.sizeOf(context).width > 600;
    return ValueListenableBuilder<bool>(
      valueListenable: sortOrder,
      child: Column(
        children: [
          VideoDetailCard(
            content: content,
            followNotifier: followNotifier,
            onFollowPressed: onFollow,
            onShowDetail: () => detailVisibility.value = true,
            danmakuController: session.danmaku,
            onSourceTap: onSource,
            isSearching: session.isMatching,
          ),
          ActiveDownloadIndicator(
            taskIdPrefix: content.request.downloadTaskPrefix,
          ),
          BtProgressIndicator(torrent: content.torrent),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Divider(
              height: 1,
              color: Theme.of(context).dividerColor.withValues(alpha: 0.08),
            ),
          ),
        ],
      ),
      builder: (context, ascending, header) => CustomScrollView(
        physics: const ClampingScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: header),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            sliver: SliverToBoxAdapter(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '选集',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  buildEpisodeToolbar(
                    context: context,
                    sortAscending: ascending,
                    onSortDirectionChanged: () => sortOrder.value = !ascending,
                    onShowVideoList: onPickEpisode,
                    episodeCount: content.videoList.length,
                    updateTime: content.data['time'],
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            sliver: buildEpisodeList(
              content: content,
              wide: wide,
              ascending: ascending,
              onMark: onMark,
              onEpisodeChanged: session.switchEpisode,
            ),
          ),
        ],
      ),
    );
  }
}
