import 'dart:math' as math;

import 'package:baka/instance.dart';
import 'package:baka/models/anime_detail_view_data.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/matching/source_probe_pool.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/anime_detail/anime_detail_header.dart';
import 'package:baka/widgets/anime_detail/detail_dynamic_theme.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/source/source_route_card.dart';
import 'package:baka/widgets/source/source_search_header.dart';
import 'package:baka/widgets/source/source_search_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 详情页和播放器共用的换源入口，搜索任务由调用方持有。
class VideoSourceSearchSheet extends StatefulWidget {
  const VideoSourceSearchSheet._({
    required this.seedData,
    required this.searchController,
    required this.currentEpisodeIndex,
    required this.currentEpisodeTitle,
    required this.currentLineIndex,
    required this.currentSource,
    required this.detail,
    required this.bottomSheet,
    required this.background,
  });

  final Map<String, dynamic> seedData;
  final VideoSourceSearchController searchController;
  final int currentEpisodeIndex, currentLineIndex;
  final String? currentEpisodeTitle;
  final String? currentSource;
  final AnimeDetailViewData? detail;
  final bool bottomSheet;
  final String background;

  static Future<PlaybackRequest?> show(
    BuildContext context, {
    required Map<String, dynamic> seedData,
    required VideoSourceSearchController searchController,
    int currentEpisodeIndex = 0,
    String? currentEpisodeTitle,
    int currentLineIndex = 1,
    String? currentSource,
    AnimeDetailViewData? detail,
  }) {
    final size = MediaQuery.sizeOf(context);
    final tv = Instances.isTV;
    final dialog = tv || (size.width >= 800 && size.height >= 480);
    final motion = MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Duration(milliseconds: 220),
            reverseDuration: Duration(milliseconds: 170),
          );
    final background =
        detail?.backgroundUrl ?? resolveCoverImage(seedData) ?? '';
    final panel = VideoSourceSearchSheet._(
      seedData: seedData,
      searchController: searchController,
      currentEpisodeIndex: currentEpisodeIndex,
      currentEpisodeTitle: currentEpisodeTitle,
      currentLineIndex: currentLineIndex,
      currentSource: currentSource,
      detail: detail,
      bottomSheet: !dialog,
      background: background,
    );
    if (dialog) {
      return showDialog<PlaybackRequest>(
        context: context,
        animationStyle: motion,
        builder: (_) => Dialog(
          insetPadding: EdgeInsets.all(tv ? 24 : 32),
          constraints: BoxConstraints(
            maxWidth: tv ? 1160 : 980,
            maxHeight: tv ? 860 : 760,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          clipBehavior: Clip.antiAlias,
          child: DetailDynamicTheme(imageUrl: background, child: panel),
        ),
      );
    }
    return showModalBottomSheet<PlaybackRequest>(
      context: context,
      sheetAnimationStyle: motion,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (_) => DetailDynamicTheme(imageUrl: background, child: panel),
    );
  }

  @override
  State<VideoSourceSearchSheet> createState() => _VideoSourceSearchSheetState();
}

class _VideoSourceSearchSheetState extends State<VideoSourceSearchSheet> {
  static const _handleHeight = 12.0;
  VideoSourceSearchController get _controller => widget.searchController;
  final _scroll = ScrollController();
  double? _resultsHeight;
  String? _filter;
  ModalRoute<dynamic>? _route;

  late final _bgm = widget.seedData['bgmDetailData'] as Map?;
  late final _total = [
    widget.detail?.episodeCount,
    toInt(_bgm?['eps']),
    toInt(_bgm?['total_episodes']),
    toInt(widget.seedData['eps']),
  ].nonNulls.where((count) => count > 0).firstOrNull;

  late final _cover = trimmed(widget.detail?.coverUrl) ?? resolveCoverImage(widget.seedData);
  late final _mobileCover = () {
    final id = widget.detail?.bgmId ?? BgmInfo.fromData(widget.seedData).subjectId;
    return _cover ??
        trimmed(widget.seedData['bgmThumbnailUrl']) ??
        trimmed((_bgm?['images'] as Map?)?['common']) ??
        (id != null && id > 0 ? BgmUtils.bgmCoverProxyUrl(id) : null);
  }();

  @override
  void initState() {
    super.initState();
    if (_controller.results.isEmpty && !_controller.isSearching) {
      _controller.startSearch();
    }
    _controller.addListener(_onChange);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.isCurrent == true) _syncRoutes();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _scroll.dispose();
    super.dispose();
  }

  void _syncRoutes() => _controller.updateSwitchRoutes(
    episodeIndex: widget.currentEpisodeIndex,
    preferredLine: widget.currentLineIndex,
    currentSource: widget.currentSource,
    sourceFilter: _filter,
  );

  void _onChange() {
    if (_route?.isCurrent != true) return;
    setState(_syncRoutes);
  }

  void _select(SourceProbeState origin, {int? lineIndex}) {
    HapticFeedback.selectionClick();
    _controller.selectManually(
      origin,
      closed: _route!.popped,
      lineIndex: lineIndex,
      accept: (request) {
        if (!mounted || _route?.isCurrent != true) return false;
        if (request == null) {
          showAppInfoDialog(
            context,
            title: '线路解析失败',
            content: '请重试或选择其他来源和线路。',
          );
          return false;
        }
        Navigator.pop(context, request);
        return true;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget panel(ScrollController scroll) => Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, box) => _panel(context, box, scroll),
        ),
      ),
    );
    if (!widget.bottomSheet) return panel(_scroll);

    return LayoutBuilder(
      builder: (context, box) {
        final height = box.maxHeight;
        final bottom = MediaQuery.paddingOf(context).bottom;
        final content = _resultsHeight;
        final maxSize =
            content == null || box.maxWidth >= SourceSearchStyle.wideBreakpoint
            ? .96
            : math.min(.96, (content + _handleHeight + bottom) / height);
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: height < 500 ? maxSize : math.min(.88, maxSize),
          minChildSize: math.min(.5, maxSize * .65),
          maxChildSize: maxSize,
          builder: (_, scroll) => ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            child: panel(scroll),
          ),
        );
      },
    );
  }

  // 短列表按实际高度收起，线路合并、筛选或文字换行后也会重新测量。
  bool _measureResults(ScrollMetricsNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    // 长列表滚动时总长度是估算值，超过一屏的变化无需重建面板。
    final height = math.min(
      notification.metrics.extentTotal.ceilToDouble(),
      MediaQuery.sizeOf(context).height,
    );
    if (height != _resultsHeight) setState(() => _resultsHeight = height);
    return false;
  }

  Widget _panel(
    BuildContext context,
    BoxConstraints box,
    ScrollController scroll,
  ) {
    final p = SourceSearchStyle(context, box, _controller.sourceVisualFor);
    final wide = p.wide;
    final fit = widget.bottomSheet && p.mobile;
    final cover = p.mobile ? _mobileCover : _cover;
    final routes = _controller.switchRoutes;
    final current = (
      source: widget.currentSource,
      id: PlaybackRequest.seriesIdOf(widget.seedData),
      line: widget.currentLineIndex,
    );

    void filter(String? key) {
      if (_filter == key) return;
      HapticFeedback.selectionClick();
      if (scroll.hasClients) scroll.jumpTo(0);
      _filter = key;
      _onChange();
    }

    final inset = EdgeInsets.symmetric(horizontal: p.inset);
    final header = SourceSearchHeader(
      seed: widget.seedData,
      detail: widget.detail,
      cover: cover,
      episodeTitle: widget.currentEpisodeTitle,
      episode:
          _controller.targetEpisodeNumber ?? widget.currentEpisodeIndex + 1,
      total: _total,
      style: p,
    );
    final filters = _filters(p, filter);
    final results = CustomScrollView(
      controller: scroll,
      shrinkWrap: fit,
      slivers: [
        if (!wide) ...[
          SliverToBoxAdapter(child: header),
          PinnedHeaderSliver(child: filters),
        ],
        SliverToBoxAdapter(
          child: Padding(
            padding: inset,
            child: SourceSearchTools(_controller, p),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(p.inset, fit ? 0 : 4, p.inset, p.inset),
          sliver: routes.isEmpty
              ? _emptySliver(p, filter, fit: fit)
              : SliverList.builder(
                  itemCount: routes.length,
                  // 直链在检测后才出现，按候选条目复用原卡片和键盘焦点。
                  findChildIndexCallback: (key) {
                    final i = routes.indexWhere(
                      (g) => ValueKey(g.primary.item.key) == key,
                    );
                    return i < 0 ? null : i;
                  },
                  itemBuilder: (_, i) => Padding(
                    key: ValueKey(routes[i].primary.item.key),
                    padding: EdgeInsets.only(
                      bottom: fit ? (i == routes.length - 1 ? 0 : 8) : 10,
                    ),
                    child: SourceRouteCard(
                      group: routes[i],
                      currentRoute: current,
                      selecting: _controller.selecting,
                      totalEpisodes: _total,
                      fallbackCover: p.mobile ? cover : null,
                      style: p,
                      onSelect: _select,
                    ),
                  ),
                ),
        ),
      ],
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        DetailBackdrop(
          url: widget.background,
          wide: wide,
          fullPage: wide,
          compact: fit,
        ),
        if (wide)
          ColoredBox(
            color: Theme.of(
              context,
            ).scaffoldBackgroundColor.withValues(alpha: .42),
          ),
        Column(
          children: [
            if (widget.bottomSheet)
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: _handleHeight - 4),
                decoration: BoxDecoration(
                  color: p.secondary.withValues(alpha: .25),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            if (wide) header,
            if (fit)
              Flexible(
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: _measureResults,
                  child: results,
                ),
              )
            else
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide) filters,
                    Expanded(child: results),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _filters(SourceSearchStyle p, ValueChanged<String?> filter) {
    final wide = p.wide;
    Widget choice(String? key, String name) {
      final count = key == null
          ? _controller.results.length
          : _controller.resultCountFor(key);
      final searching = _controller.progressingSources.contains(key);
      return p.button(
        key: ValueKey(key),
        selected: _filter == key,
        autofocus: p.tv && key == null,
        onPressed: () => filter(key),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: p.mobile ? 4 : 8,
          children: [
            p.icon(key, name),
            if (wide)
              Expanded(
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: p.mobile ? 12 : p.font * 1.35),
              child: searching
                  ? Icon(Icons.more_horiz_rounded, size: p.font + 2)
                  : Text('$count', textAlign: TextAlign.center),
            ),
          ],
        ),
      );
    }

    final children = [
      choice(null, '全部'),
      for (final s in _controller.sources) choice(s.key, s.label),
    ];
    if (!wide) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(
            horizontal: p.inset,
            vertical: p.mobile ? 0 : 6,
          ),
          child: Row(spacing: p.mobile ? 6 : 8, children: children),
        ),
      );
    }
    return SizedBox(
      width: p.sidebar,
      child: ListView(
        primary: false,
        padding: EdgeInsets.only(left: p.inset, top: 10, bottom: p.inset),
        children: [
          for (final choice in children)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: choice),
        ],
      ),
    );
  }

  Widget _emptySliver(
    SourceSearchStyle p,
    ValueChanged<String?> filter, {
    required bool fit,
  }) {
    final searching = _controller.isSearching;
    final filtered = _filter != null;
    final content = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: p.mobile ? 8 : 12,
      children: [
        Icon(
          searching
              ? Icons.travel_explore_rounded
              : Icons.video_library_outlined,
          size: p.mobile ? 26 : 36,
          color: p.secondary,
        ),
        Text(
          searching
              ? '正在搜索播放源…'
              : filtered
              ? '当前来源暂无匹配结果'
              : '未找到匹配的播放源',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: p.mobile ? 14 : p.font + 2, fontWeight: FontWeight.w600),
        ),
        if (!searching)
          FilledButton.tonal(
            onPressed: filtered ? () => filter(null) : _controller.startSearch,
            child: Text(filtered ? '查看全部来源' : '重新搜索'),
          ),
      ],
    );
    if (!fit) return SliverFillRemaining(hasScrollBody: false, child: content);
    // The tools and result sliver already provide the mobile insets. Extra
    // padding here made the empty sheet grow when its last card disappeared.
    return SliverToBoxAdapter(child: content);
  }
}
