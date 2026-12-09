import 'dart:async';
import 'dart:convert';

import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_registry.dart';
import 'package:flutter/widgets.dart';

enum SearchStatus { history, loading, done, failed }

class AnimeSearchController {
  AnimeSearchController({
    required this.repository,
    String? initialKeyword,
    int? initialSource,
  }) : input = TextEditingController(text: initialKeyword) {
    _ready = reloadSources(initialSource: initialSource);
    if (input.text.trim().isNotEmpty) submit();
  }

  static const aggregateSourceIndex = 1;
  static const _historyKey = 'search_history';
  static const _historyLimit = 15;
  static final _postId = RegExp(r'^gv([0-9]+)$');
  static const _defaultSources = [
    (key: 'bgm', label: 'BGM'),
    (key: 'all', label: '聚合搜索'),
  ];

  final SourceAdapterService repository;
  final TextEditingController input;
  final sources = ValueNotifier((items: _defaultSources, selected: 0));
  final status = ValueNotifier(SearchStatus.history);
  final results = FilteredPages<SourceSearchResult>(
    (item) => item.postData != null && ContentFilter.isNsfw(item.postData!),
  );
  final history = ValueNotifier(_readHistory());

  late final Future<void> _ready;
  ({String query, int? postId, SourceOperation operation, Future<void> done})?
  _active;
  Timer? _debounce;
  Uri? verificationPage;
  bool _disposed = false;

  Future<void> reloadSources({int? initialSource}) async {
    try {
      await repository.init();
    } catch (error) {
      Log.w('Search', '加载搜索源失败: $error');
      return;
    }
    if (_disposed) return;
    final previous = sources.value;
    final items = [..._defaultSources, ...repository.catalog.searchSources];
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
    // A gv link resolves to the same post on every source.
    if (_active?.postId == null) cancel();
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
    verificationPage = null;
    _debounce?.cancel();
    _active?.operation.cancel();
    _active = null;
  }

  Future<void> submit([String? term]) {
    if (term != null && input.text != term) input.text = term;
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
    final digits = _postId.firstMatch(query)?.group(1);
    final postId = digits == null ? null : int.tryParse(digits);
    final done = _search(query, postId, operation);
    _active = (query: query, postId: postId, operation: operation, done: done);
    status.value = SearchStatus.loading;
    return done;
  }

  Future<void> _search(String query, int? id, SourceOperation operation) async {
    var statusAfterSearch = SearchStatus.done;
    var failedSources = 0;
    try {
      if (id == null) await _ready;
      if (operation.isCancelled) return;
      final catalog = sources.value;
      final key = catalog.items[catalog.selected].key;
      if (id != null) {
        final abort = Completer<void>();
        final detach = operation.token.onCancel(abort.complete);
        try {
          final post = await getPostDetail(id, abortTrigger: abort.future);
          if (!operation.isCancelled) {
            results.addPage([SourceSearchResult.post(post)]);
          }
        } on ApiException catch (error) {
          if (error.statusCode != 404) rethrow;
        } finally {
          detach();
        }
      } else if (key == 'bgm') {
        final subjects = await operation.wait(searchBgmSubjects(query));
        if (operation.isCancelled) return;
        results.addPage([
          for (final subject in subjects)
            SourceSearchResult.post(
              subject.toSearchCard(),
              source: 'bgm',
              displayName: 'BGM',
            ),
        ]);
      } else {
        final all = key == 'all';
        final count = all ? catalog.items.length - _defaultSources.length : 1;
        await runConcurrent(count, 4, (index) async {
          if (operation.isCancelled) return;
          final source = all
              ? catalog.items[index + _defaultSources.length].key
              : key;
          try {
            final items = await operation.run(
              () => repository.search(
                source,
                query,
                enhanceWithBgm: !all && !AdapterRegistry.isCustomSource(source),
              ),
            );
            if (!operation.isCancelled && items.isNotEmpty) {
              results.addPage(items);
            }
          } catch (error) {
            failedSources++;
            if (!operation.isCancelled) {
              if (!all && error is SourceSearchVerificationRequired) {
                verificationPage = error.page;
              }
              Log.w('Search', '搜索 $source 失败: $error');
            }
          }
        });
        if (count > 0 && failedSources == count) {
          statusAfterSearch = SearchStatus.failed;
        }
      }

      if (!operation.isCancelled &&
          statusAfterSearch == SearchStatus.done &&
          history.value.firstOrNull != query) {
        _saveHistory([
          query,
          ...history.value
              .where((item) => item != query)
              .take(_historyLimit - 1),
        ]);
      }
    } catch (error) {
      statusAfterSearch = SearchStatus.failed;
      if (!operation.isCancelled) Log.w('Search', '搜索 $query 失败: $error');
    } finally {
      operation.close();
      if (!operation.isCancelled) {
        if (statusAfterSearch == SearchStatus.failed || failedSources > 0) {
          _active = null;
        }
        status.value = statusAfterSearch;
      }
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
