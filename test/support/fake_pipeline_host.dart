import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/runtime/request_scheduler.dart';

/// Stub only I/O; fixtures run through the same parsers as production.
class FakeHost implements PipelineHost {
  FakeHost([this.responses = const {}]);
  final Map<String, String> responses;
  final requests =
      <({String url, String method, Object? body, String? contentType})>[];

  @override
  bool get allowWebview => false;

  @override
  Future<String> fetch(
    String url, {
    String method = 'GET',
    Map<String, String>? headers,
    Object? body,
    String? referer,
    String? contentType,
    RequestPriority priority = RequestPriority.search,
  }) async {
    requests.add((
      url: url,
      method: method,
      body: body,
      contentType: contentType,
    ));
    return responses[url] ?? '';
  }

  @override
  Future<String> renderWithWebview(
    String url, {
    bool Function(String html)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async => '';
  @override
  Future<String> sniffWithWebview(
    String url, {
    required Duration timeout,
    String? stopWhenVisible,
  }) async => '';
}

class FakeWebviewHost extends FakeHost {
  FakeWebviewHost(this.render);

  final String Function(String url, bool Function(String)? isReady) render;

  @override
  bool get allowWebview => true;

  @override
  Future<String> renderWithWebview(
    String url, {
    bool Function(String)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async => render(url, isReady);
}
