import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/pages/source/source_management_page.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:flutter/material.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, this.k, this.initialSource});

  final String? k;
  final int? initialSource;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static const _layoutKey = 'search_is_vertical_layout';
  late final _search = AnimeSearchController(
    initialKeyword: widget.k,
    initialSource: widget.initialSource,
  );
  late bool _vertical = Instances.sp.getBool(_layoutKey) ?? false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desktop = Instances.isDesktopPlatform;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: desktop,
        toolbarHeight: desktop ? 80 : 70,
        title: Center(
          child: Container(
            constraints: BoxConstraints(
              maxWidth: desktop ? 600 : double.infinity,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: theme.cardColor,
              border: Border.all(
                color: theme.dividerColor.withValues(alpha: 0.1),
              ),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 22, color: theme.hintColor),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _search.input,
                    decoration: const InputDecoration(
                      hintText: '搜索...',
                      border: InputBorder.none,
                    ),
                    textInputAction: TextInputAction.search,
                    onChanged: _search.edit,
                    onSubmitted: (_) => _search.submit(),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: _search.input,
                  builder: (_, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: '清空搜索词',
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () {
                            _search.input.clear();
                            _search.submit();
                          },
                        ),
                ),
                IconButton(
                  tooltip: _vertical ? '切换为横向源列表' : '切换为竖向源列表',
                  icon: Icon(
                    _vertical
                        ? Icons.view_day_outlined
                        : Icons.view_sidebar_outlined,
                    size: 20,
                  ),
                  onPressed: () {
                    setState(() => _vertical = !_vertical);
                    Instances.sp.setBool(_layoutKey, _vertical);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: ValueListenableBuilder(
          valueListenable: _search.status,
          child: _sourceList(),
          builder: (context, status, sources) {
            final showHistory = status == SearchStatus.history;
            final content = Expanded(
              child: showHistory ? _history() : _results(status),
            );
            if (_vertical) return Row(children: [sources!, content]);
            return Column(children: [if (!showHistory) sources!, content]);
          },
        ),
      ),
    );
  }

  Widget _sourceList() {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(_vertical ? 8 : 20);
    return SizedBox(
      width: _vertical ? (Instances.isDesktopPlatform ? 120 : 96) : null,
      height: _vertical ? null : 56,
      child: Material(
        color: _vertical
            ? theme.colorScheme.surfaceContainerLow
            : theme.scaffoldBackgroundColor,
        child: ValueListenableBuilder(
          valueListenable: _search.sources,
          builder: (context, sources, _) => ListView.builder(
            primary: false,
            scrollDirection: _vertical ? Axis.vertical : Axis.horizontal,
            padding: EdgeInsets.symmetric(
              horizontal: _vertical ? 4 : 16,
              vertical: 6,
            ),
            itemCount: sources.items.length + 1,
            itemBuilder: (_, index) {
              if (index == sources.items.length) {
                return IconButton(
                  tooltip: '管理搜索源',
                  icon: const Icon(Icons.settings_outlined, size: 19),
                  onPressed: () async {
                    _search.cancel();
                    await NavigationService.push<void>(
                      context,
                      const SourceManagementPage(),
                    );
                    if (!mounted) return;
                    await _search.reloadSources();
                    if (mounted) _search.submit();
                  },
                );
              }
              final selected = index == sources.selected;
              return Padding(
                padding: const EdgeInsets.all(2),
                child: Semantics(
                  selected: selected,
                  button: true,
                  child: Ink(
                    decoration: selected
                        ? BoxDecoration(
                            color: theme.colorScheme.secondaryContainer,
                            borderRadius: radius,
                          )
                        : null,
                    child: InkWell(
                      borderRadius: radius,
                      onTap: () => _search.selectSource(index),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: _vertical ? 8 : 12,
                          vertical: 8,
                        ),
                        child: Align(
                          alignment: _vertical
                              ? Alignment.centerLeft
                              : Alignment.center,
                          child: Text(
                            sources.items[index].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: selected
                                ? TextStyle(
                                    color:
                                        theme.colorScheme.onSecondaryContainer,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _history() {
    final theme = Theme.of(context);
    return ValueListenableBuilder(
      valueListenable: _search.history,
      builder: (context, history, _) {
        if (history.isEmpty) return const SizedBox.shrink();
        return ListView(
          padding: EdgeInsets.symmetric(
            horizontal: _vertical ? 12 : 24,
            vertical: 8,
          ),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('最近搜索', style: theme.textTheme.titleMedium),
                ),
                TextButton(
                  onPressed: _search.clearHistory,
                  child: Text(
                    '清除',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final term in history)
                  InputChip(
                    label: Text(term),
                    onPressed: () {
                      _search.input.text = term;
                      _search.submit();
                    },
                    onDeleted: () => _search.removeHistory(term),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _results(SearchStatus status) {
    final desktop = Instances.isDesktopPlatform;
    final tablet = context.isTablet;
    final wide = desktop || tablet;
    final grid = _vertical
        ? SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: desktop ? 220 : (tablet ? 180 : 140),
            childAspectRatio: desktop ? 0.68 : (tablet ? 0.65 : 0.62),
            crossAxisSpacing: tablet ? 12 : 8,
            mainAxisSpacing: tablet ? 16 : 10,
          )
        : SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: desktop ? 280 : (tablet ? 250 : 220),
            childAspectRatio: desktop ? 0.65 : 0.58,
            crossAxisSpacing: tablet ? 20 : 16,
            mainAxisSpacing: tablet ? 28 : 24,
          );
    final inset = _vertical ? (wide ? 16.0 : 8.0) : (wide ? 24.0 : 16.0);
    return ValueListenableBuilder(
      valueListenable: _search.results,
      builder: (context, items, _) {
        final loading = status == SearchStatus.loading;
        if (items.isEmpty) {
          return Center(child: Text(loading ? '正在搜索…' : '未找到结果'));
        }
        return Column(
          children: [
            if (loading) Text('已找到 ${items.length} 项，正在搜索其他源…'),
            Expanded(
              child: GridView.builder(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  _vertical ? 12 : 16,
                  inset,
                  40,
                ),
                gridDelegate: grid,
                addAutomaticKeepAlives: false,
                itemCount: items.length,
                itemBuilder: (_, index) {
                  final item = items[index];
                  final adapter = AdapterRegistry.isAdapterSource(
                    item['source'] as String?,
                  );
                  return PostCard(
                    item,
                    onTap: adapter ? () => _openSeries(item) : null,
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openSeries(Map<String, dynamic> item) async {
    final name = item['sourceDisplayName'] ?? item['source'];
    String message;
    try {
      final request = await sourceRepository.buildPlaybackRequest(
        SourceSearchResult.fromLegacy(item),
      );
      if (!mounted) return;
      if (request != null) {
        NavigationService.toPlayback(context, request, autoMatch: false);
        return;
      }
      message = '未找到剧集数据: $name';
    } catch (error) {
      Log.w('Search', '打开 $name 失败: $error');
      message = '打开失败: $name';
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
    }
  }
}
