import 'dart:async';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:baka/source/runtime/source_operation.dart';

import 'package:baka/source/runtime/request_scheduler.dart';

/// 流式响应在消费结束或取消时归还并发名额。
class SchedulerInterceptor extends Interceptor {
  static const String priorityKey = 'anx.priority';

  SchedulerInterceptor({RequestScheduler? scheduler})
    : scheduler = scheduler ?? RequestScheduler.instance;
  final RequestScheduler scheduler;

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final host = options.uri.host;
    final p = options.extra[priorityKey];
    final priority = p is RequestPriority ? p : RequestPriority.search;
    final operation = SourceOperation.current;
    final cancel = options.cancelToken ??= CancelToken();
    // Tokens created here bypass Options.compose, which normally binds this.
    cancel.requestOptions ??= options;
    final detach = operation?.onCancel(
      () => cancel.cancel('source operation cancelled'),
    );
    options.extra['anx.detach'] = detach;
    final queuedCancel = SourceOperation();
    if (cancel.isCancelled) queuedCancel.cancel();
    cancel.whenCancel.then((_) {
      queuedCancel.cancel();
      // A shared token's error may point at another request. Release this
      // request's slot directly, even if Dio skips or delays its error chain.
      _release(options);
    });
    try {
      await scheduler.acquire(
        host,
        priority: priority,
        cancelToken: queuedCancel,
      );
    } on RequestCancelledException {
      _release(options);
      handler.reject(cancel.cancelError!);
      return;
    }
    options.extra['anx.acquired'] = host;
    if (cancel.isCancelled) {
      _release(options);
      handler.reject(cancel.cancelError!);
      return;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final options = response.requestOptions;
    if (response.data case final ResponseBody body) {
      // Dio 已将 CancelToken 绑定到传输层。这里只跟踪消费方的订阅。
      final source = body.stream;
      body.stream = Stream<Uint8List>.multi((sink) {
        final sub = source.listen(
          sink.addSync,
          onError: (Object error, StackTrace stack) {
            sink.addErrorSync(error, stack);
            sink.closeSync();
          },
          onDone: sink.closeSync,
          cancelOnError: true,
        );
        sink
          ..onPause = sub.pause
          ..onResume = sub.resume
          ..onCancel = () {
            _release(options);
            return sub.cancel();
          };
      });
    } else {
      _release(options);
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    _release(err.requestOptions);
    handler.next(err);
  }

  void _release(RequestOptions options) {
    (options.extra.remove('anx.detach') as void Function()?)?.call();
    final host = options.extra.remove('anx.acquired');
    if (host is String) scheduler.release(host);
  }
}
