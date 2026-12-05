import 'dart:async';
import 'dart:convert';

import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/services/matching/source_match_engine.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:flutter/widgets.dart';

enum SearchStatus { history, loading, done }

class AnimeSearchController {
  AnimeSearchController({String? initialKeyword, int? initialSource})
    : input = TextEditingController(text: initialKeyword) {
    _ready = reloadSources(initialSource: initialSource);
    if (input.text.trim().isNotEmpty) submit();
  }

  static const aggregateSourceIndex = 1;
  static const _historyKey = 'search_history';
  static const _historyLimit = 15;
  static const _defaultSources = [
    (key: 'bgm', label: 'BGM'),
    (key: 'all', label: '聚合搜索'),
  ];

  final TextEditingController input;
  final sources = ValueNotifier((items: _defaultSources, selected: 0));
  final status = ValueNotifier(SearchStatus.history);
  final results = FilteredPages<Map<String, dynamic>>(ContentFilter.isNsfw);
  final history = ValueNotifier(_readHistory());

  late final Future<void> _ready;
  ({String query, SourceOperation operation, Future<void> done})? _active;
  Timer? _debounce;
  bool _disposed = false;

  Future<void> reloadSources({int? initialSource}) async {
    try {
      await sourceRepository.init();
    } catch (error) {
      Log.w('Search', '加载搜索源失败: $error');
      return;
    }
    if (_disposed) return;
    final previous = sources.value;
    final items = [
      ..._defaultSources,
      for (final source in sourceCatalog.enabledBuiltinSources)
        (key: source.key, label: source.displayName),
      for (final source in sourceCatalog.enabledCustomSources)
        (key: AdapterRegistry.customSourceKey(source.id), label: source.name),
    ];
    final selectedKey = previous.items[previous.selected].key;
    final index = initialSource != null && previous.selected == 0
        ? initialSource
        : items.indexWhere((item) => item.key == selectedKey);
    sources.value = (
      items: items,
      selected: index >= 0 && index < items.length ? index : 0,
    );
  }

  void selectSource(int index) {
    final current = sources.value;
    if (current.selected == index) return;
    cancel();
    sources.value = (items: current.items, selected: index);
    submit();
  }

  void edit(String text) {
    final query = text.trim();
    if (query == _active?.query) return;
    if (query.isEmpty) {
      submit();
    } else {
      cancel();
      _debounce = Timer(const Duration(milliseconds: 300), submit);
    }
  }

  void cancel() {
    _debounce?.cancel();
    _active?.operation.cancel();
    _active = null;
  }

  Future<void> submit() {
    final query = input.text.trim();
    final active = _active;
    if (active != null && query == active.query) return active.done;
    cancel();
    if (results.length != 0) results.addPage(const [], reset: true);
    if (query.isEmpty) {
      status.value = SearchStatus.history;
      return Future.value();
    }

    final operation = SourceOperation();
    final done = _search(query, operation);
    _active = (query: query, operation: operation, done: done);
    status.value = SearchStatus.loading;
    return done;
  }

  Future<void> _search(String query, SourceOperation operation) async {
    try {
      await _ready;
      if (operation.isCancelled) return;
      final catalog = sources.value;
      final key = catalog.items[catalog.selected].key;
      if (query.startsWith('gv') && query.length > 2) {
        final id = int.tryParse(query.substring(2));
        if (id == null) return;
        final abort = Completer<void>();
        final detach = operation.token.onCancel(abort.complete);
        try {
          final post = await getPostDetail(id, abortTrigger: abort.future);
          if (!operation.isCancelled) results.addPage([post]);
        } finally {
          detach();
        }
        return;
      }

      if (key == 'bgm') {
        final subjects = await operation.wait(searchBgmSubjects(query));
        if (operation.isCancelled) return;
        results.addPage([
          for (final subject in subjects)
            {
              'source': 'bgm',
              'bgmId': subject.subjectId,
              'title': subject.displayTitle.isEmpty
                  ? '未知标题'
                  : subject.displayTitle,
              'subtitle':
                  subject.nameCn != null &&
                      subject.name != null &&
                      subject.name != subject.nameCn
                  ? subject.name
                  : subject.summary ?? '暂无描述',
              'bgmImageUrl': BgmUtils.bgmCoverProxyUrl(subject.subjectId!),
              'nsfw': subject.nsfw,
              'score': ?subject.score,
            },
        ]);
      } else if (key == 'all') {
        await runConcurrent(catalog.items.length - _defaultSources.length, 4, (
          index,
        ) async {
          if (operation.isCancelled) return;
          final key = catalog.items[index + _defaultSources.length].key;
          final source = SourceOperation(
            parent: operation,
            timeout: SourceMatchEngine.sourceSearchBudget,
          );
          try {
            await _searchSource(key, query, source, enhance: false);
          } catch (error) {
            if (!operation.isCancelled) Log.w('Search', '搜索 $key 失败: $error');
          } finally {
            source.close();
          }
        });
      } else {
        await _searchSource(
          key,
          query,
          operation,
          enhance: !AdapterRegistry.isCustomSource(key),
        );
      }

      if (!operation.isCancelled && history.value.firstOrNull != query) {
        _saveHistory([
          query,
          ...history.value
              .where((item) => item != query)
              .take(_historyLimit - 1),
        ]);
      }
    } catch (error) {
      if (!operation.isCancelled) Log.w('Search', '搜索 $query 失败: $error');
    } finally {
      operation.close();
      if (!operation.isCancelled) {
        _active = null;
        status.value = SearchStatus.done;
      }
    }
  }

  Future<void> _searchSource(
    String key,
    String query,
    SourceOperation operation, {
    required bool enhance,
  }) async {
    final items = await operation.run(
      () => sourceRepository.search(
        key,
        query,
        fallbackDescription: '暂无描述',
        skipBgmEnhancement: !enhance,
      ),
    );
    if (!operation.isCancelled && items.isNotEmpty) {
      results.addPage([for (final item in items) item.toLegacyMap()]);
    }
  }

  static List<String> _readHistory() {
    final stored = Instances.sp.getString(_historyKey);
    if (stored == null) return const [];
    try {
      final decoded = jsonDecode(stored);
      if (decoded is! List) return const [];
      final entries = <String>{};
      for (final item in decoded) {
        final term = item.toString().trim();
        if (term.isNotEmpty) entries.add(term);
        if (entries.length == _historyLimit) break;
      }
      return entries.toList();
    } on FormatException {
      return const [];
    }
  }

  void _saveHistory(List<String> entries) {
    history.value = entries;
    if (entries.isEmpty) {
      Instances.sp.remove(_historyKey);
    } else {
      Instances.sp.setString(_historyKey, jsonEncode(entries));
    }
  }

  void removeHistory(String term) =>
      _saveHistory([...history.value]..remove(term));
  void clearHistory() => _saveHistory(const []);

  void dispose() {
    _disposed = true;
    cancel();
    input.dispose();
    sources.dispose();
    status.dispose();
    history.dispose();
    results.dispose();
  }
}
