import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:collection/collection.dart';
import 'package:html/dom.dart' show Document, Element, Text;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

Iterable<Series> searchList(PipelineStep step, PipelineRun ctx) sync* {
  if (ctx.currentString.isEmpty) return;
  final doc = ctx.document;
  final verificationSelector = step.str('verificationSelector');
  if (verificationSelector != null &&
      verificationSelector.isNotEmpty &&
      doc.querySelector(verificationSelector) != null) {
    final page = Uri.tryParse(ctx.pageUrl);
    final source = Uri.tryParse(ctx.baseUrl);
    if (page != null &&
        (page.scheme == 'https' || page.scheme == 'http') &&
        page.host.isNotEmpty &&
        page.scheme == source?.scheme &&
        page.authority == source?.authority) {
      throw SourceSearchVerificationRequired(page);
    }
  }
  RegExp? namePattern;
  final nameFilter = step.str('nameFilter') ?? '';
  if (nameFilter.isNotEmpty) {
    try {
      namePattern = pipelineRegExp(nameFilter);
    } on FormatException catch (e) {
      Log.w('Pipeline', 'nameFilter 错误: $e');
    }
  }
  final baseUrl = ctx.resolutionBase;
  late final pageBase = Uri.tryParse(baseUrl);
  String absolute(String link) =>
      VideoUrlExtractor.toAbsolute(link, baseUrl, parsedBase: pageBase);
  final detailPattern = step.str('detailPattern');
  final listXPath = step.str('listXPath');
  final needle = step.flag('keywordMatch')
      ? (ctx.resolve('keyword') ?? '').toLowerCase()
      : '';
  String titleFor(String name) {
    final match = namePattern?.firstMatch(name);
    if (match != null && match.groupCount > 0) {
      final title = match[1]?.trim();
      if (title != null && title.isNotEmpty) name = title;
    }
    return needle.isEmpty || name.toLowerCase().contains(needle) ? name : '';
  }

  if (listXPath != null && listXPath.isNotEmpty) {
    final nameXPath = step.str('nameXPath') ?? '';
    final linkXPath = step.str('linkXPath') ?? '';
    final nodes = doc.documentElement!.queryXPath(listXPath).nodes;
    for (final node in nodes) {
      String? field(String xpath, [String? attribute]) {
        final result = xpath.isEmpty ? null : node.queryXPath(xpath);
        if (result != null && result.attrs.isNotEmpty) return result.attr;
        final element = result == null ? node.node : result.node?.node;
        return attribute == null
            ? element?.text
            : element?.attributes[attribute];
      }

      final seriesId = absolute(_href(field(linkXPath, 'href'), detailPattern));
      if (seriesId.isEmpty) continue;
      final title = titleFor(field(nameXPath)?.trim() ?? '');
      if (title.isNotEmpty) yield Series(seriesId, title);
    }
    return;
  }
  final linkSelector = step.str('linkSelector');
  final titleSelector = step.str('titleSelector');
  final titleAttr = step.str('titleAttr') ?? 'text';
  final imageSelector = step.str('imageSelector');
  final imageAttr = step.str('imageAttr') ?? 'src';
  for (final selector in step.strList('selectors')) {
    if (selector.trim().isEmpty) continue;
    var found = false;
    for (final row in doc.querySelectorAll(selector)) {
      final link = _select(
        row,
        linkSelector ?? (row.localName == 'a' ? '' : 'a[href]'),
      );
      final href = _href(link?.attributes['href'], detailPattern);
      if (href.isEmpty) continue;
      final title = titleSelector == null || titleSelector == linkSelector
          ? link
          : _select(row, titleSelector);
      final name = titleFor(_value(title, titleAttr));
      if (name.isEmpty) continue;
      final id = absolute(href);
      if (id.isEmpty) continue;
      final image = imageSelector == null
          ? null
          : imageSelector == titleSelector
          ? title
          : _select(row, imageSelector);
      final src = _value(image, imageAttr);
      found = true;
      yield Series(id, name, image: src.isEmpty ? null : absolute(src));
    }
    if (found) return;
  }
}

Iterable<Source> htmlEpisodes(PipelineStep step, PipelineRun ctx) {
  if (ctx.currentString.isEmpty) return const [];
  final doc = ctx.document;
  final baseUrl = ctx.resolutionBase;
  final pattern = step.str('episodeNumberPattern');
  final episodeNumberPattern = pattern == null ? null : pipelineRegExp(pattern);
  final reverseEpisodes = step.flag('reverseEpisodes');
  final roadsXPath = step.str('roadsXPath');
  final sources = <Source>[];
  if (roadsXPath != null && roadsXPath.isNotEmpty) {
    final itemsXPath = step.str('itemsXPath') ?? '';
    for (final road in doc.documentElement!.queryXPath(roadsXPath).nodes) {
      final links = road.queryXPath(itemsXPath).nodes.map((item) => item.node);
      final episodes = _extractEpisodes(
        links.whereType<Element>(),
        baseUrl,
        episodeNumberPattern,
        reverse: reverseEpisodes,
        xpath: true,
      );
      if (episodes.isNotEmpty) {
        sources.add(Source(episodes, '播放列表${sources.length + 1}'));
      }
    }
  } else {
    final labels = _findTabLabels(
      doc,
      step.strList('tabSelectors'),
      step.str('tabAttr') ?? 'text',
    );

    for (final selector in step.strList('listSelectors')) {
      if (selector.trim().isEmpty) continue;
      final containers = doc.querySelectorAll(selector);
      final seen = EqualitySet<List<Episode>>(_episodeIds);
      for (final (index, container) in containers.indexed) {
        final episodes = _extractEpisodes(
          container.querySelectorAll('a[href]'),
          baseUrl,
          episodeNumberPattern,
          reverse: reverseEpisodes,
        );
        if (episodes.isEmpty || !seen.add(episodes)) continue;
        final label = labels.elementAtOrNull(index) ?? '';
        sources.add(
          Source(episodes, label.isEmpty ? '播放源 ${index + 1}' : label),
        );
      }
      if (sources.isNotEmpty) break;
    }
  }
  return step.flag('reverse') ? sources.reversed : sources;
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
  if (!step.flag('all')) {
    final element = ctx.document.querySelector(selector);
    ctx.value = element == null ? '' : read(element);
    return;
  }
  final values = <String>[];
  final nextSelector = step.str('nextSelector')?.trim() ?? '';
  final maxPages = (step.intValue('maxPages') ?? 32).clamp(1, 256);
  final unique = step.flag('unique') ? <String>{} : null;
  final void Function(String) add = unique?.add ?? values.add;
  final visited = nextSelector.isEmpty || maxPages == 1
      ? null
      : <String>{Uri.parse(ctx.resolutionBase).removeFragment().toString()};
  late final headers = ctx.renderMap(step.params['headers']);
  for (var page = 0; page < maxPages; page++) {
    if (ctx.currentString.trim().isEmpty) break;
    SourceOperation.check();
    final pageUrl = ctx.resolutionBase;
    final document = ctx.document;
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
    ctx.value = await ctx.host.fetch(
      next.toString(),
      headers: headers.isEmpty ? null : headers,
      referer: pageUrl,
      priority: ctx.priority,
    );
    SourceOperation.check();
    ctx.loadedUrl = next.toString();
  }
  ctx.value = unique?.toList(growable: false) ?? values;
}

Element? _select(Element element, String selector) =>
    selector.isEmpty ? element : element.querySelector(selector);

String _value(Element? element, String attr) =>
    (switch (attr) {
      'text' => element?.text,
      'ownText' =>
        element?.nodes.whereType<Text>().map((node) => node.text).join(),
      _ => element?.attributes[attr],
    })?.trim() ??
    '';

String _href(String? value, [String? pattern]) {
  final href = value?.trim() ?? '';
  if (href.startsWith('#') ||
      href.toLowerCase().startsWith('javascript:') ||
      pattern != null && !href.contains(pattern)) {
    return '';
  }
  return href;
}

final _wsRegex = RegExp(r'\s+');

final _episodeIds = ListEquality<Episode>(
  EqualityBy<Episode, String>((episode) => episode.episodeId),
);

List<Episode> _extractEpisodes(
  Iterable<Element> links,
  String baseUrl,
  RegExp? pattern, {
  required bool reverse,
  bool xpath = false,
}) {
  late final pageBase = Uri.tryParse(baseUrl);
  Iterable<(String, int?, String)> readLinks() sync* {
    final seen = <String>{};
    for (final link in links) {
      final href = _href(link.attributes['href']);
      if (href.isEmpty) continue;
      int? index;
      if (pattern != null) {
        final match = pattern.firstMatch(href);
        if (match == null) continue;
        if (match.groupCount == 0) {
          throw const FormatException('episodeNumberPattern 必须捕获集数');
        }
        final number = int.tryParse(match.group(1) ?? '');
        if (number == null || number <= 0) continue;
        index = number - 1;
      }
      final id = VideoUrlExtractor.toAbsolute(
        href,
        baseUrl,
        parsedBase: pageBase,
      );
      if (id.isEmpty || !seen.add(id)) continue;
      final title = link.text.trim().replaceAll(_wsRegex, ' ');
      yield (id, index, title);
    }
  }

  // Keep the first link in document order, then number in display order.
  final linksInOrder = readLinks();
  final episodes = <Episode>[];
  for (final (id, number, title)
      in reverse ? linksInOrder.toList().reversed : linksInOrder) {
    final index = number ?? episodes.length;
    final name = title.isNotEmpty
        ? title
        : xpath
        ? '第${index + 1}集'
        : 'Episode ${index + 1}';
    episodes.add(Episode(id, index, name));
  }
  return episodes;
}

List<String> _findTabLabels(Document doc, List<String> selectors, String attr) {
  for (final selector in selectors) {
    if (selector.trim().isEmpty) continue;
    final elements = doc.querySelectorAll(selector);
    final labels = [for (final element in elements) _value(element, attr)];
    if (labels.any((label) => label.isNotEmpty)) return labels;
  }
  return [];
}
