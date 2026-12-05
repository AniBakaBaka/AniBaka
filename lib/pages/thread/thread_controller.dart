import 'dart:async';

import 'package:baka/api/post.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:flutter/foundation.dart';

/// 一个频道持有一份列表；加载状态只通知该频道。
class ThreadController extends ChangeNotifier {
  ThreadController(this.pid);

  static const pageSize = 20;

  final int pid;
  List<Map> comments = [];
  final _seenIds = <int>{};
  int _nextPage = 1;
  bool hasMore = true;
  Object? error;
  Completer<void>? _abort;
  Future<void>? _task;
  bool _disposed = false;

  bool get isRefreshing => _task != null && _nextPage == 1;
  bool get isLoadingMore => _task != null && _nextPage > 1;
  bool get canLoadMore =>
      _nextPage > 1 && _task == null && hasMore && error == null;

  Future<void> load({bool refresh = false}) {
    if (_disposed) return Future.value();
    if (_task != null && (!refresh || isRefreshing)) return _task!;
    if (!refresh && error == null && !hasMore) return Future.value();

    _abort?.complete();
    final abort = _abort = Completer<void>();
    if (refresh) _nextPage = 1;
    error = null;
    final task = _task = _load(_nextPage, abort);
    notifyListeners();
    return task;
  }

  Future<void> _load(int page, Completer<void> abort) async {
    TtlCache? cache;
    try {
      if (page == 1) {
        try {
          await AppStorage.open(AppStorage.threadCommentsBoxName);
          if (abort != _abort) return;
          cache = TtlCache(
            AppStorage.threadCommentsBox,
            ttl: const Duration(hours: 1),
          );
          if (comments.isEmpty) {
            final cached = cache.read('raw_comments_$pid', allowExpired: true);
            if (cached is List && cached.isNotEmpty) {
              comments = cached.cast<Map>();
              notifyListeners();
            }
          }
        } catch (error) {
          Log.w('Thread', '读取评论缓存失败: $error');
        }
      }

      if (abort != _abort) return;
      final result = await getComments(
        pid,
        pageSize,
        page: page,
        abortTrigger: abort.future,
        notifyOnError: false,
      );
      if (abort != _abort) return;

      if (page == 1) {
        comments = result;
        _seenIds
          ..clear()
          ..addAll(result.map((comment) => comment['id'] as int));
      } else {
        // Offset pagination can repeat IDs after a new comment is inserted.
        for (final comment in result) {
          if (_seenIds.add(comment['id'] as int)) comments.add(comment);
        }
      }
      _nextPage = page + 1;
      hasMore = result.length >= pageSize;
      if (cache != null) {
        unawaited(
          cache
              .write('raw_comments_$pid', List<Map>.of(result))
              .catchError(
                (Object error) => Log.w('Thread', '保存评论缓存失败: $error'),
              ),
        );
      }
    } catch (failure) {
      if (abort == _abort) error = failure;
    } finally {
      if (abort == _abort) {
        _abort = null;
        _task = null;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _abort?.complete();
    _abort = null;
    _task = null;
    comments = const [];
    _seenIds.clear();
    super.dispose();
  }
}
