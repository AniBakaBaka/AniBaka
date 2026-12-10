import 'package:baka/models/bgm.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/presentation/desktop_player_colors.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:baka/widgets/source/source_widgets.dart' show SourceIcon;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 克制分层配色：深色延续桌面播放器色系，浅色使用柔和冷灰分层，
/// 纯粹依靠明度梯度与细描边建立现代层次感，不使用多余阴影。
class _Palette {
  const _Palette.dark()
    : isDark = true,
      canvas = const Color(0xFF111114),
      headerBg = const Color(0xFF17171B),
      card = const Color(0xFF1B1B20),
      cardSub = const Color(0xFF16161A),
      cardSelected = const Color(0xFF1D242B),
      cardSelectedSub = const Color(0xFF181F26),
      chipBg = const Color(0xFF23232A),
      chipSelectedBg = const Color(0xFF22313D),
      border = const Color(0xFF2B2B33),
      borderSubtle = const Color(0xFF23232A),
      selectedBorder = const Color(0xFF496B82),
      accent = DesktopPlayerColors.accent,
      ready = const Color(0xFF56C596),
      score = DesktopPlayerColors.score,
      textPrimary = const Color(0xFFF3F3F7),
      textSecondary = const Color(0xFFA7A7B2),
      textMuted = const Color(0xFF6F6F7B),
      error = const Color(0xFFE07A7A),
      errorBg = const Color(0xFF2A1D20),
      iconWell = const Color(0x1CFFFFFF);

  const _Palette.light()
    : isDark = false,
      canvas = const Color(0xFFF3F5F8),
      headerBg = Colors.white,
      card = Colors.white,
      cardSub = const Color(0xFFF8F9FC),
      cardSelected = const Color(0xFFF2F8FC),
      cardSelectedSub = const Color(0xFFEAF3FA),
      chipBg = const Color(0xFFEDF0F5),
      chipSelectedBg = const Color(0xFFE0EFF8),
      border = const Color(0xFFE2E6EC),
      borderSubtle = const Color(0xFFEDF0F5),
      selectedBorder = const Color(0xFF7EB2D4),
      accent = const Color(0xFF0077B6),
      ready = const Color(0xFF0D9468),
      score = const Color(0xFFC97E12),
      textPrimary = const Color(0xFF16181D),
      textSecondary = const Color(0xFF5A616E),
      textMuted = const Color(0xFF8E96A4),
      error = const Color(0xFFC94A4A),
      errorBg = const Color(0xFFFDF0F0),
      iconWell = const Color(0xFFF3F5F9);

  factory _Palette.of(ThemeData theme) => theme.brightness == Brightness.dark
      ? const _Palette.dark()
      : const _Palette.light();

  final bool isDark;
  final Color canvas;
  final Color headerBg;
  final Color card;
  final Color cardSub;
  final Color cardSelected;
  final Color cardSelectedSub;
  final Color chipBg;
  final Color chipSelectedBg;
  final Color border;
  final Color borderSubtle;
  final Color selectedBorder;
  final Color accent;
  final Color ready;
  final Color score;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color error;
  final Color errorBg;
  final Color iconWell;
}

/// 已解析直链的精简展示元信息（主机、流格式、是否本地代理）。
class _DirectLinkInfo {
  const _DirectLinkInfo({
    required this.url,
    this.host,
    this.format,
    this.proxied = false,
  });

  final String url;
  final String? host;
  final String? format;
  final bool proxied;

  String? get compactLabel {
    if (host != null && format != null) return '$format · $host';
    if (host != null) return host;
    if (proxied) return format == null ? '代理直链' : '$format · 代理直链';
    return format;
  }

  static _DirectLinkInfo? from(
    DirectSourceGroup group,
    SourceProbeState activeOrigin,
  ) {
    final prefetchedUrl = activeOrigin.data?.prefetched?.media.url.trim() ?? '';
    final keyUrl = group.key.trim();
    final raw = _isRemoteHttp(keyUrl)
        ? keyUrl
        : prefetchedUrl.isNotEmpty
        ? prefetchedUrl
        : _isDirectCandidate(keyUrl)
        ? keyUrl
        : '';
    if (raw.isEmpty) return null;

    if (isTorrentLink(raw)) {
      return _DirectLinkInfo(url: raw, format: 'BT');
    }

    final uri = Uri.tryParse(raw);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return null;
    }

    final proxied =
        uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1';
    final host = proxied || uri.host.isEmpty
        ? null
        : uri.host.startsWith('www.')
        ? uri.host.substring(4)
        : uri.host;
    final format = _detectFormat(raw, uri);
    return _DirectLinkInfo(
      url: raw,
      host: host,
      format: format,
      proxied: proxied,
    );
  }

  static bool _isRemoteHttp(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.isScheme('http') || uri.isScheme('https')) &&
        uri.host.isNotEmpty &&
        uri.host != '127.0.0.1' &&
        uri.host != 'localhost' &&
        uri.host != '::1';
  }

  static bool _isDirectCandidate(String value) =>
      value.startsWith('http://') ||
      value.startsWith('https://') ||
      isTorrentLink(value);

  static String? _detectFormat(String url, Uri uri) {
    if (VideoUrlExtractor.isHlsUrl(url)) return 'HLS';
    final path = uri.path.toLowerCase();
    if (path.endsWith('.mp4')) return 'MP4';
    if (path.endsWith('.mkv')) return 'MKV';
    if (path.endsWith('.flv')) return 'FLV';
    if (path.endsWith('.ts')) return 'TS';
    return null;
  }
}

/// 视频源匹配与线路切换弹窗
class VideoSourceSearchSheet extends StatefulWidget {
  final Map<String, dynamic> seedData;
  final int currentEpisodeIndex;
  final int currentLineIndex;
  final String? currentSource;
  final VideoSourceSearchController searchController;
  final bool dialog;

  const VideoSourceSearchSheet({
    required this.seedData,
    required this.searchController,
    this.currentEpisodeIndex = 0,
    this.currentLineIndex = 1,
    this.currentSource,
    this.dialog = false,
    super.key,
  });

  static Future<PlaybackRequest?> show(
    BuildContext context, {
    required Map<String, dynamic> seedData,
    required VideoSourceSearchController searchController,
    int currentEpisodeIndex = 0,
    int currentLineIndex = 1,
    String? currentSource,
  }) {
    final size = MediaQuery.sizeOf(context);
    final p = _Palette.of(Theme.of(context));
    final dialog = size.width >= 840 && size.height >= 560;
    final sheet = VideoSourceSearchSheet(
      seedData: seedData,
      currentEpisodeIndex: currentEpisodeIndex,
      currentLineIndex: currentLineIndex,
      currentSource: currentSource,
      searchController: searchController,
      dialog: dialog,
    );
    if (dialog) {
      return showDialog<PlaybackRequest>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.60),
        builder: (_) => Dialog(
          elevation: 0,
          backgroundColor: p.canvas,
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.border, width: 0.9),
          ),
          child: SizedBox(
            width: (size.width * 0.72).clamp(720.0, 820.0),
            height: (size.height * 0.82).clamp(480.0, 760.0),
            child: sheet,
          ),
        ),
      );
    }

    return showModalBottomSheet<PlaybackRequest>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      elevation: 0,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.54),
      constraints: const BoxConstraints(maxWidth: 760),
      builder: (_) => sheet,
    );
  }

  @override
  State<VideoSourceSearchSheet> createState() => _VideoSourceSearchSheetState();
}

class _VideoSourceSearchSheetState extends State<VideoSourceSearchSheet> {
  VideoSourceSearchController get _controller => widget.searchController;
  String? _selectedFilter;
  ModalRoute<dynamic>? _route;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _controller.addListener(_refresh);
    if (_controller.results.isEmpty && !_controller.isSearching) {
      _controller.startSearch();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant VideoSourceSearchSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchController != _controller) {
      oldWidget.searchController.removeListener(_refresh);
      _selectedFilter = null;
      _notice = null;
      _listen();
    }
    _refresh();
  }

  @override
  void dispose() {
    _controller.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (_route?.isCurrent != true || _controller.isDisposed) return;
    _controller.updateSwitchRoutes(
      probePending: _controller.selecting == null,
      episodeIndex: widget.currentEpisodeIndex,
      preferredLine: widget.currentLineIndex,
      currentSource: widget.currentSource,
      sourceFilter: _selectedFilter,
    );
    setState(() {});
  }

  Future<void> _selectOrigin(SourceProbeState origin, {int? lineIndex}) {
    HapticFeedback.selectionClick();
    if (_notice != null) setState(() => _notice = null);
    final search = _controller;
    return search.selectManually(
      origin,
      closed: _route!.popped,
      lineIndex: lineIndex,
      accept: (request) {
        if (!mounted || _route?.isCurrent != true || search != _controller) {
          return false;
        }
        if (request == null) {
          setState(() => _notice = '线路解析失败，请尝试其他线路');
          return false;
        }
        Navigator.of(context).pop(request);
        return true;
      },
    );
  }

  Future<void> _showAddAliasDialog() async {
    final search = _controller;
    final value = await showAppInputDialog(
      context,
      title: '添加搜索别名',
      hintText: '输入译名或简称，多个用逗号分隔',
      confirmText: '添加',
    );
    if (!mounted ||
        value == null ||
        value.trim().isEmpty ||
        search != _controller) {
      return;
    }
    if (_notice != null) setState(() => _notice = null);
    if (!await search.addManualAlias(value) &&
        mounted &&
        search == _controller &&
        _route?.isCurrent == true) {
      setState(() => _notice = '别名已存在');
    }
  }

  IconData _fallbackIcon(String? key) => switch (key) {
    null => Icons.layers_rounded,
    'internal' => Icons.shield_moon_rounded,
    _ => AdapterRegistry.descriptorFor(key)?.icon ?? Icons.extension_rounded,
  };

  /// 按当前明暗模式微调来源主题色亮度，确保图标与名称始终清晰易读。
  Color _sourceColor(String? key, _Palette p) {
    if (key == null || key == 'internal') return p.accent;
    final raw = AdapterRegistry.descriptorFor(key)?.color;
    if (raw == null) return p.textSecondary;
    final hsl = HSLColor.fromColor(raw);
    final lightness = p.isDark
        ? hsl.lightness.clamp(0.62, 0.78)
        : hsl.lightness.clamp(0.32, 0.46);
    return hsl.withLightness(lightness).toColor();
  }

  /// 优先使用规则库配置的 `iconUrl`（或站点 `favicon.ico`），站内源使用应用图标。
  Widget _buildSourceIcon({
    required String? key,
    required String name,
    required _Palette p,
    double size = 16,
    double radius = 4.5,
    bool muted = false,
    Color? tint,
  }) {
    if (key == null) {
      return Icon(
        _fallbackIcon(null),
        size: size * 0.92,
        color: tint ?? p.textSecondary,
      );
    }

    final brandColor = _sourceColor(key, p);
    final corners = BorderRadius.circular(radius);
    final frame = BoxDecoration(
      color: p.iconWell,
      borderRadius: corners,
      border: Border.all(color: p.border.withValues(alpha: 0.65), width: 0.5),
    );
    Widget fallback(BuildContext _) => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: brandColor.withValues(alpha: p.isDark ? 0.18 : 0.12),
        borderRadius: corners,
      ),
      child: Icon(
        _fallbackIcon(key),
        size: size * 0.68,
        color: muted ? p.textMuted : brandColor,
      ),
    );
    final visual = _controller.sourceVisualFor(key);
    return Opacity(
      opacity: muted ? 0.45 : 1,
      child: key == 'internal'
          ? Container(
              width: size,
              height: size,
              decoration: frame,
              clipBehavior: Clip.antiAlias,
              child: Image.asset(
                'assets/ic_launcher.png',
                fit: BoxFit.cover,
                errorBuilder: (context, _, _) => fallback(context),
              ),
            )
          : SourceIcon(
              name: name,
              iconUrl: visual?.iconUrl,
              baseUrl: visual?.baseUrl,
              size: size,
              radius: radius,
              imageDecoration: frame,
              fallbackBuilder: fallback,
            ),
    );
  }

  int? get _bgmEpisodeCount {
    final eps = toInt((widget.seedData['bgmDetailData'] as Map?)?['eps']);
    return eps != null && eps > 0 ? eps : null;
  }

  List<({String key, String label})> _orderedSources() {
    final sources = _controller.sources;
    if (sources.length < 2) return sources;
    final tiers = sources.groupListsBy((source) {
      if (_controller.resultCountFor(source.key) > 0) return 0;
      return _controller.progressingSources.contains(source.key) ? 1 : 2;
    });
    return [...?tiers[0], ...?tiers[1], ...?tiers[2]];
  }

  @override
  Widget build(BuildContext context) {
    if (widget.dialog) return _buildPanel(null);
    return DraggableScrollableSheet(
      initialChildSize: 0.82,
      minChildSize: 0.48,
      maxChildSize: 0.95,
      builder: (context, scrollController) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        child: _buildPanel(scrollController),
      ),
    );
  }

  Widget _buildPanel(ScrollController? scrollController) {
    final theme = Theme.of(context);
    final p = _Palette.of(theme);
    final width = MediaQuery.sizeOf(context).width;
    final compact = !widget.dialog && width < 520;
    final inset = width >= 600 ? 22.0 : 16.0;

    final routes = _controller.switchRoutes;
    final seed = widget.seedData;
    final currentId = PlaybackRequest.seriesIdOf(seed) ?? trimmed(seed['url']);
    final bgm = BgmInfo.fromData(seed);
    final cover = resolveCoverImage(seed, bgmInfo: bgm) ?? '';
    final ep =
        _controller.targetEpisodeNumber ?? widget.currentEpisodeIndex + 1;

    return Material(
      color: p.canvas,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            _buildHeader(
              p: p,
              inset: inset,
              compact: compact,
              cover: cover,
              ep: ep,
              score: bgm.score,
              routes: routes,
            ),
            if (_notice != null) _buildNoticeBanner(p, inset),
            if (_controller.sources.isNotEmpty)
              _chipRow(
                padding: EdgeInsets.fromLTRB(inset, 12, inset, 2),
                children: [
                  _buildSourceChip(null, '全部', p),
                  for (final s in _orderedSources())
                    _buildSourceChip(s.key, s.label, p),
                ],
              ),
            Expanded(
              child: routes.isEmpty
                  ? SingleChildScrollView(
                      controller: scrollController,
                      padding: EdgeInsets.fromLTRB(inset, 16, inset, 28),
                      child: _buildEmpty(
                        p,
                        searching: _controller.isSearching,
                        finished: _controller.finishedCount,
                        total: _controller.sources.length,
                      ),
                    )
                  : ListView.builder(
                      controller: scrollController,
                      padding: EdgeInsets.fromLTRB(inset, 12, inset, 24),
                      itemCount: routes.length,
                      itemBuilder: (_, i) => _buildRouteCard(
                        group: routes[i],
                        currentId: currentId,
                        fallbackCover: cover,
                        targetEp: ep,
                        p: p,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader({
    required _Palette p,
    required double inset,
    required bool compact,
    required String cover,
    required int ep,
    required double? score,
    required List<DirectSourceGroup> routes,
  }) {
    final seed = widget.seedData;
    final detail = seed['bgmDetailData'] as Map?;
    final rating = detail?['rating'] as Map?;
    final bgmEntry = seed['source'] == 'bgm' ? seed : null;
    final airDate = trimmed(detail?['date']) ?? trimmed(bgmEntry?['time']);
    final rank = toInt(rating?['rank']) ?? toInt(bgmEntry?['rank']);
    final metadata = [
      if (airDate != null) '${formatDate(airDate)} 首播',
      if (rank != null && rank > 0) 'Bangumi #$rank',
    ].join(' · ');

    var ready = 0;
    var shared = 0;
    for (final group in routes) {
      if (group.isInstantPlayable) ready++;
      if (group.origins.any(
        (o) => o.item.source != group.primary.item.source,
      )) {
        shared++;
      }
    }
    final searching = _controller.isSearching;
    final probing = _controller.isProbing;
    final sourceCount = _controller.sources.length;
    final finished = _controller.finishedCount;
    final errors = _controller.searchErrors;

    final footer = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: compact ? 12 : 14,
      children: [
        Expanded(
          child: Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (searching)
                _headerStat(
                  p,
                  icon: Icons.travel_explore_rounded,
                  text: sourceCount > 0 ? '搜索 $finished/$sourceCount' : '搜索中',
                )
              else if (probing)
                _headerStat(p, icon: Icons.radar_rounded, text: '检测中'),
              if (ready > 0)
                _headerStat(
                  p,
                  icon: Icons.bolt_rounded,
                  text: '$ready 可即播',
                  color: p.ready,
                  strong: true,
                ),
              if (shared > 0)
                Tooltip(
                  message: '多个来源解析到同一播放直链，已自动合并',
                  child: _headerStat(
                    p,
                    icon: Icons.link_rounded,
                    text: '$shared 共用直链',
                    color: p.accent,
                  ),
                ),
              if (errors.isNotEmpty)
                Tooltip(
                  message: errors.join('\n'),
                  child: GestureDetector(
                    onTap: () => setState(() => _notice = errors.join(' · ')),
                    child: _headerStat(
                      p,
                      icon: Icons.error_outline_rounded,
                      text: '${errors.length} 源失败',
                      color: p.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
        ?_buildHeaderEpisode(
          ep: ep,
          bgmEps: _bgmEpisodeCount,
          compact: compact,
          p: p,
        ),
      ],
    );

    return ColoredBox(
      color: p.headerBg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.dialog)
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 2),
                decoration: BoxDecoration(
                  color: p.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              inset,
              widget.dialog ? 18 : 12,
              inset,
              14,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCover(
                      cover,
                      p,
                      width: compact ? 68 : 84,
                      height: compact ? 96 : 118,
                      radius: 10,
                    ),
                    SizedBox(width: compact ? 14 : 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    trimmed(seed['title']) ?? '选择播放源',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: compact ? 16 : 17.5,
                                      height: 1.26,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.25,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                              if (score != null && score > 0) ...[
                                const SizedBox(width: 12),
                                Text(
                                  score.toStringAsFixed(1),
                                  style: TextStyle(
                                    fontSize: compact ? 24 : 28,
                                    height: 0.96,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.8,
                                    color: p.score,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                              if (widget.dialog) ...[
                                const SizedBox(width: 8),
                                _headerCloseButton(p),
                              ],
                            ],
                          ),
                          if (metadata.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              metadata,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: p.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          _buildAliases(p),
                          if (!compact) ...[const SizedBox(height: 12), footer],
                        ],
                      ),
                    ),
                  ],
                ),
                if (compact) ...[const SizedBox(height: 12), footer],
              ],
            ),
          ),
          Divider(height: 1, thickness: 0.8, color: p.border),
        ],
      ),
    );
  }

  Widget? _buildHeaderEpisode({
    required int ep,
    required int? bgmEps,
    required bool compact,
    required _Palette p,
  }) {
    if (ep <= 0 && bgmEps == null) return null;
    final captionStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: p.textMuted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final numberStyle = TextStyle(
      fontSize: compact ? 18 : 20,
      height: 1.0,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.5,
      color: p.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        if (ep > 0) ...[
          Text('第 ', style: captionStyle),
          Text('$ep', style: numberStyle),
          if (bgmEps != null)
            Text(' / $bgmEps 集', style: captionStyle)
          else
            Text(' 集', style: captionStyle),
        ] else ...[
          Text('全 ', style: captionStyle),
          Text('$bgmEps', style: numberStyle),
          Text(' 集', style: captionStyle),
        ],
      ],
    );
  }

  Widget _headerStat(
    _Palette p, {
    required IconData icon,
    required String text,
    Color? color,
    bool strong = false,
  }) {
    final fg = color ?? p.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13.5, color: fg),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
            color: fg,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _headerCloseButton(_Palette p) => Tooltip(
    message: '关闭',
    child: Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(context).maybePop(),
        child: SizedBox.square(
          dimension: 28,
          child: Icon(Icons.close_rounded, size: 17, color: p.textMuted),
        ),
      ),
    ),
  );

  Widget _buildNoticeBanner(_Palette p, double inset) => Padding(
    padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
    child: Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: p.errorBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: p.error.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 15, color: p.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _notice!,
              style: TextStyle(fontSize: 12, color: p.error),
            ),
          ),
          IconButton(
            tooltip: '关闭提示',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _notice = null),
            icon: Icon(Icons.close_rounded, color: p.error),
          ),
        ],
      ),
    ),
  );

  Widget _chipRow({
    required List<Widget> children,
    EdgeInsets padding = EdgeInsets.zero,
  }) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: padding,
    child: Row(spacing: 7, children: children),
  );

  Widget _buildSourceChip(String? key, String label, _Palette p) {
    final selected = _selectedFilter == key;
    final count = key == null
        ? _controller.results.length
        : _controller.resultCountFor(key);
    final loading = key != null && _controller.progressingSources.contains(key);
    final muted =
        key != null && !loading && !_controller.isSearching && count == 0;
    final fg = selected
        ? p.accent
        : muted
        ? p.textMuted.withValues(alpha: 0.65)
        : p.textSecondary;

    final borderWidth = selected ? 1.0 : 0.7;
    return _chip(
      color: selected ? p.chipSelectedBg : p.chipBg,
      border: selected ? p.selectedBorder : p.border,
      borderWidth: borderWidth,
      radius: 10,
      padding:
          const EdgeInsets.fromLTRB(8, 5.5, 7, 5.5) +
          EdgeInsets.all(borderWidth),
      onTap: () {
        if (_selectedFilter == key) return;
        HapticFeedback.selectionClick();
        _selectedFilter = key;
        _refresh();
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildSourceIcon(
            key: key,
            name: label,
            p: p,
            size: 16,
            radius: 4.5,
            muted: muted,
            tint: fg,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: fg,
            ),
          ),
          const SizedBox(width: 5),
          if (loading)
            Icon(Icons.sync_rounded, size: 12, color: p.textMuted)
          else
            Container(
              constraints: const BoxConstraints(minWidth: 17),
              padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
              decoration: BoxDecoration(
                color: selected
                    ? p.accent.withValues(alpha: 0.16)
                    : p.border.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                '$count',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 头部别名行：自动别名可点选启用/停用，手动别名可删除，末尾是添加入口。
  Widget _buildAliases(_Palette p) {
    final locked = _controller.isSearching || _controller.selecting != null;
    Widget pill({
      required String text,
      required bool active,
      IconData? icon,
      String? tooltip,
      VoidCallback? onTap,
      VoidCallback? onDelete,
    }) {
      final fg = active ? p.accent : p.textMuted;
      return _chip(
        tooltip: tooltip,
        color: active
            ? p.chipSelectedBg.withValues(alpha: 0.85)
            : Colors.transparent,
        border: active ? p.selectedBorder : p.border,
        radius: 20,
        borderWidth: 0.7,
        onTap: onTap,
        padding: EdgeInsets.fromLTRB(
          icon != null ? 6.5 : 9,
          2.5,
          onDelete != null ? 5.5 : 9,
          2.5,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 11.5, color: fg),
              const SizedBox(width: 3),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: fg,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (onDelete != null) ...[
              const SizedBox(width: 4),
              GestureDetector(
                onTap: onDelete,
                child: Icon(Icons.close_rounded, size: 11.5, color: fg),
              ),
            ],
          ],
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 6,
        children: [
          Icon(Icons.sell_outlined, size: 12.5, color: p.textMuted),
          for (final alias in _controller.automaticAliases)
            pill(
              text: alias,
              active: _controller.activeAutoAliases.contains(alias),
              tooltip: _controller.activeAutoAliases.contains(alias)
                  ? '已用于搜索，点击停用'
                  : '点击加入搜索',
              onTap: locked ? null : () => _controller.toggleAutoAlias(alias),
            ),
          for (final alias in _controller.manualAliases)
            pill(
              text: alias,
              active: true,
              icon: Icons.edit_rounded,
              tooltip: '手动别名',
              onDelete: locked
                  ? null
                  : () => _controller.removeManualAlias(alias),
            ),
          pill(
            text: '别名',
            active: false,
            icon: Icons.add_rounded,
            tooltip: '添加译名或简称参与搜索',
            onTap: locked ? null : _showAddAliasDialog,
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty(
    _Palette p, {
    required bool searching,
    required int finished,
    required int total,
  }) {
    final filtered = _selectedFilter != null;
    final canAct = _controller.selecting == null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border, width: 0.8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: p.chipBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              searching
                  ? Icons.travel_explore_rounded
                  : filtered
                  ? Icons.filter_alt_off_rounded
                  : Icons.video_library_outlined,
              size: 22,
              color: searching ? p.accent : p.textMuted,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            searching
                ? (total > 0 ? '正在搜索视频源（$finished/$total）…' : '正在搜索视频源…')
                : (filtered ? '当前来源暂无匹配结果' : '未找到匹配的播放源'),
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: p.textPrimary,
            ),
          ),
          if (!searching) ...[
            const SizedBox(height: 6),
            Text(
              filtered ? '可以切换回全部来源查看更多线路' : '尝试添加常用译名或简称扩展匹配',
              style: TextStyle(fontSize: 12.5, color: p.textMuted),
            ),
            const SizedBox(height: 18),
            OutlinedButton(
              onPressed: filtered
                  ? () {
                      _selectedFilter = null;
                      _refresh();
                    }
                  : canAct
                  ? _showAddAliasDialog
                  : null,
              style: OutlinedButton.styleFrom(
                backgroundColor: p.chipSelectedBg,
                foregroundColor: p.accent,
                side: BorderSide(color: p.selectedBorder, width: 0.8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              child: Text(filtered ? '查看全部来源' : '添加搜索别名'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRouteCard({
    required DirectSourceGroup group,
    required String? currentId,
    required String fallbackCover,
    required int targetEp,
    required _Palette p,
  }) {
    final current = group.origins.firstWhereOrNull(
      (o) => o.item.source == widget.currentSource && o.item.id == currentId,
    );
    final origin = current ?? group.primary;
    final item = origin.item;
    final data = origin.data;
    final lines =
        data?.lineIndexesAt(data.selection.episodeIndex) ?? const <int>[];
    final count = origin.episodeCount;
    final playing =
        current != null &&
        (current.resolvedLineIndex ?? current.preferredLine) ==
            widget.currentLineIndex;
    final selecting = _controller.selecting;
    final picking = selecting != null && group.origins.contains(selecting);
    final highlight = current != null || picking;
    final sources = {item.source: origin};
    for (final member in group.origins) {
      sources.putIfAbsent(member.item.source, () => member);
    }
    final shared = sources.length > 1;
    final link = _DirectLinkInfo.from(group, origin);
    final date = trimmed(item.postData?['time']);
    const posterWidth = 60.0;

    final summary = Stack(
      children: [
        Container(
          constraints: const BoxConstraints(minHeight: 88),
          padding: const EdgeInsets.fromLTRB(posterWidth + 12, 12, 13, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: _sourceHeading(
                      origin,
                      sources.length,
                      p,
                      current: current != null,
                      playing: playing,
                    ),
                  ),
                  _buildStatusBadge(group.status, p, switching: picking),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.32,
                  color: highlight ? p.accent : p.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: _buildMetaSummary(
                      p: p,
                      shared: shared,
                      status: group.status,
                      linkInfo: link,
                      date: date == null ? null : formatDate(date),
                      targetEp: targetEp,
                    ),
                  ),
                  if (count != null && count > 0)
                    _buildEpisodeMetric(
                      count: count,
                      exact: data != null,
                      total: _bgmEpisodeCount,
                      p: p,
                    ),
                ],
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: posterWidth,
          child: _buildCover(
            trimmed(item.cover) ?? fallbackCover,
            p,
            width: posterWidth,
            height: double.infinity,
            radius: 0,
            sourceKey: item.source,
            sourceName: origin.sourceName,
          ),
        ),
      ],
    );
    final card = Material(
      color: highlight ? p.cardSelected : p.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: highlight ? p.selectedBorder : p.border,
          width: highlight ? 1.2 : 0.8,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: selecting == null ? () => _selectOrigin(origin) : null,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                summary,
                if (shared || lines.length > 1)
                  Container(
                    decoration: BoxDecoration(
                      color: highlight ? p.cardSelectedSub : p.cardSub,
                      border: Border(
                        top: BorderSide(color: p.borderSubtle, width: 0.7),
                      ),
                    ),
                    padding: EdgeInsets.fromLTRB(
                      current == null ? 13 : 15,
                      9,
                      13,
                      10,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        if (shared)
                          _optionRow('同链源', p, [
                            for (final member in sources.values)
                              _routeOption(
                                member,
                                p,
                                current: member == current,
                                primaryCount: count,
                                host: link?.host,
                              ),
                          ], wrap: true),
                        if (lines.length > 1)
                          _optionRow('线路', p, [
                            for (final line in lines)
                              _routeOption(
                                origin,
                                p,
                                current:
                                    current != null &&
                                    line == widget.currentLineIndex,
                                line: line,
                              ),
                          ]),
                      ],
                    ),
                  ),
              ],
            ),
            if (current != null)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 3,
                child: ColoredBox(color: p.accent),
              ),
          ],
        ),
      ),
    );
    return Padding(
      key: ValueKey(group.key),
      padding: const EdgeInsets.only(bottom: 10),
      child: group.status == SourceProbeStatus.failed && !picking
          ? Opacity(opacity: 0.54, child: card)
          : card,
    );
  }

  Widget _sourceHeading(
    SourceProbeState origin,
    int sourceCount,
    _Palette p, {
    required bool current,
    required bool playing,
  }) => Wrap(
    spacing: 7,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (sourceCount > 1)
        _roleTag('$sourceCount 源共用直链', Icons.link_rounded, p, shared: true)
      else
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            _buildSourceIcon(
              key: origin.item.source,
              name: origin.sourceName,
              p: p,
              size: 17,
            ),
            Flexible(
              child: Text(
                origin.sourceName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: _sourceColor(origin.item.source, p),
                ),
              ),
            ),
          ],
        ),
      if (current)
        _roleTag(
          playing ? '正在播放' : '当前片源',
          playing ? Icons.graphic_eq_rounded : Icons.bookmark_rounded,
          p,
        ),
    ],
  );

  Widget _roleTag(
    String label,
    IconData icon,
    _Palette p, {
    bool shared = false,
  }) => Container(
    padding: EdgeInsets.symmetric(
      horizontal: shared ? 6.5 : 6,
      vertical: shared ? 2 : 1.5,
    ),
    decoration: BoxDecoration(
      color: p.accent.withValues(
        alpha: shared ? (p.isDark ? 0.16 : 0.11) : (p.isDark ? 0.15 : 0.10),
      ),
      borderRadius: BorderRadius.circular(shared ? 6 : 5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: shared ? 3.5 : 3,
      children: [
        Icon(icon, size: shared ? 12.5 : 11, color: p.accent),
        Text(
          label,
          style: TextStyle(
            fontSize: shared ? 11 : 10.5,
            fontWeight: FontWeight.w600,
            color: p.accent,
            fontFeatures: shared ? const [FontFeature.tabularFigures()] : null,
          ),
        ),
      ],
    ),
  );

  Widget _buildStatusBadge(
    SourceProbeStatus status,
    _Palette p, {
    required bool switching,
  }) {
    final (String label, IconData? icon, Color fg) = switching
        ? ('切换中', Icons.swap_horiz_rounded, p.accent)
        : switch (status) {
            SourceProbeStatus.direct => ('可即播', null, p.ready),
            SourceProbeStatus.playable => (
              '待取链',
              Icons.playlist_play_rounded,
              p.textSecondary,
            ),
            SourceProbeStatus.resolving => (
              '检测中',
              Icons.radar_rounded,
              p.textSecondary,
            ),
            SourceProbeStatus.pending => (
              '待检测',
              Icons.schedule_rounded,
              p.textMuted,
            ),
            SourceProbeStatus.failed => (
              '不可用',
              Icons.error_outline_rounded,
              p.error,
            ),
          };
    final highlight = switching || status == SourceProbeStatus.direct;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: fg.withValues(
          alpha: highlight ? (p.isDark ? 0.15 : 0.11) : 0.08,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          if (icon != null)
            Icon(icon, size: 12, color: fg)
          else
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: highlight ? FontWeight.w600 : FontWeight.w500,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaSummary({
    required _Palette p,
    required bool shared,
    required SourceProbeStatus status,
    required _DirectLinkInfo? linkInfo,
    required String? date,
    required int targetEp,
  }) {
    final parts = <String>[];
    if (status == SourceProbeStatus.failed) {
      parts.add('当前集暂不可用');
    } else if (status == SourceProbeStatus.resolving) {
      parts.add(targetEp > 0 ? '正在探测第 $targetEp 集直链' : '正在探测可用直链');
    } else if (status == SourceProbeStatus.pending) {
      parts.add('等待探测');
    } else if (linkInfo?.compactLabel != null) {
      parts.add(linkInfo!.compactLabel!);
    }
    if (date != null) parts.add(date);
    if (parts.isEmpty) return const SizedBox.shrink();

    final summary = parts.join('  ·  ');
    final isError = status == SourceProbeStatus.failed;
    final text = Text(
      summary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11.5,
        color: isError
            ? p.error.withValues(alpha: 0.9)
            : shared
            ? p.textSecondary
            : p.textMuted,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    if (linkInfo != null) {
      return Tooltip(message: linkInfo.url, child: text);
    }
    return text;
  }

  /// 右下角集数刻度：克制清晰、对齐基线，不遮挡卡片主体文字。
  Widget _buildEpisodeMetric({
    required int count,
    required bool exact,
    required int? total,
    required _Palette p,
  }) {
    final complete = exact && total != null && count >= total;
    final tone = complete ? p.score : p.textSecondary;
    final label = !exact
        ? '约 $count 集'
        : complete
        ? '全 $count 集'
        : total != null
        ? '更新至 $count/$total'
        : '共 $count 集';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: complete
            ? p.score.withValues(alpha: p.isDark ? 0.14 : 0.10)
            : p.chipBg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: complete ? FontWeight.w600 : FontWeight.w500,
          color: tone,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _optionRow(
    String label,
    _Palette p,
    List<Widget> options, {
    bool wrap = false,
  }) {
    final title = Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: p.textMuted,
      ),
    );
    return Row(
      crossAxisAlignment: wrap
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      spacing: wrap ? 8 : 6,
      children: [
        if (wrap)
          Padding(padding: const EdgeInsets.only(top: 5), child: title)
        else
          SizedBox(width: 34, child: title),
        Expanded(
          child: wrap
              ? Wrap(spacing: 6, runSpacing: 6, children: options)
              : _chipRow(children: options),
        ),
      ],
    );
  }

  Widget _routeOption(
    SourceProbeState origin,
    _Palette p, {
    required bool current,
    int? line,
    int? primaryCount,
    String? host,
  }) {
    final isSource = line == null;
    final picking =
        identical(_controller.selecting, origin) &&
        _controller.selectingLineIndex == line;
    final active = current || picking;
    final ready =
        !isSource &&
        line == origin.resolvedLineIndex &&
        origin.isInstantPlayable;
    final fg = active
        ? p.accent
        : ready
        ? p.ready
        : p.textSecondary;
    final bg = active
        ? p.chipSelectedBg
        : ready
        ? p.ready.withValues(alpha: p.isDark ? 0.13 : 0.10)
        : p.card;
    final border = active
        ? p.selectedBorder
        : ready
        ? p.ready.withValues(alpha: 0.40)
        : p.border;
    final name = origin.sourceName;
    final count = origin.episodeCount;
    final label = isSource ? name : origin.data?.lineNameAt(line) ?? '线路 $line';
    final hint = isSource
        ? [
            '通过「$name」播放',
            if (host != null) '共用直链：$host',
            if (count != null && count > 0) '该源共 $count 集',
          ].join('\n')
        : current
        ? '正在播放此线路'
        : ready
        ? '已预取直链，可即点即播'
        : '切换到此线路';
    final icon = current
        ? Icons.graphic_eq_rounded
        : ready
        ? Icons.bolt_rounded
        : null;
    return _chip(
      tooltip: hint,
      color: bg,
      border: border,
      radius: isSource ? 8 : 7,
      padding: isSource
          ? const EdgeInsets.symmetric(horizontal: 7.5, vertical: 4)
          : EdgeInsets.fromLTRB(icon == null ? 9.5 : 7, 4, 9.5, 4),
      onTap: _controller.selecting == null
          ? () => _selectOrigin(origin, lineIndex: line)
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSource) ...[
            _buildSourceIcon(
              key: origin.item.source,
              name: name,
              p: p,
              size: 14,
              radius: 3.5,
            ),
            const SizedBox(width: 5),
          ] else if (icon != null) ...[
            Icon(icon, size: 12.5, color: fg),
            const SizedBox(width: 3.5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active || ready ? FontWeight.w600 : FontWeight.w500,
              color: fg,
            ),
          ),
          if (isSource &&
              count != null &&
              count > 0 &&
              count != primaryCount) ...[
            const SizedBox(width: 4),
            Text(
              '$count集',
              style: TextStyle(
                fontSize: 10.5,
                color: p.textMuted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
          if (isSource && current) ...[
            const SizedBox(width: 4),
            Icon(Icons.graphic_eq_rounded, size: 11.5, color: p.accent),
          ],
        ],
      ),
    );
  }

  Widget _chip({
    required Color color,
    required Color border,
    required double radius,
    required EdgeInsets padding,
    required Widget child,
    VoidCallback? onTap,
    String? tooltip,
    double borderWidth = 0.75,
  }) {
    final button = Material(
      color: color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: border, width: borderWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: padding, child: child),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  Widget _buildCover(
    String url,
    _Palette p, {
    required double width,
    required double height,
    double radius = 8,
    String? sourceKey,
    String sourceName = '',
  }) {
    final fallback = ColoredBox(
      color: p.chipBg,
      child: Center(
        child: sourceKey == null
            ? Icon(Icons.tv_rounded, size: 22, color: p.textMuted)
            : _buildSourceIcon(
                key: sourceKey,
                name: sourceName,
                p: p,
                size: 20,
                radius: 5,
              ),
      ),
    );
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: radius == 0 ? null : Border.all(color: p.border, width: 0.7),
      ),
      clipBehavior: Clip.antiAlias,
      child: url.isEmpty
          ? fallback
          : CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              memCacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                  .ceil(),
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              errorWidget: (_, _, _) => fallback,
            ),
    );
  }
}

extension on SourceProbeState {
  String get sourceName =>
      item.displayName.isEmpty ? item.source : item.displayName;
  int? get episodeCount => data?.episodes.length ?? item.episodeCount;
}
