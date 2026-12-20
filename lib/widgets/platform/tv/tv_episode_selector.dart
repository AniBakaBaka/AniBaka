import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';

class TvEpisodeSelector extends StatefulWidget {
  final PlaybackRequest request;
  final int currentIndex;
  final ValueChanged<int> onEpisodeSelected;
  final ValueChanged<int>? onUrlChanged;
  final VoidCallback onClose;
  final int? bgmId;
  final int? tmdbId;
  final String? tvdbId;

  TvEpisodeSelector({
    required this.request,
    required this.onEpisodeSelected,
    required this.onClose,
    this.onUrlChanged,
    this.bgmId,
    this.tmdbId,
    this.tvdbId,
  }) : currentIndex = request.episodeIndex ?? 0,
       super(key: ValueKey((request.episodes, request.episodeIndex ?? 0)));

  @override
  State<TvEpisodeSelector> createState() => _TvEpisodeSelectorState();
}

class _TvEpisodeSelectorState extends State<TvEpisodeSelector> {
  static const _cardExtent = 110.0 * 16 / 9 + 14;
  bool _showLines = false;
  bool _sortAscending = true;
  late final _episodes = widget.request.episodes;
  late final _numbering = widget.request.numbering;
  late final _focusedEpisode = ValueNotifier(
    _episodes.isEmpty ? -1 : widget.currentIndex.clamp(0, _episodes.length - 1),
  );
  late final _lineIndexes = widget.request.lineIndexesAt(widget.currentIndex);
  late final _scroll = ScrollController(
    initialScrollOffset: _focusedEpisode.value < 0 ? 0 : _offset,
    keepScrollOffset: false,
  );

  int _displayPosition(int position) =>
      _sortAscending ? position : _episodes.length - 1 - position;

  double get _offset =>
      _displayPosition(_numbering.positionOf(_focusedEpisode.value)) *
      _cardExtent;

  void _jumpToFocused() {
    if (_scroll.hasClients && _focusedEpisode.value >= 0) {
      _scroll.jumpTo(_offset.clamp(0.0, _scroll.position.maxScrollExtent));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focusedEpisode.dispose();
    super.dispose();
  }

  EpisodeStillBuilder _episodeStill(
    int index,
    Widget Function(BuildContext, Map<String, dynamic>?) builder,
  ) => EpisodeStillBuilder(
    bgmId: widget.bgmId,
    tmdbId: widget.tmdbId,
    tvdbId: widget.tvdbId,
    number: _numbering.numberAt(index),
    builder: builder,
  );

  static String _stillUrl(Map<String, dynamic>? data) =>
      resolveEpisodeStillUrl(data, preferFull: true) ?? '';

  Widget _buildStill(String url, IconData icon, double size) =>
      EpisodeStillImage(
        url: url,
        memCacheWidth: (240 * MediaQuery.devicePixelRatioOf(context)).ceil(),
        placeholderColor: context.tvHighlightColor(0.08),
        fallbackIcon: icon,
        fallbackIconSize: size,
        fallbackIconColor: context.tvTextHintColor,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;
    final showLineTab = widget.onUrlChanged != null && _lineIndexes.length > 1;

    return Align(
      alignment: Alignment.bottomCenter,
      child: FocusScope(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent) {
            if (event.logicalKey == LogicalKeyboardKey.escape ||
                event.logicalKey == LogicalKeyboardKey.goBack) {
              widget.onClose();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          width: double.infinity,
          height: 360,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.black.withValues(alpha: 0.15),
                Colors.black.withValues(alpha: 0.55),
                Colors.black.withValues(alpha: 0.78),
              ],
              stops: const [0.0, 0.55, 0.85, 1.0],
            ),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<int>(
                valueListenable: _focusedEpisode,
                builder: (_, index, _) => _episodeStill(
                  index,
                  (_, data) => _buildFocusedDetailsHeader(
                    index,
                    primaryColor,
                    showLineTab,
                    data,
                  ),
                ),
              ),

              const Divider(height: 1, thickness: 0.5, color: Colors.white12),

              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: !(_showLines && showLineTab)
                      ? _buildHorizontalEpisodeList(primaryColor)
                      : _buildLineList(primaryColor),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 上半部分：焦点剧集的 16:9 剧照 + 标题 + 剧情简介预览
  Widget _buildFocusedDetailsHeader(
    int index,
    Color primaryColor,
    bool showLineTab,
    Map<String, dynamic>? stillData,
  ) {
    final epItem = index < 0 ? null : _episodes[index];
    final number = _numbering.numberAt(index);
    final stillUrl = _stillUrl(stillData);
    final meta = resolveEpisodeDisplayMeta(
      still: stillData,
      preferStillName: true,
    );

    final name = meta.name ?? epItem?.title ?? '剧集详情';
    final overview = meta.overview ?? '';
    final airDate = meta.airDate.isEmpty ? null : meta.airDate;
    final isPlaying =
        index >= 0 &&
        index == widget.currentIndex &&
        widget.onUrlChanged != null;

    return Container(
      height: 165,
      padding: const EdgeInsets.fromLTRB(28, 14, 28, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 118,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: _buildStill(stillUrl, Icons.movie_rounded, 36),
              ),
            ),
          ),
          const SizedBox(width: 20),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (number != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: primaryColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '第 $number 集',
                          style: TextStyle(
                            color: primaryColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    if (isPlaying) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.2),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(6),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.play_circle_fill,
                              color: Colors.greenAccent,
                              size: 12,
                            ),
                            SizedBox(width: 4),
                            Text(
                              '正在播放',
                              style: TextStyle(
                                color: Colors.greenAccent,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (airDate != null && airDate.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      Text(
                        '首播: $airDate',
                        style: TextStyle(
                          color: context.tvTextSecondaryColor,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    const Spacer(),

                    if (showLineTab) ...[
                      _buildTabButton('选集', false, primaryColor),
                      const SizedBox(width: 8),
                      _buildTabButton('线路', true, primaryColor),
                      const SizedBox(width: 12),
                    ],
                    if (!(_showLines && showLineTab) && _episodes.length > 1)
                      TvFocusable(
                        onPressed: () {
                          setState(() => _sortAscending = !_sortAscending);
                          _jumpToFocused();
                        },
                        borderRadius: BorderRadius.circular(16),
                        focusScale: 1,
                        enableGlow: false,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: context.tvHighlightColor(0.08),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _sortAscending
                                    ? Icons.arrow_upward_rounded
                                    : Icons.arrow_downward_rounded,
                                color: primaryColor,
                                size: 14,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _sortAscending ? '正序' : '倒序',
                                style: TextStyle(
                                  color: context.tvTextColor,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  name,
                  style: TextStyle(
                    color: context.tvTextColor,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Text(
                    overview.isNotEmpty ? overview : '暂无详细简介',
                    style: TextStyle(
                      color: context.tvTextSecondaryColor,
                      fontSize: 13,
                      height: 1.4,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabButton(String label, bool lines, Color primaryColor) {
    final isSelected = _showLines == lines;
    return TvFocusable(
      onPressed: () {
        if (isSelected) return;
        setState(() => _showLines = lines);
        if (!lines) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _jumpToFocused();
          });
        }
      },
      borderRadius: BorderRadius.circular(16),
      focusScale: 1,
      enableGlow: false,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor : context.tvHighlightColor(0.08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected
                ? context.tvTextColor
                : context.tvTextSecondaryColor,
            fontSize: 13,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  /// 下半部分：带 16:9 剧照的选集卡片横向列表，上下共享图片数据
  Widget _buildHorizontalEpisodeList(Color primaryColor) {
    if (_episodes.isEmpty) {
      return Center(
        child: Text(
          '暂无剧集',
          style: TextStyle(color: context.tvTextSecondaryColor, fontSize: 16),
        ),
      );
    }

    return ListView.builder(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      itemExtent: _cardExtent,
      itemCount: _episodes.length,
      findChildIndexCallback: (key) {
        final episode = (key as ValueKey<int>).value;
        return _displayPosition(_numbering.positionOf(episode));
      },
      itemBuilder: (context, index) {
        final episodeIndex = _numbering.indexAt(_displayPosition(index));
        final number = _numbering.numberAt(episodeIndex);
        final item = _episodes[episodeIndex];
        final isPlaying = episodeIndex == widget.currentIndex;
        return KeyedSubtree(
          key: ValueKey(episodeIndex),
          child: Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: TvEpisodeCard(
                number: number,
                rawTitle: item.title,
                bgmId: widget.bgmId,
                tmdbId: widget.tmdbId,
                tvdbId: widget.tvdbId,
                isCurrent: isPlaying,
                showPlayingBadge: isPlaying && widget.onUrlChanged != null,
                autofocus: episodeIndex == _focusedEpisode.value,
                onFocusChange: (focused) {
                  if (focused) _focusedEpisode.value = episodeIndex;
                },
                onPressed: () => widget.onEpisodeSelected(episodeIndex),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLineList(Color primaryColor) {
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      itemCount: _lineIndexes.length,
      itemBuilder: (context, index) {
        final lineIndex = _lineIndexes[index];
        final isSelected = lineIndex == (widget.request.lineIndex ?? 1);
        final lineName =
            widget.request.lineNameAt(lineIndex) ?? '线路 $lineIndex';

        return Padding(
          padding: const EdgeInsets.only(right: 14),
          child: TvFocusable(
            autofocus: isSelected,
            onPressed: () => widget.onUrlChanged?.call(lineIndex),
            borderRadius: BorderRadius.circular(12),
            focusScale: 1.04,
            enableGlow: false,
            focusBorderWidth: 2,
            child: Container(
              width: 160,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: isSelected
                    ? primaryColor.withValues(alpha: 0.2)
                    : context.tvHighlightColor(0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSelected
                      ? primaryColor
                      : context.tvHighlightColor(0.12),
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: isSelected ? primaryColor : context.tvTextHintColor,
                    size: 24,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    lineName,
                    style: TextStyle(
                      color: isSelected ? primaryColor : context.tvTextColor,
                      fontSize: 15,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// TV 选集弹窗与 TV 详情页共用的 16:9 剧照选集卡片。
class TvEpisodeCard extends StatelessWidget {
  const TvEpisodeCard({
    required this.rawTitle,
    required this.onPressed,
    this.number,
    this.fallbackName,
    this.subtitle,
    this.bgmId,
    this.tmdbId,
    this.tvdbId,
    this.fallbackImageUrl = '',
    this.isCurrent = false,
    this.showPlayingBadge = false,
    this.watched = false,
    this.progressFraction = 0,
    this.statusLabel,
    this.height = 110,
    this.autofocus = false,
    this.onFocusChange,
    super.key,
  });

  final int? number;
  final String rawTitle;
  final String? fallbackName;
  final String? subtitle;
  final int? bgmId;
  final int? tmdbId;
  final String? tvdbId;
  final String fallbackImageUrl;
  final bool isCurrent;
  final bool showPlayingBadge;
  final bool watched;
  final double progressFraction;
  final String? statusLabel;
  final double height;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return EpisodeStillBuilder(
      bgmId: bgmId,
      tmdbId: tmdbId,
      tvdbId: tvdbId,
      number: number,
      builder: (context, data) {
        final epName =
            resolveEpisodeDisplayMeta(still: data, preferStillName: true)
                .name ??
            fallbackName ??
            rawTitle;
        final badge = watched ? '已看' : statusLabel;

        return TvFocusable(
          autofocus: autofocus,
          onFocusChange: onFocusChange,
          onPressed: onPressed,
          borderRadius: BorderRadius.circular(12),
          focusScale: 1.06,
          enableGlow: true,
          focusBorderWidth: 2.5,
          child: SizedBox(
            height: height,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                decoration: BoxDecoration(
                  color: context.tvHighlightColor(0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isCurrent
                        ? primaryColor
                        : context.tvHighlightColor(0.12),
                    width: isCurrent ? 1.5 : 0.8,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: EpisodeStillImage(
                          still: data,
                          fallbackUrl: fallbackImageUrl,
                          memCacheWidth:
                              (240 * MediaQuery.devicePixelRatioOf(context))
                                  .ceil(),
                          placeholderColor: context.tvHighlightColor(0.08),
                          fallbackIcon: Icons.play_circle_outline,
                          fallbackIconSize: 32,
                          fallbackIconColor: context.tvTextHintColor,
                        ),
                      ),
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.85),
                              ],
                              stops: const [0.4, 1.0],
                            ),
                          ),
                        ),
                      ),
                      if (showPlayingBadge)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: primaryColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.black,
                              size: 14,
                            ),
                          ),
                        ),
                      if (badge != null && badge.isNotEmpty)
                        Positioned(
                          top: 8,
                          right: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  watched
                                      ? Icons.check_rounded
                                      : Icons.play_arrow_rounded,
                                  color: watched
                                      ? Colors.greenAccent
                                      : primaryColor,
                                  size: 12,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  badge,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Positioned(
                        left: 10,
                        right: 10,
                        bottom: progressFraction > 0 ? 10 : 8,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (number != null)
                              Row(
                                children: [
                                  Text(
                                    'EP $number',
                                    style: TextStyle(
                                      color: isCurrent
                                          ? primaryColor
                                          : Colors.white.withValues(alpha: 0.7),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (subtitle != null &&
                                      subtitle!.isNotEmpty) ...[
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        subtitle!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: progressFraction > 0
                                              ? primaryColor
                                              : Colors.white.withValues(
                                                  alpha: 0.68,
                                                ),
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            const SizedBox(height: 1),
                            Text(
                              epName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (progressFraction > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 3.5,
                          child: ColoredBox(
                            color: Colors.white.withValues(alpha: 0.22),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FractionallySizedBox(
                                widthFactor: progressFraction.clamp(0.0, 1.0),
                                heightFactor: 1.0,
                                child: ColoredBox(color: primaryColor),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
