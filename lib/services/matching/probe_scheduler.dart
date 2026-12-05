import 'dart:async';
import 'dart:collection';

/// 有界并发、按键去重的探针调度器。
class ProbeScheduler<T> {
  ProbeScheduler({
    required this.concurrency,
    required this.keyOf,
    required this.run,
  }) : assert(concurrency > 0);

  final int concurrency;
  final String Function(T job) keyOf;
  final Future<void> Function(T job) run;

  final ListQueue<T> _queue = ListQueue<T>();
  final Set<String> _seen = <String>{};
  int _active = 0;
  bool _closed = false;
  Completer<void>? _drained;

  /// 同一轮搜索中每个候选只探测一次。
  void add(T job) {
    if (_closed || !_seen.add(keyOf(job))) return;
    _queue.addLast(job);
    if (_active < concurrency) unawaited(_work());
  }

  /// 停止接收新任务并丢弃队列。在途任务由调用方取消或等其完成。
  void close() {
    _closed = true;
    _queue.clear();
    _seen.clear();
  }

  /// 队列清空且在途任务全部结束后完成。
  Future<void> get drained => _active == 0
      ? Future<void>.value()
      : (_drained ??= Completer<void>()).future;

  Future<void> _work() async {
    _active++;
    while (_queue.isNotEmpty) {
      try {
        await run(_queue.removeFirst());
      } catch (_) {
        // 一个源失败后继续尝试队列里的其他源。
      }
    }
    if (--_active == 0) {
      _drained?.complete();
      _drained = null;
    }
  }
}
