import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/services/playback/playback_content.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:baka/services/playback/episode_numbering.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';

const _kSearchThreshold = 12;
const _kSidebarWidth = 300.0;

/// 选集/缓存选择面板：全屏播放时为右侧栏，否则为底部弹层。
Future<int?> showEpisodeListDialog({
  required BuildContext context,
  required PlaybackContent content,
  bool isFullScreen = false,
  bool startInDownloadMode = false,
  ValueChanged<int>? onLineChanged,
  Future<bool> Function(int episodeIndex, bool watched)? onSetEpisodeWatched,
}) {
  final panel = _EpisodeListDialog(
    content: content,
    request: content.request.copyWith(),
    isFullScreen: isFullScreen,
    startInDownloadMode: startInDownloadMode,
    onLineChanged: onLineChanged,
    onSetEpisodeWatched: onSetEpisodeWatched,
  );

  if (isFullScreen) {
    return showGeneralDialog<int>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '选集',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 250),
      pageBuilder: (_, _, _) =>
          Align(alignment: Alignment.centerRight, child: panel),
      transitionBuilder: (_, animation, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      ),
    );
  }

  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    clipBehavior: Clip.antiAlias,
    builder: (_) => panel,
  );
}

class _EpisodeListDialog extends StatefulWidget {
  const _EpisodeListDialog({
    required this.content,
    required this.request,
    required this.isFullScreen,
    required this.startInDownloadMode,
    this.onLineChanged,
    this.onSetEpisodeWatched,
  });

  final PlaybackContent content;
  final PlaybackRequest request;
  final bool isFullScreen;
  final bool startInDownloadMode;
  final ValueChanged<int>? onLineChanged;
  final Future<bool> Function(int, bool)? onSetEpisodeWatched;

  @override
  State<_EpisodeListDialog> createState() => _EpisodeListDialogState();
}

class _EpisodeListDialogState extends State<_EpisodeListDialog> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  bool _sortAscending = true;
  late bool _downloadMode;
  final Set<int> _selected = {};

  Set<int>? _queuedIndexes;
  late final _numbering = EpisodeNumbering.forEpisodes(widget.request.episodes);

  final Set<int> _marking = {};
  List<int>? _visibleIndexes;
  int get _currentIndex => widget.request.episodeIndex ?? 0;
  late final List<int> _lineIndexes =
      _currentIndex < 0 || _currentIndex >= widget.request.episodes.length
      ? const []
      : widget.request.episodes[_currentIndex].availableLineIndexes.toList(
          growable: false,
        );

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    _downloadMode = widget.startInDownloadMode;
    if (_downloadMode) _loadQueuedEpisodes();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadQueuedEpisodes() async {
    await downloads.init();
    if (!mounted || !_downloadMode) return;
    final prefix = widget.request.downloadTaskPrefix;
    setState(() {
      _queuedIndexes = {
        for (final task in downloads.tasks)
          if (task.episodeIndex case final episode?)
            if (episode > 0 &&
                episode <= widget.request.episodes.length &&
                task.id == '$prefix$episode')
              episode - 1,
      };
    });
  }

  void _onSearchChanged() {
    final query = _searchController.text;
    if (_searchQuery == query) return;
    setState(() {
      final normalized = query.trim().toLowerCase();
      if (normalized != _searchQuery.trim().toLowerCase()) {
        _visibleIndexes = normalized.isEmpty
            ? null
            : PlaybackEpisodeCatalog.filterIndexes(
                widget.request.episodes,
                searchQuery: normalized,
                ascending: true,
              );
      }
      _searchQuery = query;
    });
  }

  bool get _isAllSelected =>
      _selected.isNotEmpty &&
      _selected.length ==
          widget.request.episodes.length - _queuedIndexes!.length;

  bool get _canSwitchLine =>
      !_downloadMode && widget.onLineChanged != null && _lineIndexes.length > 1;

  String _lineName(int lineIndex) {
    final names = widget.request.sourceNames;
    if (names != null && lineIndex > 0 && lineIndex <= names.length) {
      final name = names[lineIndex - 1].trim();
      if (name.isNotEmpty) return name;
    }
    return '线路 $lineIndex';
  }

  void _toggleDownloadMode() {
    HapticFeedback.lightImpact();
    setState(() {
      _downloadMode = !_downloadMode;
      _queuedIndexes = null;
      _selected.clear();
    });
    if (_downloadMode) _loadQueuedEpisodes();
  }

  void _toggleSelectAll() {
    setState(() {
      if (_isAllSelected) {
        _selected.clear();
      } else {
        _selected.clear();
        for (var i = 0; i < widget.request.episodes.length; i++) {
          if (!_queuedIndexes!.contains(i)) _selected.add(i);
        }
      }
    });
  }

  void _selectLine(int lineIndex) {
    if (lineIndex == (widget.request.lineIndex ?? 1)) return;
    HapticFeedback.selectionClick();
    widget.onLineChanged?.call(lineIndex);
    Navigator.pop(context);
  }

  void _submitDownload() {
    if (_selected.isEmpty) return;
    final indices = _isAllSelected
        ? [
            for (var i = 0; i < widget.request.episodes.length; i++)
              if (!_queuedIndexes!.contains(i)) i,
          ]
        : (_selected.toList()..sort());
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('开始在后台解析 ${indices.length} 集')));
    final content = widget.content;
    unawaited(
      downloads.enqueueEpisodes(
        widget.request,
        indices,
        sources: content.sources,
        bgmInfo: content.ensureBgmInfo(),
        cover: content.coverImageUrl,
      ),
    );
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isFullScreen) {
      return Material(
        color: Colors.black.withValues(alpha: 0.88),
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: _kSidebarWidth,
          height: double.infinity,
          child: SafeArea(
            left: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: _buildBody(Colors.white),
            ),
          ),
        ),
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _buildBody(null),
        ),
      ),
    );
  }

  /// 集号：Bangumi 与弹幕都按它记账，而不是源数组的下标。
  int _episodeNumber(int index) => _numbering.numberAt(index) ?? index + 1;

  Future<void> _toggleWatched(int index) async {
    if (!identical(widget.request.episodes, widget.content.videoList)) return;
    final setter = widget.onSetEpisodeWatched;
    if (setter == null || !_marking.add(index)) return;
    HapticFeedback.selectionClick();
    try {
      await setter(index, !widget.content.isEpisodeWatched(index));
    } finally {
      _marking.remove(index);
      if (mounted) setState(() {});
    }
  }

  Widget _buildBody(Color? textColor) {
    final showSearch =
        widget.request.episodes.length > _kSearchThreshold && !_downloadMode;
    final visible = _downloadMode ? null : _visibleIndexes;
    final count = visible?.length ?? widget.request.episodes.length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(textColor),
        if (_canSwitchLine) ...[
          _buildLineChips(textColor),
          const SizedBox(height: 10),
        ],
        if (showSearch) ...[
          _buildSearchField(textColor),
          const SizedBox(height: 10),
        ],
        Flexible(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 宽屏用带剧照的卡片，手机上仍用原来的紧凑格子。
              final cards = !_downloadMode && constraints.maxWidth >= 520;
              return GridView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 16),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cards ? 4 : 3,
                  childAspectRatio: cards ? 1.65 : 1.5,
                  crossAxisSpacing: cards ? 10 : 8,
                  mainAxisSpacing: cards ? 10 : 8,
                ),
                itemCount: count,
                itemBuilder: (_, i) {
                  final position = _sortAscending ? i : count - 1 - i;
                  final index = visible?[position] ?? position;
                  return cards
                      ? _buildCardItem(index, textColor)
                      : _buildItem(index, textColor);
                },
              );
            },
          ),
        ),
        if (_downloadMode)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton(
                onPressed: _selected.isEmpty ? null : _submitDownload,
                child: Text(
                  _selected.isEmpty
                      ? '请选择要缓存的集数'
                      : '开始缓存 (${_selected.length})',
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildHeader(Color? textColor) {
    final muted = (textColor ?? Theme.of(context).colorScheme.onSurface)
        .withValues(alpha: 0.5);

    return Row(
      children: [
        Text(
          _downloadMode ? '缓存' : '选集',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: textColor,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${_episodeNumber(_currentIndex)} / ${widget.request.episodes.length}',
          style: TextStyle(fontSize: 12, color: muted),
        ),
        const Spacer(),
        if (_downloadMode)
          TextButton(
            onPressed: _queuedIndexes == null ? null : _toggleSelectAll,
            style: textColor == null
                ? null
                : TextButton.styleFrom(foregroundColor: textColor),
            child: Text(_isAllSelected ? '取消全选' : '全选'),
          )
        else
          IconButton(
            onPressed: () => setState(() {
              _sortAscending = !_sortAscending;
            }),
            icon: Icon(
              _sortAscending ? Icons.arrow_upward : Icons.arrow_downward,
              size: 20,
              color: textColor,
            ),
          ),
        IconButton(
          onPressed: _toggleDownloadMode,
          icon: Icon(
            _downloadMode ? Icons.close_rounded : Icons.download_rounded,
            size: 20,
            color: textColor,
          ),
        ),
        if (!_downloadMode)
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.close, size: 20, color: textColor),
          ),
      ],
    );
  }

  Widget _buildLineChips(Color? textColor) {
    final theme = Theme.of(context);
    final base = textColor ?? theme.colorScheme.onSurface;
    final primary = theme.colorScheme.primary;
    final current = widget.request.lineIndex ?? 1;

    return SizedBox(
      height: 32,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _lineIndexes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, index) {
          final lineIndex = _lineIndexes[index];
          final selected = lineIndex == current;
          return InkWell(
            onTap: selected ? null : () => _selectLine(lineIndex),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 132),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? primary.withValues(alpha: 0.15)
                    : base.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                _lineName(lineIndex),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected
                      ? (textColor ?? primary)
                      : base.withValues(alpha: 0.7),
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchField(Color? textColor) {
    final base = textColor ?? Theme.of(context).colorScheme.onSurface;

    return SizedBox(
      height: 36,
      child: TextField(
        controller: _searchController,
        style: TextStyle(color: textColor, fontSize: 13),
        decoration: InputDecoration(
          hintText: '搜索剧集',
          hintStyle: TextStyle(
            color: base.withValues(alpha: 0.4),
            fontSize: 13,
          ),
          prefixIcon: Icon(
            Icons.search,
            size: 18,
            color: base.withValues(alpha: 0.4),
          ),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  onPressed: _searchController.clear,
                  icon: Icon(
                    Icons.close,
                    size: 16,
                    color: base.withValues(alpha: 0.5),
                  ),
                ),
          filled: true,
          fillColor: base.withValues(alpha: 0.06),
          isDense: true,
          contentPadding: EdgeInsets.zero,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Widget _buildCardItem(int index, Color? textColor) {
    final theme = Theme.of(context);
    final bgmId = widget.content.bgmInfo.subjectId;
    final number = _numbering.numberAt(index);
    final detail = findBgmEpisode(widget.content.bgmEpisodes, number);
    final name = trimmed(detail?['name_cn']) ?? trimmed(detail?['name']);
    return _EpisodeCard(
      title: number != null && name != null
          ? '${number.toString().padLeft(2, '0')}  $name'
          : trimmed(widget.request.episodes[index].title) ?? '未命名分集',
      selected: index == _currentIndex,
      watched: widget.content.isEpisodeWatched(index),
      still: bgmId != null && bgmId > 0 && number != null
          ? AniBakaApi.getEpisodeStills(bgmId: bgmId, episode: number)
          : null,
      cover: widget.content.coverImageUrl,
      base: textColor ?? theme.colorScheme.onSurface,
      accent: theme.colorScheme.primary,
      onTap: () => Navigator.pop(context, index),
      onLongPress: widget.onSetEpisodeWatched == null
          ? null
          : () => _toggleWatched(index),
    );
  }

  Widget _buildItem(int index, Color? textColor) {
    final rawTitle = widget.request.episodes[index].title;

    if (_downloadMode) {
      final selected = _selected.contains(index);
      return EpisodeItem(
        index: index,
        rawTitle: rawTitle,
        number: _numbering.numberAt(index),
        isDownloadMode: true,
        isQueued: _queuedIndexes?.contains(index) ?? false,
        isDownloadSelected: selected,
        textColor: textColor,
        onTap: _queuedIndexes == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                setState(() {
                  if (selected) {
                    _selected.remove(index);
                  } else {
                    _selected.add(index);
                  }
                });
              },
      );
    }

    return EpisodeItem(
      index: index,
      rawTitle: rawTitle,
      isSelected: index == _currentIndex,
      number: _numbering.numberAt(index),
      isWatched: widget.content.isEpisodeWatched(index),
      textColor: textColor,
      onTap: () => Navigator.pop(context, index),
      onLongPress: widget.onSetEpisodeWatched == null
          ? null
          : () => _toggleWatched(index),
    );
  }
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.title,
    required this.selected,
    required this.watched,
    required this.still,
    required this.cover,
    required this.base,
    required this.accent,
    required this.onTap,
    required this.onLongPress,
  });

  final String title;
  final bool selected;
  final bool watched;
  final Future<Map<String, dynamic>?>? still;
  final String? cover;
  final Color base;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  Widget _buildStill() {
    final placeholder = Container(
      color: base.withValues(alpha: 0.08),
      alignment: Alignment.center,
      child: Icon(
        Icons.movie_outlined,
        size: 20,
        color: base.withValues(alpha: 0.28),
      ),
    );
    Widget image(String? url, Widget fallback) {
      if (url == null || url.isEmpty) return fallback;
      return CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        memCacheWidth: 320,
        fadeInDuration: const Duration(milliseconds: 150),
        placeholder: (_, _) => fallback,
        errorWidget: (_, _, _) => fallback,
      );
    }

    final fallback = image(cover, placeholder);
    if (still == null) return fallback;
    return FutureBuilder<Map<String, dynamic>?>(
      key: ObjectKey(still),
      future: still,
      builder: (_, snapshot) => image(
        trimmed(snapshot.data?['still_thumb']) ??
            trimmed(snapshot.data?['still_url']),
        fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dimmed = watched && !selected;
    final radius = BorderRadius.circular(10);
    return Material(
      color: base.withValues(alpha: 0.07),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(opacity: dimmed ? 0.5 : 1, child: _buildStill()),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.4, 1],
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.78),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 7,
              right: 7,
              bottom: 6,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: dimmed ? Colors.white60 : Colors.white,
                ),
              ),
            ),
            if (watched)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.check_rounded,
                    size: 12,
                    color: Colors.white,
                  ),
                ),
              ),
            if (selected)
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(color: accent, width: 2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
