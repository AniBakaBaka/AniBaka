import 'dart:async';
import 'dart:collection';

import 'package:baka/source/runtime/source_operation.dart';

/// 请求优先级：用户直接触发的播放解析优先于搜索。
enum RequestPriority { search, play }

/// 每个优先级只索引有空位的域名队首，按入队顺序分配空位。
class RequestScheduler {
  RequestScheduler({this.maxConcurrent = 12, this.maxPerHost = 4});

  static final RequestScheduler instance = RequestScheduler();

  final int maxConcurrent;
  final int maxPerHost;

  int _active = 0;
  final Map<String, int> _hostActive = <String, int>{};
  int _seq = 0;
  final _queues = [
    for (final _ in RequestPriority.values)
      (
        pending: <String, Map<int, Completer<void>>>{},
        ready: SplayTreeMap<int, String>(),
      ),
  ];

  Future<void> acquire(
    String host, {
    RequestPriority priority = RequestPriority.search,
    SourceOperation? cancelToken,
  }) {
    if (cancelToken?.isCancelled ?? false) {
      return Future.error(const RequestCancelledException());
    }

    final hostActive = _hostActive[host] ?? 0;
    if (_active < maxConcurrent && hostActive < maxPerHost) {
      _active++;
      _hostActive[host] = hostActive + 1;
      return Future.value();
    }

    final (:pending, :ready) = _queues[priority.index];
    final queue = pending[host] ??= {};
    final seq = _seq++;
    final task = Completer<void>();
    queue[seq] = task;
    if (queue.length == 1 && hostActive < maxPerHost) ready[seq] = host;
    final detach = cancelToken?.onCancel(() {
      if (queue.remove(seq) == null) return;
      if (ready.remove(seq) != null && queue.isNotEmpty) {
        ready[queue.keys.first] = host;
      }
      if (queue.isEmpty) pending.remove(host);
      task.completeError(const RequestCancelledException());
    });
    return detach == null ? task.future : task.future.whenComplete(detach);
  }

  void _update(String host, int count) {
    if (count == 0) {
      _hostActive.remove(host);
    } else {
      _hostActive[host] = count;
    }
    for (final (:pending, :ready) in _queues) {
      final queue = pending[host];
      if (queue == null) continue;
      if (queue.isEmpty) {
        pending.remove(host);
      } else if (count < maxPerHost) {
        ready[queue.keys.first] = host;
      } else {
        ready.remove(queue.keys.first);
      }
    }
  }

  // 每次释放至多产生一个新空位。
  void release(String host) {
    _active--;
    _update(host, _hostActive[host]! - 1);
    for (final (:pending, :ready) in _queues.reversed) {
      if (ready.isEmpty) continue;
      final seq = ready.firstKey()!;
      final next = ready.remove(seq)!;
      final task = pending[next]!.remove(seq)!;
      _active++;
      _update(next, (_hostActive[next] ?? 0) + 1);
      task.complete();
      break;
    }
  }
}
