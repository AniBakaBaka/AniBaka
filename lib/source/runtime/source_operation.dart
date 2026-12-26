import 'dart:async';

class RequestCancelledException implements Exception {
  const RequestCancelledException();
  @override
  String toString() => 'RequestCancelledException';
}

/// One caller's work. Async descendants inherit the context, never the adapter's
/// other concurrent callers. A UI soft timeout does not cancel this context.
class SourceOperation {
  SourceOperation({SourceOperation? parent, Duration? timeout}) {
    _detachParent = parent?.onCancel(cancel);
    if (timeout != null && !isCancelled) {
      _timer = Timer(timeout, () {
        timedOut = true;
        cancel();
      });
    }
  }

  static final Object _zoneKey = Object();
  static SourceOperation? get current =>
      Zone.current[_zoneKey] as SourceOperation?;
  static void check() => current?.throwIfCancelled();

  final _cancelled = Completer<void>();
  Set<void Function()>? _listeners;
  Timer? _timer;
  void Function()? _detachParent;
  bool timedOut = false;
  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void throwIfCancelled() {
    if (isCancelled) throw const RequestCancelledException();
  }

  void Function() onCancel(void Function() listener) {
    if (isCancelled) {
      listener();
      return () {};
    }
    (_listeners ??= {}).add(listener);
    return () => _listeners?.remove(listener);
  }

  void cancel() {
    if (isCancelled) return;
    _cancelled.complete();
    close();
    final listeners = _listeners;
    _listeners = null;
    if (listeners == null) return;
    for (final listener in listeners) {
      listener();
    }
  }

  /// Release the deadline and parent subscription after normal completion.
  void close() {
    _timer?.cancel();
    _timer = null;
    _detachParent?.call();
    _detachParent = null;
  }

  /// A child is cancelled if either this owner or the current caller cancels.
  Future<T> runChild<T>(Future<T> Function() action) async {
    final child = SourceOperation(parent: this);
    final detach = current?.onCancel(child.cancel);
    try {
      return await child.run(action);
    } finally {
      detach?.call();
      child.close();
    }
  }

  Future<T> run<T>(Future<T> Function() action) async {
    throwIfCancelled();
    return runZoned(
      () => wait(Future<T>.sync(action)),
      zoneValues: {_zoneKey: this},
    );
  }

  Future<T> wait<T>(Future<T> work) async {
    final cancelled = Completer<T>();
    final detach = onCancel(
      () => cancelled.completeError(const RequestCancelledException()),
    );
    try {
      final result = await Future.any([work, cancelled.future]);
      throwIfCancelled();
      return result;
    } finally {
      detach();
    }
  }

  static Future<void> delay(Duration duration) async {
    check();
    final done = Completer<void>();
    final timer = Timer(duration, done.complete);
    try {
      await (current?.wait(done.future) ?? done.future);
    } finally {
      timer.cancel();
    }
  }
}

/// Runs [task] for indexes `0..count-1` in order, at most [limit] at a time.
Future<void> runConcurrent(
  int count,
  int limit,
  Future<void> Function(int index) task,
) async {
  var next = 0;
  Future<void> worker() async {
    while (next < count) {
      await task(next++);
    }
  }

  await Future.wait([for (var i = 0; i < limit && i < count; i++) worker()]);
}

/// Both attempts are already running. A miss leaves the other eligible.
Future<T?> firstHit<T>(Future<T?> first, Future<T?> second) async =>
    await Future.any([first, second]) ?? await first ?? await second;
