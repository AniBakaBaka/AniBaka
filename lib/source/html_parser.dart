import 'dart:collection';
import 'package:html/dom.dart' show Document, Element, Text;
import 'package:html/parser.dart' as html_parser;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/video_url_extractor.dart';

/// Shared HTML parsing. Each pipeline execution owns one last-page cache.
class HtmlParser {
  String? _html;
  Document? _document;

  Document documentFor(String html) {
    if (!identical(html, _html)) {
      _document = html_parser.parse(html);
      _html = html;
    }
    return _document!;
  }

  static Iterable<Series> parseSearchResults(
    Document doc, {
    required String baseUrl,
    List<String> selectors = const [],
    String? detailPattern,
    String? listXPath,
    String nameXPath = '',
    String linkXPath = '',
    String? linkSelector,
    String? titleSelector,
    String titleAttr = 'text',
    String? imageSelector,
    String imageAttr = 'src',
    RegExp? nameFilter,
    String keyword = '',
  }) sync* {
    final needle = keyword.toLowerCase();
    String titleFor(String name) {
      final match = nameFilter?.firstMatch(name);
      if (match != null && match.groupCount > 0) {
        final title = match[1]?.trim();
        if (title != null && title.isNotEmpty) name = title;
      }
      return needle.isEmpty || name.toLowerCase().contains(needle) ? name : '';
    }

    if (listXPath != null && listXPath.isNotEmpty) {
      final nodes = doc.documentElement!.queryXPath(listXPath).nodes;
      for (final node in nodes) {
        final link = linkXPath.isEmpty ? node : node.queryXPath(linkXPath).node;
        final href = _href(link?.node.attributes['href'], detailPattern);
        if (href.isEmpty) continue;
        final seriesId = VideoUrlExtractor.toAbsolute(href, baseUrl);
        if (seriesId.isEmpty) continue;
        final name =
            (nameXPath.isEmpty
                    ? node.node.text
                    : node.queryXPath(nameXPath).node?.text)
                ?.trim() ??
            '';
        final title = titleFor(name);
        if (title.isNotEmpty) yield Series(seriesId, title);
      }
      return;
    }
    for (final selector in selectors) {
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
        final name = _value(title, titleAttr);
        if (name.isEmpty) continue;
        final id = VideoUrlExtractor.toAbsolute(href, baseUrl);
        if (id.isEmpty) continue;
        final image = imageSelector == null
            ? null
            : imageSelector == titleSelector
            ? title
            : _select(row, imageSelector);
        final src = _value(image, imageAttr);
        found = true;
        final selectedTitle = titleFor(name);
        if (selectedTitle.isEmpty) continue;
        yield Series(
          id,
          selectedTitle,
          image: src.isEmpty
              ? null
              : VideoUrlExtractor.toAbsolute(src, baseUrl),
        );
      }
      if (found) return;
    }
  }

  static Element? _select(Element element, String selector) =>
      selector.isEmpty ? element : element.querySelector(selector);

  static String _value(Element? element, String attr) =>
      (switch (attr) {
        'text' => element?.text,
        'ownText' =>
          element?.nodes.whereType<Text>().map((node) => node.text).join(),
        _ => element?.attributes[attr],
      })?.trim() ??
      '';

  static String _href(String? value, [String? pattern]) {
    final href = value?.trim() ?? '';
    if (href.startsWith('#') ||
        href.toLowerCase().startsWith('javascript:') ||
        pattern != null && !href.contains(pattern)) {
      return '';
    }
    return href;
  }

  static final _wsRegex = RegExp(r'\s+');

  static List<Source> parseSources(
    Document doc, {
    required String baseUrl,
    List<String> listSelectors = const [],
    List<String> tabSelectors = const [],
    String tabAttr = 'text',
    String? roadsXPath,
    String itemsXPath = '',
    RegExp? episodeNumberPattern,
    bool reverseEpisodes = false,
  }) {
    if (roadsXPath != null && roadsXPath.isNotEmpty) {
      final sources = <Source>[];
      for (final road in doc.documentElement!.queryXPath(roadsXPath).nodes) {
        final links = road
            .queryXPath(itemsXPath)
            .nodes
            .map((item) => item.node);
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
      return sources;
    }
    final labels = _findTabLabels(doc, tabSelectors, tabAttr);

    for (final selector in listSelectors) {
      if (selector.trim().isEmpty) continue;
      final containers = doc.querySelectorAll(selector);
      if (containers.isEmpty) continue;

      final sources = <Source>[];
      final seen = HashSet<List<Episode>>(
        equals: _sameEpisodeIds,
        hashCode: (episodes) =>
            Object.hashAll(episodes.map((e) => e.episodeId)),
      );
      for (final (index, container) in containers.indexed) {
        final episodes = _extractEpisodes(
          container.querySelectorAll('a'),
          baseUrl,
          episodeNumberPattern,
          reverse: reverseEpisodes,
        );
        if (episodes.isEmpty || !seen.add(episodes)) continue;
        final label = index < labels.length ? labels[index] : '';
        sources.add(
          Source(episodes, label.isEmpty ? '播放源 ${index + 1}' : label),
        );
      }
      if (sources.isNotEmpty) return sources;
    }
    return [];
  }

  static bool _sameEpisodeIds(List<Episode> a, List<Episode> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].episodeId != b[i].episodeId) return false;
    }
    return true;
  }

  static List<Episode> _extractEpisodes(
    Iterable<Element> links,
    String baseUrl,
    RegExp? pattern, {
    required bool reverse,
    bool xpath = false,
  }) {
    final episodes = <Episode>[];
    final pending = reverse ? <(String, int?, String)>[] : null;
    final seen = <String>{};

    void append(String id, int? number, String title) {
      final index = number ?? episodes.length;
      final name = title.isNotEmpty
          ? title
          : xpath
          ? '第${index + 1}集'
          : 'Episode ${index + 1}';
      episodes.add(Episode(id, index, name));
    }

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
      final id = VideoUrlExtractor.toAbsolute(href, baseUrl);
      if (id.isEmpty || !seen.add(id)) continue;
      final title = link.text.trim().replaceAll(_wsRegex, ' ');
      if (pending == null) {
        append(id, index, title);
      } else {
        pending.add((id, index, title));
      }
    }
    if (pending != null) {
      for (final (id, index, title) in pending.reversed) {
        append(id, index, title);
      }
    }
    return episodes;
  }

  static List<String> _findTabLabels(
    Document doc,
    List<String> selectors,
    String attr,
  ) {
    for (final selector in selectors) {
      final elements = doc.querySelectorAll(selector);
      final labels = [for (final element in elements) _value(element, attr)];
      if (labels.any((label) => label.isNotEmpty)) return labels;
    }
    return [];
  }
}
