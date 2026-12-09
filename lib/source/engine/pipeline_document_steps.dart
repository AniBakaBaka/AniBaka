import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:html/dom.dart' show Element;

/// `fetch` / `follow`：发起 HTTP 请求，当前值变为响应体。
/// `follow` 默认使用当前值作为 URL。
Future<void> fetchDocument(PipelineStep step, PipelineRun ctx) async {
  final template = step.str('url');
  final rawUrl = ctx.render(template == '' ? null : template).trim();
  if (rawUrl.isEmpty) {
    ctx.value = '';
    return;
  }

  final delayMs = step.intValue('delayMs') ?? step.intValue('delay') ?? 0;
  if (delayMs > 0) {
    await SourceOperation.delay(Duration(milliseconds: delayMs));
  }
  final url = VideoUrlExtractor.toAbsolute(rawUrl, ctx.baseFor(rawUrl));
  final method = (step.str('method') ?? 'GET').toUpperCase();
  final headers = ctx.renderMap(step.params['headers']);
  Object? body;
  final bodyParam = step.params['body'];
  if (bodyParam is Map) {
    body = ctx.renderMap(bodyParam);
  } else if (bodyParam is String) {
    body = ctx.render(bodyParam);
  }

  ctx.value = await ctx.host.fetch(
    url,
    method: method,
    headers: headers.isEmpty ? null : headers,
    body: body,
    referer: ctx.pageUrl.isEmpty ? null : ctx.pageUrl,
    contentType: step.str('contentType'),
    priority: ctx.priority,
  );
  ctx.loadedUrl = url;
}

/// `select`：CSS 选择器取值；all=true 时可跟随 nextSelector 分页收集。
Future<void> selectFromDocument(PipelineStep step, PipelineRun ctx) async {
  final selector = step.str('css') ?? '';
  final attr = step.str('attr') ?? 'text';
  if (selector.isEmpty) {
    ctx.value = '';
    return;
  }
  String read(Element element) => switch (attr) {
    'text' => element.text.trim(),
    'html' => element.innerHtml,
    _ => element.attributes[attr] ?? '',
  };
  if (step.flag('all')) {
    final values = <String>[];
    final nextSelector = step.str('nextSelector')?.trim() ?? '';
    final maxPages = (step.intValue('maxPages') ?? 32).clamp(1, 256);
    final unique = step.flag('unique') ? <String>{} : null;
    final void Function(String) add = unique?.add ?? values.add;
    final visited = nextSelector.isEmpty || maxPages == 1
        ? null
        : <String>{Uri.parse(ctx.resolutionBase).removeFragment().toString()};
    late final headers = ctx.renderMap(step.params['headers']);
    var html = ctx.currentString;
    for (var page = 0; page < maxPages && html.trim().isNotEmpty; page++) {
      SourceOperation.check();
      final pageUrl = ctx.resolutionBase;
      final document = ctx.htmlParser.documentFor(html);
      for (final element in document.querySelectorAll(selector)) {
        final value = read(element);
        if (value.isNotEmpty) add(value);
      }
      if (visited == null || page + 1 >= maxPages) break;
      final href = document
          .querySelector(nextSelector)
          ?.attributes['href']
          ?.trim();
      if (href == null || href.isEmpty) break;
      final link = Uri.tryParse(href);
      final next = link == null
          ? null
          : Uri.tryParse(pageUrl)?.resolveUri(link).removeFragment();
      if (next == null ||
          (next.scheme != 'http' && next.scheme != 'https') ||
          !visited.add(next.toString())) {
        break;
      }
      html = await ctx.host.fetch(
        next.toString(),
        headers: headers.isEmpty ? null : headers,
        referer: pageUrl,
        priority: ctx.priority,
      );
      SourceOperation.check();
      ctx.loadedUrl = next.toString();
    }
    ctx.value = unique?.toList(growable: false) ?? values;
  } else {
    final element = ctx.htmlParser
        .documentFor(ctx.currentString)
        .querySelector(selector);
    ctx.value = element == null ? '' : read(element);
  }
}
