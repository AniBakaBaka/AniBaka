import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/html_parser.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/video_url_extractor.dart';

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
      vars = {
        'baseUrl': base,
        inputName: input,
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      value = input;

  final PipelineHost host;
  final RequestPriority priority;
  final String? entryId;
  final String entryUrl;
  final Map<String, String> vars;
  Object? value;
  String? loadedUrl;
  PipelineMediaOptions media = const (
    headers: {},
    cookieNames: [],
    cookiePrefixes: [],
  );
  late final htmlParser = HtmlParser();
  late final seriesById = <String, Series>{};
  late final sources = <Source>[];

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

  String get currentString => value is String ? value as String : '';
  String get baseUrl => vars['baseUrl']!;
  String get pageUrl => loadedUrl ?? entryUrl;
  String get resolutionBase => pageUrl.isEmpty ? baseUrl : pageUrl;
  String baseFor(String link) =>
      loadedUrl == null && link.trim() == entryId ? baseUrl : resolutionBase;
  String? resolve(String name) => name == 'url' ? currentString : vars[name];
  String render(String? template) =>
      template == null ? currentString : renderRuleTemplate(template, resolve);

  Map<String, String> renderMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    return <String, String>{
      for (final entry in raw.entries)
        entry.key.toString(): render(entry.value.toString()),
    };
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
