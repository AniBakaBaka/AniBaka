import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:html/dom.dart' show Document;
import 'package:html/parser.dart' as html;

typedef PipelineMediaOptions = ({
  Map<String, String> headers,
  List<String> cookieNames,
  List<String> cookiePrefixes,
});

/// 每次搜索、详情或播放各自持有一份数据和解析缓存。
class PipelineRun {
  PipelineRun(this.host, String base, String inputName, String input)
    : priority = inputName == 'episodeId'
          ? RequestPriority.play
          : RequestPriority.search,
      entryId = inputName == 'keyword' ? null : input.trim(),
      entryUrl = inputName == 'keyword'
          ? ''
          : VideoUrlExtractor.toAbsolute(input, base),
      _vars = {
        'baseUrl': base,
        inputName: input,
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      value = input;

  final PipelineHost host;
  final RequestPriority priority;
  final String? entryId;
  final String entryUrl;
  Map<String, String> _vars;
  bool _varsShared = false;
  Object? value;
  String? loadedUrl;
  PipelineMediaOptions media = const (
    headers: {},
    cookieNames: [],
    cookiePrefixes: [],
  );
  late final seriesById = <String, Series>{};
  late final sources = <Source>[];

  String? _htmlText;
  Document? _document;
  Document get document {
    final text = currentString;
    if (!identical(text, _htmlText)) {
      _document = html.parse(text);
      _htmlText = text;
    }
    return _document!;
  }

  String? _jsonText;
  Object? _decoded;
  Object? get json {
    final input = value;
    if (input is! String) return input;
    if (!identical(input, _jsonText)) {
      _decoded = decodePipelineJson(input);
      _jsonText = input;
    }
    return _decoded;
  }

  String get currentString => switch (value) {
    final String text => text,
    num() || bool() => value.toString(),
    _ => '',
  };
  String get baseUrl => _vars['baseUrl']!;
  String get pageUrl => loadedUrl ?? entryUrl;
  String get resolutionBase => pageUrl.isEmpty ? baseUrl : pageUrl;
  String baseFor(String link) =>
      loadedUrl == null && link.trim() == entryId ? baseUrl : resolutionBase;
  String? resolve(String name) => name == 'url' ? currentString : _vars[name];
  String render(String? template) =>
      template == null ? currentString : renderRuleTemplate(template, resolve);

  void setVar(String name, String value) {
    if (_varsShared) {
      _vars = Map.of(_vars);
      _varsShared = false;
    }
    _vars[name] = value;
  }

  /// A failed branch restores its input. Read-only branches share the variable map.
  void Function() checkpoint() {
    final input = value;
    final page = loadedUrl;
    final options = media;
    final variables = _vars;
    _varsShared = true;
    return () {
      value = input;
      loadedUrl = page;
      media = options;
      _vars = variables;
      _varsShared = true;
    };
  }

  Map<String, String> renderMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    return <String, String>{
      for (final entry in raw.entries)
        entry.key.toString(): render(entry.value.toString()),
    };
  }

  /// `fetch` / `follow`：发起 HTTP 请求，当前值变为响应体。
  /// `follow` 默认使用当前值作为 URL。
  Future<void> fetchDocument(PipelineStep step) async {
    final template = step.str('url');
    final rawUrl = render(template == '' ? null : template).trim();
    final url = VideoUrlExtractor.toAbsolute(rawUrl, baseFor(rawUrl));
    if (url.isEmpty) {
      value = '';
      return;
    }

    final delayMs = step.intValue('delayMs') ?? step.intValue('delay') ?? 0;
    if (delayMs > 0) {
      await SourceOperation.delay(Duration(milliseconds: delayMs));
    }
    final headers = renderMap(step.params['headers']);
    value = await host.fetch(
      url,
      method: (step.str('method') ?? 'GET').toUpperCase(),
      headers: headers.isEmpty ? null : headers,
      body: switch (step.params['body']) {
        final Map body => renderMap(body),
        final String body => render(body),
        _ => null,
      },
      referer: pageUrl.isEmpty ? null : pageUrl,
      contentType: step.str('contentType'),
      priority: priority,
    );
    loadedUrl = url;
  }

  bool addSeries(Iterable<Series> found) {
    var matched = false;
    for (final series in found) {
      seriesById.putIfAbsent(series.seriesId, () => series);
      matched = true;
    }
    return matched;
  }

  bool addSources(Iterable<Source> found) {
    final before = sources.length;
    sources.addAll(found);
    return sources.length != before;
  }
}
