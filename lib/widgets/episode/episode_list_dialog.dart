import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/app/app_scope.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/domain/playback_episode.dart';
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
  _EpisodeListDialog({
    required this.content,
    required this.isFullScreen,
    required this.startInDownloadMode,
    this.onLineChanged,
    this.onSetEpisodeWatched,
  }) : request = content.request,
       currentIndex = content.currPlayIndex;

  final PlaybackContent content;
  final PlaybackRequest request;
  final int currentIndex;
  final bool isFullScreen;
  final bool startInDownloadMode;
  final ValueChanged<int>? onLineChanged;
  final Future<bool> Function(int, bool)? onSetEpisodeWatched;

  @override
  State<_EpisodeListDialog> createState() => _EpisodeListDialogState();
}

class _EpisodeListDialogState extends State<_EpisodeListDialog> {
  final _searchController = TextEditingController();
  String _query = '';
  bool _sortAscending = true;
  late bool _downloadMode;
  bool _selectByDefault = false;
  final _exceptions = <int>{};

  Set<int>? _queuedIndexes;
  late final _numbering = widget.request.numbering;

  final Set<int> _marking = {};
  List<int>? _visibleIndexes;
  bool get _currentRequest => identical(widget.request, widget.content.request);
  late final _lineIndexes = widget.request.lineIndexesAt(widget.currentIndex);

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
    final downloads = AppScope.of(context).downloads;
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
    final query = _searchController.text.trim().toLowerCase();
    if (_query == query) return;
    setState(() {
      _query = query;
      _visibleIndexes = query.isEmpty
          ? null
          : PlaybackEpisodeCatalog.filterIndexes(
              widget.request.episodes,
              query,
            );
    });
  }

  int get _availableCount => _queuedIndexes == null
      ? 0
      : widget.request.episodes.length - _queuedIndexes!.length;
  int get _selectedCount => _selectByDefault
      ? _availableCount - _exceptions.length
      : _exceptions.length;
  bool _isSelected(int index) =>
      _selectByDefault != _exceptions.contains(index);

  bool get _canSwitchLine =>
      !_downloadMode && widget.onLineChanged != null && _lineIndexes.length > 1;

  void _toggleDownloadMode() {
    HapticFeedback.lightImpact();
    setState(() {
      _downloadMode = !_downloadMode;
      _queuedIndexes = null;
      _selectByDefault = false;
      _exceptions.clear();
    });
    if (_downloadMode) _loadQueuedEpisodes();
  }

  void _selectAll(Iterable<int>? filtered, bool selected) {
    setState(() {
      if (filtered == null) {
        _selectByDefault = selected;
        _exceptions.clear();
      } else if (selected == _selectByDefault) {
        _exceptions.removeAll(filtered);
      } else {
        _exceptions.addAll(filtered);
      }
    });
  }

  void _selectLine(int lineIndex) {
    if (!_currentRequest ||
        widget.currentIndex != widget.content.currPlayIndex) {
      Navigator.pop(context);
      return;
    }
    HapticFeedback.selectionClick();
    widget.onLineChanged?.call(lineIndex);
    Navigator.pop(context);
  }

  void _submitDownload() {
    final count = _selectedCount;
    if (count == 0) return;
    if (!_currentRequest) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('播放源已切换，请重新选择缓存剧集')));
      Navigator.pop(context);
      return;
    }
    final queued = _queuedIndexes!;
    final Iterable<int> indices;
    if (_selectByDefault) {
      final excluded = _exceptions.toSet();
      indices = Iterable<int>.generate(
        widget.request.episodes.length,
      ).where((i) => !queued.contains(i) && !excluded.contains(i));
    } else {
      indices = _exceptions.toList()..sort();
    }
    HapticFeedback.mediumImpact();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('开始在后台解析 $count 集')));
    final content = widget.content;
    final downloads = AppScope.of(context).downloads;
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

  Future<void> _toggleWatched(int index) async {
    if (!_currentRequest) return;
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
    final showSearch = widget.request.episodes.length > _kSearchThreshold;
    final visible = _visibleIndexes;
    final count = visible?.length ?? widget.request.episodes.length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(textColor),
        if (_canSwitchLine) ...[
          EpisodeLineSelector(
            request: widget.request,
            indexes: _lineIndexes,
            onChanged: _selectLine,
            onDarkSurface: widget.isFullScreen,
          ),
          const SizedBox(height: 10),
        ],
        if (showSearch) ...[
          _buildSearchField(textColor),
          const SizedBox(height: 10),
        ],
        Flexible(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = (constraints.maxWidth / 136).floor().clamp(2, 4);
              return GridView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 16),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  childAspectRatio: 16 / 9,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: count,
                itemBuilder: (_, i) {
                  final position = _sortAscending ? i : count - 1 - i;
                  final index = visible?[position] ?? position;
                  return _buildCardItem(index, textColor);
                },
              );
            },
          ),
        ),
        if (_downloadMode)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _buildDownloadActions(textColor),
          ),
      ],
    );
  }

  Widget _buildHeader(Color? textColor) {
    final theme = Theme.of(context);
    final muted = (textColor ?? theme.colorScheme.onSurface).withValues(
      alpha: 0.5,
    );

    return Row(
      children: [
        Text(
          _downloadMode ? '缓存' : '选集',
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: textColor,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${widget.request.episodes.isEmpty ? 0 : widget.currentIndex + 1} / ${widget.request.episodes.length}',
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 12,
            color: muted,
          ),
        ),
        const Spacer(),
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

  Widget _buildSearchField(Color? textColor) {
    final theme = Theme.of(context);
    final base = textColor ?? theme.colorScheme.onSurface;
    final style = theme.textTheme.bodyMedium?.copyWith(fontSize: 13);

    return SizedBox(
      height: 36,
      child: TextField(
        controller: _searchController,
        style: style?.copyWith(color: textColor),
        decoration: InputDecoration(
          hintText: '搜索剧集',
          hintStyle: style?.copyWith(color: base.withValues(alpha: 0.4)),
          prefixIcon: Icon(
            Icons.search,
            size: 18,
            color: base.withValues(alpha: 0.4),
          ),
          suffixIcon: _query.isEmpty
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

  Widget _buildDownloadActions(Color? textColor) {
    final filtered = _visibleIndexes?.where(
      (i) => !_queuedIndexes!.contains(i),
    );
    final canSelect = _availableCount > 0 && (filtered?.isNotEmpty ?? true);
    final allSelected =
        canSelect &&
        (filtered?.every(_isSelected) ?? (_selectedCount == _availableCount));
    return Row(
      children: [
        TextButton(
          onPressed: canSelect
              ? () => _selectAll(filtered, !allSelected)
              : null,
          style: TextButton.styleFrom(foregroundColor: textColor),
          child: Text(allSelected ? '取消全选' : '全选'),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SizedBox(
            height: 44,
            child: FilledButton(
              onPressed: _selectedCount == 0 ? null : _submitDownload,
              child: Text(
                _selectedCount == 0 ? '请选择要缓存的集数' : '开始缓存 ($_selectedCount)',
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCardItem(int index, Color? textColor) {
    EpisodeDownloadState? downloadState;
    VoidCallback? onTap, onLongPress;
    if (_downloadMode) {
      if (_queuedIndexes?.contains(index) == true) {
        downloadState = EpisodeDownloadState.queued;
      } else {
        downloadState = _isSelected(index)
            ? EpisodeDownloadState.selected
            : EpisodeDownloadState.available;
        if (_queuedIndexes != null) {
          onTap = () {
            HapticFeedback.selectionClick();
            setState(() {
              if (!_exceptions.remove(index)) _exceptions.add(index);
            });
          };
        }
      }
    } else {
      onTap = () => Navigator.pop(context, index);
      if (widget.onSetEpisodeWatched != null) {
        onLongPress = () => _toggleWatched(index);
      }
    }
    return EpisodeStillCard(
      content: widget.content,
      rawTitle: widget.request.episodes[index].title,
      number: _numbering.numberAt(index),
      watched: widget.content.isEpisodeWatched(index),
      playing: index == widget.currentIndex,
      downloadState: downloadState,
      textColor: textColor,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
