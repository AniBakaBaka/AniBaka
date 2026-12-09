import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/json_values.dart';
import 'package:baka/utils/title_matcher.dart' show keepTitleUnits;
import 'package:html/dom.dart';

/// Rule-configured parser for HTML torrent catalogues.
class TorrentRecordParser {
  TorrentRecordParser({
    required this._document,
    required Map<String, dynamic> params,
    required this._baseUrl,
    String? pageUrl,
  }) : _pageUrl = pageUrl ?? _baseUrl,
       _rules = _compiled[params] ??= _TorrentRules(params);

  static final _compiled = Expando<_TorrentRules>('torrent-record-config');
  final Document _document;
  final _TorrentRules _rules;
  final String _baseUrl, _pageUrl;
  late final _page = Uri.tryParse(_pageUrl);
  late final _templateBase = _baseUrl.replaceFirst(RegExp(r'/+$'), '');

  Iterable<Series> parseSeries() sync* {
    final groups = <String, _SeriesSummary>{};
    final rows = _selectRows(_document.querySelectorAll, _rules.rows);
    for (final release in _records(rows)) {
      final key = keepTitleUnits(release.seriesName);
      if (key.isEmpty) continue;
      final group = groups.putIfAbsent(key, () => _SeriesSummary(release));
      group.count++;
      if (_rules.collectFansubs && release.sourceName.isNotEmpty) {
        group.fansubs.add(release.sourceName);
      }
      if (group.image.isEmpty) group.image = release.image;
    }

    for (final group in groups.values) {
      final first = group.first;
      String render(String template) => first.render(
        template,
        animeName: first.seriesName,
        count: group.count,
        fansubs: group.fansubs,
      );
      final id = _rules.seriesId.isEmpty
          ? first.resourceId
          : VideoUrlExtractor.toAbsolute(render(_rules.seriesId), _baseUrl);
      if (id.isEmpty) continue;
      final description = render(_rules.description);
      yield Series(
        id,
        first.seriesName,
        description: description.isEmpty ? null : description,
        image: group.image.isEmpty ? null : group.image,
      );
    }
  }

  Iterable<Source> parseSources() sync* {
    final query = _rules.step.str('expectedAnimeNameQuery')?.trim() ?? '';
    final expected =
        trimmed(_rules.step.str('expectedAnimeName')) ??
        (query.isEmpty ? '' : _page?.queryParameters[query] ?? '');
    final expectedKey = keepTitleUnits(expected);
    for (final (label, rows) in _sections()) {
      final groups = <String, _ReleaseGroup>{};
      for (final release in _records(
        rows,
        label: label ?? '',
        expectedKey: expectedKey,
      )) {
        final sourceName = label ?? release.sourceName;
        final name = sourceName.isEmpty ? _rules.unknownSourceName : sourceName;
        final group = groups.putIfAbsent(
          keepTitleUnits(name),
          () => _ReleaseGroup(name),
        );
        group.add(release);
      }
      for (final group in groups.values) {
        yield group.toSource(_rules.numbered);
      }
    }
  }

  // A null label groups rows by fansub. Each explicit container is its own source.
  Iterable<(String?, List<Element>)> _sections() sync* {
    if (_rules.containers.isEmpty) {
      yield (null, _selectRows(_document.querySelectorAll, _rules.rows));
      return;
    }
    final containers = _selectRows(
      _document.querySelectorAll,
      _rules.containers,
    );
    if (containers.isEmpty) return;
    final labels = _selectRows(_document.querySelectorAll, _rules.labels);
    for (final (i, container) in containers.indexed) {
      final label = i < labels.length
          ? _elementValue(labels[i], _rules.labelAttrs)
          : '';
      yield (label, _selectRows(container.querySelectorAll, _rules.rows));
    }
  }

  Iterable<_Release> _records(
    List<Element> rows, {
    String label = '',
    String? expectedKey,
  }) sync* {
    final numbered = expectedKey != null && _rules.numbered;
    for (final (order, row) in rows.indexed) {
      final title = _rules.title(row);
      if (title.isEmpty ||
          _rules.exclusions.any((p) => p.regex.hasMatch(title))) {
        continue;
      }
      final episode = _rules.episodes
          .map((p) => double.tryParse(p.capture(title)))
          .nonNulls
          .firstOrNull;
      if (episode == null && (numbered || _rules.requireEpisode)) continue;
      if (numbered &&
          episode != null &&
          (episode <= 0 ||
              (!_rules.fractional && episode != episode.truncate()))) {
        continue;
      }
      final release = _Release(this, row, title, episode, order, label);
      if (expectedKey != null &&
          expectedKey.isNotEmpty &&
          keepTitleUnits(release.animeName) != expectedKey) {
        continue;
      }
      if ((expectedKey != null || _rules.requireResource) &&
          release.resourceId.isEmpty) {
        continue;
      }
      yield release;
    }
  }

  String _absolute(String value) =>
      VideoUrlExtractor.toAbsolute(value, _pageUrl, parsedBase: _page);

  String _resourceId(Element row) {
    final id = _absolute(_rules.id(row));
    if (!id.toLowerCase().startsWith('magnet:')) return id;
    final exact = _absolute(_rules.exactSource(row));
    if (exact.isEmpty) return id;
    try {
      if (Uri.parse(id).queryParametersAll['xs']?.contains(exact) == true) {
        return id;
      }
    } catch (_) {
      return id;
    }
    final separator = id.contains('?') ? '&' : '?';
    return '$id${separator}xs=${Uri.encodeQueryComponent(exact)}';
  }
}

class _SeriesSummary {
  _SeriesSummary(this.first);
  final _Release first;
  final fansubs = <String>{};
  int count = 0;
  String image = '';
}

class _ReleaseGroup {
  _ReleaseGroup(this.name);
  final String name;
  final records = <int, _Release>{};

  void add(_Release release) {
    final slot = release.rules.numbered
        ? release.episode!.floor() - 1
        : release.order;
    final previous = records[slot];
    if (previous == null ||
        release.score > previous.score ||
        (release.score == previous.score &&
            release.compareOrder(previous) < 0)) {
      records[slot] = release;
    }
  }

  Source toSource(bool numbered) {
    final sorted = records.values.toList();
    sorted.sort(
      numbered
          ? (a, b) => a.episode!.compareTo(b.episode!)
          : (a, b) => a.compareOrder(b),
    );
    final episodes = List<Episode>.generate(sorted.length, (i) {
      final release = sorted[i];
      return release.toEpisode(numbered ? release.episode!.floor() - 1 : i);
    }, growable: false);
    return Source(episodes, name);
  }
}

/// The DOM fields are read on demand. A search result usually needs fewer
/// columns than an episode with a fully populated display template.
class _Release {
  _Release(
    this.parser,
    this.row,
    this.title,
    this.episode,
    this.order,
    this.label,
  );
  final TorrentRecordParser parser;
  final Element row;
  final String title, label;
  final double? episode;
  final int order;

  _TorrentRules get rules => parser._rules;
  late final resourceId = parser._resourceId(row);
  late final animeName = rules.animeName(title, episode);
  String get seriesName => animeName.isEmpty ? title : animeName;
  late final image = parser._absolute(rules.image(row));
  late final size = rules.size(row);
  late final sourceName = label.isNotEmpty
      ? label
      : trimmed(rules.sourceName(row)) ?? rules.fansub?.capture(title) ?? '';
  late final score = rules.dedupe ? rules.score(title, sourceName) : 0;

  int compareOrder(_Release other) {
    final result = switch ((episode, other.episode)) {
      (final double a, final double b) => a.compareTo(b),
      (null, null) => title.compareTo(other.title),
      (null, _) => 1,
      _ => -1,
    };
    final orderBy = result == 0 ? order.compareTo(other.order) : result;
    return rules.descending ? -orderBy : orderBy;
  }

  Episode toEpisode(int index) {
    final name = episode == null
        ? null
        : trimmed(render(rules.episodeName, episodeIndex: index));
    return Episode(resourceId, index, name ?? title);
  }

  String render(
    String template, {
    String? animeName,
    int? episodeIndex,
    int? count,
    Set<String>? fansubs,
  }) => renderRuleTemplate(
    template,
    (key) => switch (key) {
      'title' => title,
      'id' => resourceId,
      'animeName' => animeName ?? this.animeName,
      'fansub' || 'sourceName' => sourceName,
      'size' => size,
      'sizeSuffix' => size.isEmpty ? '' : ' [$size]',
      'episode' => switch (episode) {
        final double n when n == n.truncate() => n.truncate().toString(),
        final double n => n.toString(),
        _ => '',
      },
      'episodeIndex' => episodeIndex?.toString(),
      'count' => count?.toString(),
      'fansubs' => fansubs?.join(', '),
      'baseUrl' => parser._templateBase,
      _ => null,
    },
    encode: Uri.encodeQueryComponent,
  );
}

final _whitespace = RegExp(r'\s+');
final _nthChild = RegExp(r'^([a-zA-Z][\w-]*)?:nth-child\((\d+)\)$');

List<Element> _selectRows(
  List<Element> Function(String) select,
  List<String> selectors,
) =>
    selectors.map(select).where((rows) => rows.isNotEmpty).firstOrNull ??
    const [];

String _elementValue(Element element, List<String> attrs) {
  for (final attr in attrs) {
    final value = attr == 'text'
        ? element.text.replaceAll(_whitespace, ' ')
        : element.attributes[attr];
    if (trimmed(value) case final text?) return text;
  }
  return '';
}

class _TorrentRules {
  _TorrentRules(Map<String, dynamic> params)
    : step = PipelineStep('torrentRecords', Map.of(params));
  final PipelineStep step;
  late final rows = _strings('rowSelector');
  late final containers = _strings('sourceContainerSelector');
  late final labels = _strings('sourceLabelSelector');
  late final labelAttrs = _strings('sourceLabelAttr', const ['text']);
  late final title = _field('title');
  late final sourceName = _field('sourceName');
  late final size = _field('size');
  late final id = _field('id', const ['href']);
  late final exactSource = _field('exactSource', const ['href']);
  late final image = _field('image', const ['data-src', 'src']);
  late final episodes = _patterns('episodePatterns');
  late final exclusions = _patterns('excludePatterns');
  late final _names = _patterns('animeNamePatterns');
  late final _strip = _patterns('titleStripPatterns');
  late final _cleanup = _patterns('animeCleanupPatterns');
  late final _scores = _patterns('scoreRules');
  late final _separators = _strings('animeNameSeparator');
  late final fansub = _Pattern.parse(step.params['fansubPattern']);
  late final numbered = step.str('episodeIndexMode')?.toLowerCase() == 'number';
  late final fractional = step.flag('allowFractionalEpisode');
  late final requireEpisode = step.flag('requireEpisodeNumber');
  late final requireResource = _flag(
    step.params['requireResource'],
    fallback: true,
  );
  late final dedupe = _flag(step.params['dedupeByEpisode'], fallback: true);
  late final descending = step.flag('sortDescending');
  late final unknownSourceName =
      step.str('unknownSourceName')?.trim() ?? 'Unknown';
  late final seriesId = step.str('seriesIdTemplate') ?? '';
  late final description = step.str('descriptionTemplate') ?? '';
  late final episodeName = step.str('episodeNameTemplate') ?? '';
  late final collectFansubs = [
    seriesId,
    description,
  ].any((t) => t.contains('{fansubs}') || t.contains('{fansubs:raw}'));

  List<String> _strings(String singular, [List<String> defaults = const []]) {
    final raw = step.params['${singular}s'] ?? step.params[singular];
    final values = raw is List ? raw : [if (raw is String) raw];
    final items = values
        .map((v) => v.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return items.isEmpty ? defaults : items;
  }

  List<_Pattern> _patterns(String name) {
    final raw = step.params[name];
    if (raw is! List) return const [];
    final Iterable<dynamic> entries = name == 'scoreRules'
        ? raw.whereType<Map>()
        : raw;
    return entries.map(_Pattern.parse).nonNulls.toList();
  }

  String Function(Element) _field(
    String name, [
    List<String> defaults = const ['text'],
  ]) {
    final selectors = _strings('${name}Selector').map(_selector).toList();
    final attrs = _strings('${name}Attr', defaults);
    return (row) {
      for (final select in selectors) {
        final element = select(row);
        if (element == null) continue;
        final value = _elementValue(element, attrs);
        if (value.isNotEmpty) return value;
      }
      return '';
    };
  }

  // package:html counts text nodes for nth-child. Torrent tables count direct element children.
  static Element? Function(Element) _selector(String selector) {
    final match = _nthChild.firstMatch(selector);
    if (match == null) return (row) => row.querySelector(selector);
    final index = (int.tryParse(match[2]!) ?? 0) - 1;
    final tag = match[1]?.toLowerCase();
    return (row) {
      if (index < 0 || index >= row.children.length) return null;
      final child = row.children[index];
      return tag == null || child.localName == tag ? child : null;
    };
  }

  String animeName(String title, double? episode) {
    for (final pattern in _names) {
      final name = pattern.capture(title);
      if (name.isNotEmpty) return name;
    }
    var core = title;
    for (final p in _strip) {
      core = core.replaceAll(p.regex, p.replacement);
    }
    if (episode != null) {
      for (final p in episodes) {
        final match = p.regex.firstMatch(core);
        if (match == null) continue;
        core = core.replaceRange(match.start, match.end, '');
        break;
      }
    }
    for (final p in _cleanup) {
      core = core.replaceAll(p.regex, p.replacement);
    }
    core = core.replaceAll(_whitespace, ' ').trim();
    for (final separator in _separators) {
      final end = core.indexOf(separator);
      if (end >= 0) return core.substring(0, end).trim();
    }
    return core;
  }

  int score(String title, String sourceName) {
    var total = sourceName.isEmpty ? 0 : step.intValue('sourceNameBonus') ?? 0;
    for (final p in _scores) {
      if (p.regex.hasMatch(title)) total += p.score;
    }
    return total;
  }
}

bool _flag(Object? value, {bool fallback = false}) => switch (value) {
  bool() => value,
  String() => value.toLowerCase() == 'true',
  _ => fallback,
};

class _Pattern {
  _Pattern(this.regex, this.group, this.replacement, this.score);
  final RegExp regex;
  final int group, score;
  final String replacement;

  String capture(String title) =>
      regex.firstMatch(title)?.group(group)?.trim() ?? '';

  static _Pattern? parse(Object? raw) {
    final options = raw is Map ? raw : const {};
    final pattern = raw is String ? raw : options['pattern']?.toString() ?? '';
    if (pattern.isEmpty) return null;
    return _Pattern(
      RegExp(
        pattern,
        caseSensitive: _flag(options['caseSensitive']),
        multiLine: _flag(options['multiLine']),
        dotAll: _flag(options['dotAll']),
      ),
      options['group'] == null ? 1 : toInt(options['group']) ?? 0,
      options['replacement']?.toString() ?? '',
      toInt(options['score']) ?? 0,
    );
  }
}
