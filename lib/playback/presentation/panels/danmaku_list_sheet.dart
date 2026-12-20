import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/utils/toast_utils.dart';

/// 弹幕来源与检索面板，可在播放器设置内进入并返回。
class DanmakuListSheet extends StatefulWidget {
  final DanmakuController controller;
  final String? defaultTitle;
  final int? defaultEpisode;
  final bool initialShowSearch;

  /// Closes the inline player panel when opened below the video.
  final VoidCallback? onClose;

  const DanmakuListSheet({
    required this.controller,
    this.defaultTitle,
    this.defaultEpisode,
    this.initialShowSearch = false,
    this.onClose,
    super.key,
  });

  static Future<void> show(
    BuildContext context,
    DanmakuController controller, {
    String? defaultTitle,
    int? defaultEpisode,
    bool initialShowSearch = false,
  }) {
    return showPlayerSettingsPanel(
      context,
      DanmakuListSheet(
        controller: controller,
        defaultTitle: defaultTitle,
        defaultEpisode: defaultEpisode,
        initialShowSearch: initialShowSearch,
      ),
    );
  }

  @override
  State<DanmakuListSheet> createState() => _DanmakuListSheetState();
}

class _DanmakuListSheetState extends State<DanmakuListSheet> {
  final _searchController = TextEditingController();
  late bool _showSearch;
  Future<List<BgmInfo>>? _search;
  BgmInfo? _selectedSubject;
  Future<List<int>>? _episodes;
  ({int subject, int episode, SourceOperation token})? _loading;
  BgmInfo? _matchedSubject;
  int? _matchedEpisode;

  @override
  void initState() {
    super.initState();
    _showSearch = widget.initialShowSearch;
    _searchController.text = widget.defaultTitle?.trim() ?? '';
    if (_showSearch) _doSearch(_searchController.text);
  }

  @override
  void dispose() {
    _loading?.token.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _doSearch(String keyword) {
    final clean = keyword.trim();
    if (clean.isEmpty) return;
    setState(() {
      _selectedSubject = null;
      _episodes = null;
      _search = searchBgmSubjects(clean)..ignore();
    });
  }

  Future<void> _loadDanmaku(BgmInfo subject, int episode) async {
    final token = SourceOperation();
    setState(
      () => _loading = (
        subject: subject.subjectId!,
        episode: episode,
        token: token,
      ),
    );
    final danmaku = AppScope.of(context).danmaku;
    final loaded = await widget.controller.load(
      (token) => danmaku.fetch(
        subjectId: subject.subjectId!,
        episodeNumber: episode,
        title: subject.displayTitle,
        abortTrigger: token.whenCancelled,
      ),
      cancelToken: token,
    );
    if (!mounted || _loading?.token != token) return;
    setState(() {
      _loading = null;
      if (loaded) {
        _matchedSubject = subject;
        _matchedEpisode = episode;
        _showSearch = false;
      }
    });
    if (loaded) {
      final count = widget.controller.items.length;
      showSnackBar(
        '已关联《${subject.displayTitle}》第 $episode 话 (${count == 0 ? "无弹幕" : "$count 条弹幕"})',
      );
    }
  }

  void _toggleSearch(AsyncSnapshot<List<BgmInfo>> search) {
    setState(() => _showSearch = !_showSearch);
    if (_showSearch &&
        search.connectionState != ConnectionState.waiting &&
        (search.data?.isEmpty ?? true)) {
      _doSearch(_searchController.text);
    }
  }

  Color get _muted => Theme.of(context).colorScheme.onSurfaceVariant;
  TextStyle get _sectionStyle => TextStyle(
    color: Theme.of(context).colorScheme.onSurface,
    fontSize: 16,
    fontWeight: FontWeight.w700,
  );

  ButtonStyle _buttonStyle(BuildContext context, {bool selected = false}) {
    final colors = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      backgroundColor: selected
          ? colors.primary
          : colors.secondaryContainer.withValues(alpha: 0.66),
      foregroundColor: selected
          ? colors.onPrimary
          : colors.onSecondaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      side: BorderSide(
        color: selected
            ? Colors.transparent
            : colors.outlineVariant.withValues(alpha: 0.6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<BgmInfo>>(
    future: _search,
    builder: (context, search) => _buildPanel(search),
  );

  Widget _buildPanel(AsyncSnapshot<List<BgmInfo>> search) {
    final matchedTitle =
        _matchedSubject?.nameCn ??
        _matchedSubject?.name ??
        widget.defaultTitle ??
        '未指定番剧';
    final matchedEpisode = _matchedEpisode ?? widget.defaultEpisode;
    final colors = Theme.of(context).colorScheme;
    final header = SliverToBoxAdapter(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前匹配', style: TextStyle(color: _muted, fontSize: 14)),
          const SizedBox(height: 8),
          Text(
            '$matchedTitle · ${matchedEpisode == null ? "未指定集数" : "第 ${matchedEpisode.toString().padLeft(2, '0')} 话"}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _sectionStyle.copyWith(height: 1.5),
          ),
          const SizedBox(height: 8),
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.controller.loadStatus,
                  style: TextStyle(color: _muted, fontSize: 14),
                ),
                if (widget.controller.loading)
                  const LinearProgressIndicator(semanticsLabel: '正在加载弹幕'),
              ],
            ),
          ),
          Divider(height: 40, color: colors.outlineVariant),
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('时间偏移', style: _sectionStyle)),
                    TextButton(
                      onPressed: () => widget.controller.setTimeOffset(0),
                      child: const Text('重置'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    _buildOffsetButton(-0.5),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${widget.controller.timeOffset.toStringAsFixed(1)}s',
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    _buildOffsetButton(0.5),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '负值提前，正值延后',
                  style: TextStyle(color: _muted, fontSize: 13),
                ),
              ],
            ),
          ),
          Divider(height: 40, color: colors.outlineVariant),
          Semantics(
            expanded: _showSearch,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: () => _toggleSearch(search),
              title: Text('手动检索', style: _sectionStyle),
              subtitle: Text(
                '匹配不正确时，重新选择番剧与集数',
                style: TextStyle(color: _muted, fontSize: 13),
              ),
              trailing: Icon(
                _showSearch
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
              ),
            ),
          ),
          if (_showSearch) const SizedBox(height: 8),
        ],
      ),
    );
    final body = CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          sliver: SliverMainAxisGroup(
            slivers: [header, if (_showSearch) ..._searchSlivers(search)],
          ),
        ),
      ],
    );
    final close = widget.onClose;
    if (close == null) return PanelContainer(title: '弹幕管理', child: body);
    return Scaffold(
      primary: false,
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        primary: false,
        title: const Text('弹幕管理'),
        actions: [CloseButton(onPressed: close)],
      ),
      body: SafeArea(top: false, child: body),
    );
  }

  Widget _buildOffsetButton(double delta) => Expanded(
    child: FilledButton(
      style: _buttonStyle(context),
      onPressed: () => widget.controller.setTimeOffset(
        (widget.controller.timeOffset * 10 + delta * 10).round() / 10,
      ),
      child: Text('${delta > 0 ? "+" : ""}${delta}s'),
    ),
  );

  List<Widget> _searchSlivers(AsyncSnapshot<List<BgmInfo>> search) {
    final done = search.connectionState == ConnectionState.done;
    final results = done ? search.data ?? const <BgmInfo>[] : const <BgmInfo>[];
    final searching = search.connectionState == ConnectionState.waiting;
    final subject = _selectedSubject ?? results.firstOrNull;
    if (subject != null) {
      _episodes ??= getBgmEpisodes(subject.subjectId!).then(
        (episodes) => [
          for (final ep in episodes)
            if (ep['sort'] case final num sort
                when sort > 0 && sort == sort.truncate())
              sort.toInt(),
        ],
      )..ignore();
    }
    final colors = Theme.of(context).colorScheme;
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onSubmitted: _doSearch,
          style: TextStyle(color: colors.onSurface, fontSize: 15),
          decoration: InputDecoration(
            hintText: '输入番剧名称搜索...',
            hintStyle: TextStyle(color: _muted),
            filled: true,
            fillColor: colors.secondaryContainer.withValues(alpha: 0.66),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: colors.primary),
            ),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '清空',
                  onPressed: _searchController.clear,
                  icon: const Icon(Icons.clear),
                ),
                IconButton(
                  tooltip: '检索',
                  onPressed: searching
                      ? null
                      : () => _doSearch(_searchController.text),
                  icon: const Icon(Icons.search),
                ),
              ],
            ),
          ),
        ),
        if (searching)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(semanticsLabel: '正在检索番剧'),
          ),
        if (done && results.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              search.hasError ? '搜索失败: ${search.error}' : '未找到相关番剧',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (results.isNotEmpty) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Material(
              color: colors.onSurface.withValues(alpha: 0.025),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 224),
                child: ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: results.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: colors.outlineVariant),
                  itemBuilder: (context, index) {
                    final item = results[index];
                    final selected = subject?.subjectId == item.subjectId;
                    return Semantics(
                      selected: selected,
                      child: ListTile(
                        onTap: () {
                          if (selected) return;
                          setState(() {
                            _selectedSubject = item;
                            _episodes = null;
                          });
                        },
                        selected: selected,
                        selectedTileColor: colors.primary.withValues(
                          alpha: 0.16,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                        ),
                        minTileHeight: 48,
                        minLeadingWidth: 20,
                        horizontalTitleGap: 12,
                        leading: selected
                            ? Icon(
                                Icons.check_circle_rounded,
                                color: colors.primary,
                                size: 22,
                              )
                            : const SizedBox(width: 22),
                        title: Text(
                          item.nameCn ?? item.name ?? '未知',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
        if (subject != null) ...[
          const SizedBox(height: 20),
          Text(
            '选择集数',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
    return [
      SliverToBoxAdapter(child: form),
      if (subject != null) ...[
        FutureBuilder<List<int>>(
          future: _episodes,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SliverToBoxAdapter(
                child: LinearProgressIndicator(semanticsLabel: '正在加载集数'),
              );
            }
            if (snapshot.hasError) {
              return const SliverToBoxAdapter(child: Text('剧集加载失败'));
            }
            final episodes = snapshot.requireData;
            if (episodes.isEmpty) {
              return const SliverToBoxAdapter(child: Text('暂无集数信息'));
            }
            final matchesSubject = _matchedSubject != null
                ? _matchedSubject!.subjectId == subject.subjectId
                : subject.searchTitles.contains(widget.defaultTitle?.trim());
            final selected = matchesSubject
                ? _matchedEpisode ?? widget.defaultEpisode
                : null;
            return SliverLayoutBuilder(
              builder: (context, constraints) {
                final label = Theme.of(context).textTheme.labelLarge;
                final fontSize = label?.fontSize ?? 14;
                final textSize = MediaQuery.textScalerOf(
                  context,
                ).scale(fontSize);
                final minWidth = 64 * textSize / fontSize;
                final columns =
                    ((constraints.crossAxisExtent + 8) / (minWidth + 8))
                        .floor()
                        .clamp(1, 6);
                return SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    mainAxisExtent: math.max(
                      kMinInteractiveDimension,
                      textSize * (label?.height ?? 1) + 24,
                    ),
                  ),
                  itemCount: episodes.length,
                  itemBuilder: (_, index) {
                    final episode = episodes[index];
                    return _buildEpisodeButton(
                      subject,
                      episode,
                      selected == episode,
                    );
                  },
                );
              },
            );
          },
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              '点击集数即可重新关联弹幕',
              style: TextStyle(color: _muted, fontSize: 13),
            ),
          ),
        ),
      ],
    ];
  }

  Widget _buildEpisodeButton(BgmInfo subject, int episode, bool selected) {
    final loading =
        _loading?.subject == subject.subjectId && _loading?.episode == episode;
    return Semantics(
      selected: selected,
      label: '第 $episode 话${loading ? "，正在关联" : ""}',
      child: FilledButton(
        style: _buttonStyle(context, selected: selected),
        onPressed: loading ? null : () => _loadDanmaku(subject, episode),
        child: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(episode.toString().padLeft(2, '0')),
      ),
    );
  }
}
