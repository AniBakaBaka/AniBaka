import 'package:html/dom.dart';

import 'package:baka/source/engine/rule_language_spec.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/title_matcher.dart' show keepTitleUnits;

/// A normalized release row from an HTML torrent catalogue.
class _TorrentReleaseRecord {
  const _TorrentReleaseRecord({
    required this.title,
    required this.resourceId,
    required this.animeName,
    required this.sourceName,
    required this.size,
    required this.image,
    required this.episode,
    required this.score,
    required this.order,
  });

  final String title;
  final String resourceId;
  final String animeName;
  final String sourceName;
  final String size;
  final String image;
  final double? episode;
  final int score;
  final int order;
}

class _SeriesSummary {
  _SeriesSummary(this.first);

  final _TorrentReleaseRecord first;
  Set<String>? fansubs;
  String image = '';
  int count = 0;
}

class _ReleaseGroup {
  _ReleaseGroup(this.name);

  final String name;
  final records = <_TorrentReleaseRecord>[];
  late final positions = <int, int>{};
}

/// Rule-configured parser used by the `torrentRecords` pipeline operation.
class TorrentRecordParser {
  TorrentRecordParser({
    required this._document,
    required Map<String, dynamic> params,
    required String baseUrl,
    String? pageUrl,
  }) : _baseUrl = baseUrl,
       _page = Uri.tryParse(pageUrl ?? baseUrl),
       _config = _configCache[params] ??= _TorrentRecordConfig(params);

  final Document _document;
  final String _baseUrl;
  late final _templateBaseUrl = _baseUrl.replaceFirst(
    _trailingSlashPattern,
    '',
  );
  final Uri? _page;
  final _TorrentRecordConfig _config;

  static final Expando<_TorrentRecordConfig> _configCache =
      Expando<_TorrentRecordConfig>('torrent-record-config');
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _trailingSlashPattern = RegExp(r'/+$');
  static final RegExp _templatePattern = RuleLanguageSpec.templatePlaceholder;
  static final RegExp _nthChildPattern = RegExp(
    r'^([a-zA-Z][\w-]*)?:nth-child\((\d+)\)$',
  );

  Iterable<Series> parseSeries() sync* {
    final rows = _selectRows(_document.querySelectorAll, _config.rowSelectors);
    final records = _recordsFromRows(rows);

    final grouped = <String, _SeriesSummary>{};
    for (final record in records) {
      final name = record.animeName.isNotEmpty
          ? record.animeName
          : record.title;
      final key = keepTitleUnits(name);
      if (key.isEmpty) continue;
      final group = grouped.putIfAbsent(key, () => _SeriesSummary(record));
      group.count++;
      if (_config.seriesFields.contains('fansubs') &&
          record.sourceName.isNotEmpty) {
        (group.fansubs ??= {}).add(record.sourceName);
      }
      if (group.image.isEmpty && record.image.isNotEmpty) {
        group.image = record.image;
      }
    }

    for (final group in grouped.values) {
      final first = group.first;
      final name = first.animeName.isNotEmpty ? first.animeName : first.title;
      final id = _config.seriesIdTemplate.isEmpty
          ? first.resourceId
          : VideoUrlExtractor.toAbsolute(
              _render(
                _config.seriesIdTemplate,
                first,
                animeName: name,
                count: group.count,
                fansubs: group.fansubs,
              ),
              _baseUrl,
            );
      if (id.isEmpty) continue;
      final description = _config.descriptionTemplate.isEmpty
          ? ''
          : _render(
              _config.descriptionTemplate,
              first,
              animeName: name,
              count: group.count,
              fansubs: group.fansubs,
            );
      yield Series(
        id,
        name,
        description: description.isEmpty ? null : description,
        image: group.image.isEmpty ? null : group.image,
      );
    }
  }

  Iterable<Source> parseSources() sync* {
    final query = _config.expectedAnimeNameQuery;
    final expectedKey = keepTitleUnits(
      _config.expectedAnimeName.isNotEmpty
          ? _config.expectedAnimeName
          : query.isEmpty
          ? ''
          : _page?.queryParameters[query] ?? '',
    );
    if (_config.sourceContainerSelectors.isNotEmpty) {
      final containers = _selectRows(
        _document.querySelectorAll,
        _config.sourceContainerSelectors,
      );
      if (containers.isEmpty) return;
      final labels = _selectRows(
        _document.querySelectorAll,
        _config.sourceLabelSelectors,
      );
      for (var i = 0; i < containers.length; i++) {
        final label = i < labels.length
            ? _elementValue(labels[i], _config.sourceLabelAttrs)
            : '';
        final group = _ReleaseGroup(
          label.isEmpty ? _config.unknownSourceName : label,
        );
        final rows = _selectRows(
          containers[i].querySelectorAll,
          _config.rowSelectors,
        );
        for (final record in _recordsFromRows(
          rows,
          label: label,
          expectedKey: expectedKey,
        )) {
          _addRelease(group, record);
        }
        if (group.records.isNotEmpty) yield _buildSource(group);
      }
      return;
    }

    final groups = <String, _ReleaseGroup>{};
    final rows = _selectRows(_document.querySelectorAll, _config.rowSelectors);
    for (final record in _recordsFromRows(rows, expectedKey: expectedKey)) {
      final name = record.sourceName.isEmpty
          ? _config.unknownSourceName
          : record.sourceName;
      final group = groups.putIfAbsent(
        keepTitleUnits(name),
        () => _ReleaseGroup(name),
      );
      _addRelease(group, record);
    }
    for (final group in groups.values) {
      yield _buildSource(group);
    }
  }

  static List<Element> _selectRows(
    List<Element> Function(String) select,
    List<String> selectors,
  ) {
    for (final selector in selectors) {
      final elements = select(selector);
      if (elements.isNotEmpty) return elements;
    }
    return const <Element>[];
  }

  Iterable<_TorrentReleaseRecord> _recordsFromRows(
    List<Element> rows, {
    String label = '',
    String? expectedKey,
  }) sync* {
    final forSources = expectedKey != null;
    final numbered = forSources && _config.numberedEpisodes;
    final fields = forSources ? _config.episodeFields : _config.seriesFields;
    final needSize = fields.contains('size') || fields.contains('sizeSuffix');
    final needName =
        !forSources || expectedKey.isNotEmpty || fields.contains('animeName');
    final needGroup =
        forSources ||
        fields.contains('fansubs') ||
        fields.contains('fansub') ||
        fields.contains('sourceName');
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final title = _config.title(row);
      if (title.isEmpty) continue;
      if (_config.excludePatterns.any(
        (pattern) => pattern.regExp.hasMatch(title),
      )) {
        continue;
      }
      double? episode;
      for (final pattern in _config.episodePatterns) {
        final match = pattern.regExp.firstMatch(title);
        if (match == null) continue;
        episode = double.tryParse(pattern.group(match));
        if (episode != null) break;
      }
      if (episode == null) {
        if (numbered || _config.requireEpisodeNumber) continue;
      } else if (numbered &&
          (episode <= 0 ||
              (!_config.allowFractionalEpisode &&
                  episode != episode.truncate()))) {
        continue;
      }
      final animeName = needName ? _animeName(title, episode) : '';
      if (expectedKey != null &&
          expectedKey.isNotEmpty &&
          keepTitleUnits(animeName) != expectedKey) {
        continue;
      }
      final rawId = _config.id(row);
      final resourceId = _resourceId(rawId, row);
      if ((forSources || _config.requireResource) && resourceId.isEmpty) {
        continue;
      }
      var sourceName = label.isNotEmpty
          ? label
          : needGroup
          ? _config.sourceName(row)
          : '';
      final rawImage = forSources ? '' : _config.image(row);
      final fansubPattern = _config.fansubPattern;
      if (needGroup && sourceName.isEmpty && fansubPattern != null) {
        final match = fansubPattern.regExp.firstMatch(title);
        if (match != null) sourceName = fansubPattern.group(match).trim();
      }
      yield _TorrentReleaseRecord(
        title: title,
        resourceId: resourceId,
        animeName: animeName,
        sourceName: sourceName,
        size: needSize ? _config.size(row) : '',
        image: rawImage.isEmpty ? '' : _absolute(rawImage),
        episode: episode,
        score: numbered && _config.dedupeByEpisode
            ? _score(title, sourceName)
            : 0,
        order: i,
      );
    }
  }

  String _animeName(String title, double? episode) {
    var animeName = '';
    for (final pattern in _config.animeNamePatterns) {
      final match = pattern.regExp.firstMatch(title);
      if (match == null) continue;
      animeName = pattern.group(match).trim();
      if (animeName.isNotEmpty) break;
    }
    if (animeName.isEmpty) {
      var core = title;
      for (final replacement in _config.titleStripPatterns) {
        core = core.replaceAll(replacement.pattern, replacement.replacement);
      }
      if (episode != null) {
        for (final pattern in _config.episodePatterns) {
          final match = pattern.regExp.firstMatch(core);
          if (match == null) continue;
          core = core.replaceRange(match.start, match.end, '');
          break;
        }
      }
      for (final replacement in _config.animeCleanupPatterns) {
        core = core.replaceAll(replacement.pattern, replacement.replacement);
      }
      core = core.replaceAll(_whitespacePattern, ' ').trim();
      for (final separator in _config.animeNameSeparators) {
        final index = core.indexOf(separator);
        if (index >= 0) {
          core = core.substring(0, index).trim();
          break;
        }
      }
      animeName = core;
    }

    return animeName;
  }

  int _score(String title, String sourceName) {
    var score = sourceName.isEmpty ? 0 : _config.sourceNameBonus;
    for (final rule in _config.scoreRules) {
      if (rule.pattern.hasMatch(title)) score += rule.score;
    }
    return score;
  }

  void _addRelease(_ReleaseGroup group, _TorrentReleaseRecord record) {
    final records = group.records;
    if (_config.numberedEpisodes) {
      final index = record.episode!.floor() - 1;
      final position = group.positions[index];
      if (position != null) {
        final existing = records[position];
        final score = record.score.compareTo(existing.score);
        if (score > 0 ||
            (score == 0 &&
                _compareRecords(record, existing, _config.sortDescending) <
                    0)) {
          records[position] = record;
        }
        return;
      }
      group.positions[index] = records.length;
    }
    records.add(record);
  }

  Source _buildSource(_ReleaseGroup group) {
    final records = group.records;
    final numbered = _config.numberedEpisodes;
    records.sort(
      numbered
          ? (a, b) => a.episode!.compareTo(b.episode!)
          : (a, b) => _compareRecords(a, b, _config.sortDescending),
    );
    return Source(
      List.generate(records.length, (i) {
        final record = records[i];
        final index = numbered ? record.episode!.floor() - 1 : i;
        return Episode(record.resourceId, index, _episodeName(record, index));
      }, growable: false),
      group.name,
    );
  }

  static int _compareRecords(
    _TorrentReleaseRecord a,
    _TorrentReleaseRecord b,
    bool descending,
  ) {
    final ae = a.episode;
    final be = b.episode;
    int result;
    if (ae != null && be != null) {
      result = ae.compareTo(be);
    } else if (ae != null) {
      result = -1;
    } else if (be != null) {
      result = 1;
    } else {
      result = a.title.compareTo(b.title);
    }
    if (result == 0) result = a.order.compareTo(b.order);
    return descending ? -result : result;
  }

  String _episodeName(_TorrentReleaseRecord record, int index) {
    if (_config.episodeNameTemplate.isEmpty || record.episode == null) {
      return record.title;
    }
    final name = _render(
      _config.episodeNameTemplate,
      record,
      episodeIndex: index,
    ).trim();
    return name.isEmpty ? record.title : name;
  }

  static String _elementValue(Element element, List<String> attrs) {
    for (final attr in attrs) {
      final value = attr == 'text'
          ? element.text.replaceAll(_whitespacePattern, ' ').trim()
          : (element.attributes[attr]?.trim() ?? '');
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String _render(
    String template,
    _TorrentReleaseRecord record, {
    String? animeName,
    int? episodeIndex,
    int? count,
    Set<String>? fansubs,
  }) {
    final episode = record.episode;
    String? sizeSuffix;
    String? episodeNumber;
    String? index;
    String? recordCount;
    String? fansubNames;

    return template.replaceAllMapped(_templatePattern, (match) {
      final value = switch (match.group(1)) {
        'title' => record.title,
        'id' => record.resourceId,
        'animeName' => animeName ?? record.animeName,
        'fansub' || 'sourceName' => record.sourceName,
        'size' => record.size,
        'sizeSuffix' =>
          sizeSuffix ??= record.size.isEmpty ? '' : ' [${record.size}]',
        'episode' =>
          episodeNumber ??= episode == null ? '' : _formatNumber(episode),
        'episodeIndex' => index ??= episodeIndex?.toString() ?? '',
        'count' => recordCount ??= count?.toString() ?? '',
        'fansubs' => fansubNames ??= fansubs?.join(', ') ?? '',
        'baseUrl' => _templateBaseUrl,
        _ => '',
      };
      return match.group(2) == null ? Uri.encodeQueryComponent(value) : value;
    });
  }

  String _absolute(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return '';
    return parsed.hasScheme
        ? trimmed
        : _page?.resolveUri(parsed).toString() ?? '';
  }

  String _resourceId(String rawId, Element row) {
    final id = _absolute(rawId);
    if (!id.toLowerCase().startsWith('magnet:')) return id;

    final exactUrl = _absolute(_config.exactSource(row));
    if (exactUrl.isEmpty) return id;
    try {
      final uri = Uri.parse(id);
      if ((uri.queryParametersAll['xs'] ?? const <String>[]).contains(
        exactUrl,
      )) {
        return id;
      }
    } catch (_) {
      return id;
    }
    final separator = id.contains('?') ? '&' : '?';
    return '$id${separator}xs=${Uri.encodeQueryComponent(exactUrl)}';
  }

  static String _formatNumber(double value) {
    final integer = value.truncate();
    return value == integer ? integer.toString() : value.toString();
  }
}

class _TorrentRecordConfig {
  _TorrentRecordConfig(Map<String, dynamic> params)
    : rowSelectors = _aliased(params, 'rowSelector'),
      sourceContainerSelectors = _aliased(params, 'sourceContainerSelector'),
      sourceLabelSelectors = _aliased(params, 'sourceLabelSelector'),
      sourceLabelAttrs = _aliased(
        params,
        'sourceLabelAttr',
        fallback: const <String>['text'],
      ),
      title = _field(params, 'title'),
      id = _field(params, 'id', const ['href']),
      exactSource = _field(params, 'exactSource', const ['href']),
      sourceName = _field(params, 'sourceName'),
      size = _field(params, 'size'),
      image = _field(params, 'image', const ['data-src', 'src']),
      episodePatterns = _patterns(params['episodePatterns']),
      excludePatterns = _patterns(params['excludePatterns']),
      animeNamePatterns = _patterns(params['animeNamePatterns']),
      titleStripPatterns = _replacements(params['titleStripPatterns']),
      animeCleanupPatterns = _replacements(params['animeCleanupPatterns']),
      animeNameSeparators = _strings(params['animeNameSeparators']),
      fansubPattern = _PatternSpec.fromValue(params['fansubPattern']),
      scoreRules = _scoreRules(params['scoreRules']),
      seriesIdTemplate = params['seriesIdTemplate']?.toString() ?? '',
      descriptionTemplate = params['descriptionTemplate']?.toString() ?? '',
      episodeNameTemplate = params['episodeNameTemplate']?.toString() ?? '',
      numberedEpisodes =
          params['episodeIndexMode']?.toString().toLowerCase() == 'number',
      expectedAnimeName = params['expectedAnimeName']?.toString().trim() ?? '',
      expectedAnimeNameQuery =
          params['expectedAnimeNameQuery']?.toString().trim() ?? '',
      unknownSourceName =
          params['unknownSourceName']?.toString().trim() ?? 'Unknown',
      requireResource = _flag(params['requireResource'], fallback: true),
      requireEpisodeNumber = _flag(params['requireEpisodeNumber']),
      allowFractionalEpisode = _flag(params['allowFractionalEpisode']),
      dedupeByEpisode = _flag(params['dedupeByEpisode'], fallback: true),
      sortDescending = _flag(params['sortDescending']),
      sourceNameBonus = _integer(params['sourceNameBonus']);

  final List<String> rowSelectors;
  final List<String> sourceContainerSelectors;
  final List<String> sourceLabelSelectors;
  final List<String> sourceLabelAttrs;
  final _RowField title, id, exactSource, sourceName, size, image;
  final List<_PatternSpec> episodePatterns;
  final List<_PatternSpec> excludePatterns;
  final List<_PatternSpec> animeNamePatterns;
  final List<({RegExp pattern, String replacement})> titleStripPatterns;
  final List<({RegExp pattern, String replacement})> animeCleanupPatterns;
  final List<String> animeNameSeparators;
  final _PatternSpec? fansubPattern;
  final List<({RegExp pattern, int score})> scoreRules;
  final String seriesIdTemplate;
  final String descriptionTemplate;
  final String episodeNameTemplate;
  late final seriesFields = _templateFields(
    '$seriesIdTemplate $descriptionTemplate',
  );
  late final episodeFields = _templateFields(episodeNameTemplate);
  final bool numberedEpisodes;
  final String expectedAnimeName;
  final String expectedAnimeNameQuery;
  final String unknownSourceName;
  final bool requireResource;
  final bool requireEpisodeNumber;
  final bool allowFractionalEpisode;
  final bool dedupeByEpisode;
  final bool sortDescending;
  final int sourceNameBonus;

  static List<String> _aliased(
    Map<String, dynamic> params,
    String singular, {
    List<String> fallback = const <String>[],
  }) =>
      _strings(params['${singular}s'] ?? params[singular], fallback: fallback);

  static Set<String> _templateFields(String template) => {
    for (final match in RuleLanguageSpec.templatePlaceholder.allMatches(
      template,
    ))
      match.group(1)!,
  };

  static _RowField _field(
    Map<String, dynamic> params,
    String name, [
    List<String> defaults = const ['text'],
  ]) {
    final selectors = _aliased(params, '${name}Selector');
    if (selectors.isEmpty) return (_) => '';
    final attrs = _aliased(params, '${name}Attr', fallback: defaults);
    final accessors = selectors
        .map((selector) {
          final nth = TorrentRecordParser._nthChildPattern.firstMatch(selector);
          if (nth == null) return (Element row) => row.querySelector(selector);
          final index = (int.tryParse(nth.group(2)!) ?? 0) - 1;
          final tag = nth.group(1)?.toLowerCase();
          return (Element row) {
            final children = row.children;
            if (index < 0 || index >= children.length) return null;
            final child = children[index];
            return tag == null || child.localName == tag ? child : null;
          };
        })
        .toList(growable: false);
    return (row) {
      for (final select in accessors) {
        final element = select(row);
        if (element == null) continue;
        final value = TorrentRecordParser._elementValue(element, attrs);
        if (value.isNotEmpty) return value;
      }
      return '';
    };
  }

  static List<String> _strings(
    Object? value, {
    List<String> fallback = const <String>[],
  }) {
    if (value is String) {
      final item = value.trim();
      return item.isEmpty ? fallback : <String>[item];
    }
    if (value is List) {
      final items = value
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      return items.isEmpty ? fallback : items;
    }
    return fallback;
  }

  static List<_PatternSpec> _patterns(Object? value) {
    if (value is! List) return const <_PatternSpec>[];
    return value
        .map(_PatternSpec.fromValue)
        .whereType<_PatternSpec>()
        .toList(growable: false);
  }

  static List<({RegExp pattern, String replacement})> _replacements(
    Object? value,
  ) => [
    if (value is List)
      for (final entry in value)
        if (_PatternSpec.fromValue(entry) case final spec?)
          (
            pattern: spec.regExp,
            replacement: entry is Map
                ? entry['replacement']?.toString() ?? ''
                : '',
          ),
  ];

  static List<({RegExp pattern, int score})> _scoreRules(Object? value) => [
    if (value is List)
      for (final entry in value.whereType<Map>())
        if (_PatternSpec.fromValue(entry) case final spec?)
          (pattern: spec.regExp, score: _integer(entry['score'])),
  ];

  static bool _flag(Object? value, {bool fallback = false}) {
    if (value is bool) return value;
    if (value is String) return value.toLowerCase() == 'true';
    return fallback;
  }

  static int _integer(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

typedef _RowField = String Function(Element row);

class _PatternSpec {
  _PatternSpec(this.regExp, this.groupIndex);

  final RegExp regExp;
  final int groupIndex;

  String group(RegExpMatch match) {
    return match.group(groupIndex) ?? '';
  }

  static _PatternSpec? fromValue(Object? value) {
    String pattern;
    var group = 1;
    var caseSensitive = false;
    var multiLine = false;
    var dotAll = false;
    if (value is String) {
      pattern = value;
    } else if (value is Map) {
      pattern = value['pattern']?.toString() ?? '';
      if (value['group'] != null) {
        group = _TorrentRecordConfig._integer(value['group']);
      }
      caseSensitive = _TorrentRecordConfig._flag(value['caseSensitive']);
      multiLine = _TorrentRecordConfig._flag(value['multiLine']);
      dotAll = _TorrentRecordConfig._flag(value['dotAll']);
    } else {
      return null;
    }
    if (pattern.isEmpty) return null;
    return _PatternSpec(
      RegExp(
        pattern,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      ),
      group,
    );
  }
}
