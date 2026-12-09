import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/engine/torrent_records.dart';
import 'package:baka/source/html_parser.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/title_matcher.dart';

final RegExp _httpSchemePattern = RegExp(r'^https?://', caseSensitive: false);

Iterable<Series> searchList(PipelineStep step, PipelineRun ctx) sync* {
  if (ctx.currentString.isEmpty) return;
  final document = ctx.htmlParser.documentFor(ctx.currentString);
  final verificationSelector = step.str('verificationSelector');
  if (verificationSelector != null &&
      verificationSelector.isNotEmpty &&
      document.querySelector(verificationSelector) != null) {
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
  yield* HtmlParser.parseSearchResults(
    document,
    baseUrl: ctx.resolutionBase,
    selectors: step.strList('selectors'),
    detailPattern: step.str('detailPattern'),
    listXPath: step.str('listXPath'),
    nameXPath: step.str('nameXPath') ?? '',
    linkXPath: step.str('linkXPath') ?? '',
    linkSelector: step.str('linkSelector'),
    titleSelector: step.str('titleSelector'),
    titleAttr: step.str('titleAttr') ?? 'text',
    imageSelector: step.str('imageSelector'),
    imageAttr: step.str('imageAttr') ?? 'src',
    nameFilter: namePattern,
    keyword: step.flag('keywordMatch') ? ctx.vars['keyword'] ?? '' : '',
  );
}

Iterable<Source> htmlEpisodes(PipelineStep step, PipelineRun ctx) {
  if (ctx.currentString.isEmpty) return const [];
  final pattern = step.str('episodeNumberPattern');
  final sources = HtmlParser.parseSources(
    ctx.htmlParser.documentFor(ctx.currentString),
    baseUrl: ctx.resolutionBase,
    listSelectors: step.strList('listSelectors'),
    tabSelectors: step.strList('tabSelectors'),
    tabAttr: step.str('tabAttr') ?? 'text',
    roadsXPath: step.str('roadsXPath'),
    itemsXPath: step.str('itemsXPath') ?? '',
    reverseEpisodes: step.flag('reverseEpisodes'),
    episodeNumberPattern: pattern == null ? null : pipelineRegExp(pattern),
  );
  return step.flag('reverse') ? sources.reversed : sources;
}

bool collectTorrentRecords(PipelineStep step, PipelineRun ctx) {
  final html = ctx.currentString;
  if (html.trim().isEmpty) return false;
  final parser = TorrentRecordParser(
    document: ctx.htmlParser.documentFor(html),
    params: step.params,
    baseUrl: ctx.baseUrl,
    pageUrl: ctx.resolutionBase,
  );
  return step.str('mode')?.toLowerCase() == 'episodes'
      ? ctx.addSources(parser.parseSources())
      : ctx.addSeries(parser.parseSeries());
}

/// `jsonSeries`：从 JSON 列表构建 Series（JSON API 搜索）。
Iterable<Series> jsonSeries(
  Object? data,
  PipelineStep step,
  PipelineRun ctx, {
  bool suggest = false,
}) sync* {
  final list = readJsonPath(
    data,
    step.str('listPath') ?? (suggest ? 'list' : ''),
  );
  if (list is! List || list.isEmpty) return;
  final readId = compileJsonPath(step.str('idKey') ?? 'id');
  final readName = compileJsonPath(step.str('nameKey') ?? 'name');
  final readImage = compileJsonPath(step.str('imageKey') ?? 'pic');
  final urlKey = step.str('urlKey');
  final readUrl = urlKey == null ? null : compileJsonPath(urlKey);
  final template = step.str('detailUrlTemplate');
  final descKey = step.str('descKey');
  final readDescription = descKey == null ? null : compileJsonPath(descKey);
  final pageUrl = ctx.resolutionBase;
  late final pageBase = Uri.tryParse(pageUrl);
  late final ruleBase = Uri.tryParse(ctx.baseUrl);
  final alphabet = step.str('idAlphabet') ?? step.str('alphabet') ?? '';
  final encodeId =
      (step.str('idTransform') ?? '').toLowerCase() == 'basen' &&
      alphabet.length >= 2;
  final prefix = step.str('idPrefix') ?? '';
  final suffix = step.str('idSuffix') ?? '';

  final keywordMatch = step.flag('keywordMatch');
  final caseSensitive = keywordMatch && step.flag('caseSensitive');
  final rawKeyword = keywordMatch || suggest
      ? (ctx.vars['keyword'] ?? '').trim()
      : '';
  final keyword = caseSensitive ? rawKeyword : rawKeyword.toLowerCase();
  late final fingerprint = TitleFingerprint(keyword);

  var id = '', rawId = '';
  String? resolveField(String name) => switch (name) {
    'id' => id,
    'rawId' => rawId,
    _ => ctx.resolve(name),
  };
  for (final item in list) {
    if (item is! Map && item is! List) continue;
    final name = readName(item)?.toString().trim() ?? '';
    if (name.isEmpty) continue;
    if (keyword.isNotEmpty) {
      final matchName = caseSensitive ? name : name.toLowerCase();
      if (!matchName.contains(keyword) &&
          !keyword.contains(matchName) &&
          (!suggest ||
              keywordMatch ||
              TitleFingerprint(name).similarityTo(fingerprint) <= 0.10)) {
        continue;
      }
    }
    final rawUrl = readUrl?.call(item)?.toString().trim() ?? '';
    final String seriesUrl;
    if (rawUrl.isNotEmpty) {
      seriesUrl = VideoUrlExtractor.toAbsolute(
        rawUrl,
        pageUrl,
        parsedBase: pageBase,
      );
    } else {
      rawId = readId(item)?.toString().trim() ?? '';
      if (rawId.isEmpty) continue;
      id = rawId;
      if (encodeId) {
        final numeric = int.tryParse(rawId);
        if (numeric != null) id = encodeLittleEndianBaseN(numeric, alphabet);
        id = '$prefix$id$suffix';
      }
      seriesUrl = template == null
          ? id
          : VideoUrlExtractor.toAbsolute(
              renderRuleTemplate(template, resolveField),
              ctx.baseUrl,
              parsedBase: ruleBase,
            );
    }
    if (seriesUrl.isEmpty) continue;
    final pic = readImage(item)?.toString().trim() ?? '';
    yield Series(
      seriesUrl,
      name,
      image: pic.isEmpty
          ? null
          : VideoUrlExtractor.toAbsolute(pic, pageUrl, parsedBase: pageBase),
      description: readDescription?.call(item)?.toString(),
    );
  }
}

Iterable<Source> jsonEpisodes(PipelineStep step, PipelineRun ctx) sync* {
  final flat = step.params.containsKey('episodesPath');
  final rows = readJsonPath(
    ctx.json,
    step.str(flat ? 'episodesPath' : 'sourcesPath') ?? '',
  );
  if (rows is! List || rows.isEmpty) return;
  final episodesKey = step.str('episodesKey') ?? 'episodes';
  final episodeWhere = step.params['episodeWhere'];
  final lineNameKey = step.str('sourceNameKey') ?? 'name';
  final nameKey = step.str('episodeNameKey') ?? step.str('nameKey') ?? 'name';
  final idTemplate =
      step.str('episodeIdTemplate') ?? step.str('detailUrlTemplate') ?? '{id}';
  final nameTemplate = step.str('episodeNameTemplate');
  final reverse = step.flag('reverse');

  for (var line = 0; line < (flat ? 1 : rows.length); line++) {
    final group = !flat && rows[line] is Map ? rows[line] as Map : null;
    final items = flat ? rows : group?[episodesKey];
    if (items is! List) continue;
    final lineId = group?['id']?.toString();
    final lineIndex = line.toString();
    final episodes = <Episode>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[reverse ? items.length - 1 - i : i];
      if (item is! Map && item is! String && item is! num) continue;
      final fields = item is Map ? item : null;
      if (episodeWhere is Map &&
          !episodeWhere.entries.every(
            (field) =>
                fields != null &&
                fields.containsKey(field.key) &&
                fields[field.key].toString() == field.value.toString(),
          )) {
        continue;
      }
      final rowId = fields == null ? item : fields['id'];
      final id = renderRuleTemplate(
        idTemplate,
        (key) => switch (key) {
          'source_id' => lineId,
          'source_index' => lineIndex,
          'index' => '${i + 1}',
          'id' when fields == null => rowId.toString(),
          _ when fields != null && fields.containsKey(key) =>
            fields[key]?.toString(),
          _ => ctx.resolve(key),
        },
      );
      final trimmed = id.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('%') &&
              decodeUrlComponent(trimmed)?.trim().isEmpty == true) {
        continue;
      }
      var name =
          (nameKey == 'id' ? rowId : fields?[nameKey])?.toString().trim() ?? '';
      if (name.isEmpty) {
        name = nameTemplate == null
            ? 'Episode ${i + 1}'
            : renderRuleTemplate(
                nameTemplate,
                (key) => switch (key) {
                  'index' => '${i + 1}',
                  'index0' => '$i',
                  'id' => rowId?.toString(),
                  _ => ctx.resolve(key),
                },
              );
      }
      episodes.add(Episode(id, i, name));
    }
    if (episodes.isNotEmpty) {
      final name =
          (flat
                  ? ctx.render(step.str('sourceName') ?? '')
                  : group?[lineNameKey]?.toString() ?? '')
              .trim();
      yield Source(episodes, name.isEmpty ? null : name);
    }
  }
}

/// `maccmsApiEpisodes`：解析 MacCMS provide API 的播放线路。
/// `vod_play_url` 以 `$$$` 分线路、`#` 分剧集、`$` 分标题与地址。
Iterable<Source> macCmsApiEpisodes(PipelineStep step, PipelineRun ctx) sync* {
  var item = readJsonPath(ctx.json, step.str('listPath') ?? 'list');
  if (item is List) {
    final index = step.intValue('index') ?? 0;
    if (index < 0 || index >= item.length) return;
    item = item[index];
  }
  if (item is! Map) return;

  final urls = item[step.str('urlKey') ?? 'vod_play_url']?.toString() ?? '';
  if (urls.isEmpty) return;
  final names = item[step.str('fromKey') ?? 'vod_play_from']?.toString() ?? '';
  final sourceNames = names.split(r'$$$');

  final directOnly = step.flag('directOnly');
  final preferHls = step.flag('preferHls');
  final others = preferHls ? <Source>[] : null;
  final pageUrl = ctx.resolutionBase;
  for (final (sourceIndex, group) in urls.split(r'$$$').indexed) {
    final name = sourceIndex < sourceNames.length
        ? sourceNames[sourceIndex].trim()
        : '';
    final episodes = <Episode>[];
    var isHls = false;
    for (final rawEntry in group.split('#')) {
      final separator = rawEntry.indexOf(r'$');
      if (separator < 0) continue;
      final rawId = rawEntry
          .substring(separator + 1)
          .trim()
          .replaceAll(r'\/', '/');
      if (rawId.isEmpty) continue;
      final isDirect = _httpSchemePattern.hasMatch(rawId);
      if (directOnly && !isDirect) continue;
      final episodeId = isDirect
          ? VideoUrlExtractor.normalizeResolvedUrl(rawId, pageUrl)
          : rawId;
      if (preferHls && !isHls) {
        isHls = VideoUrlExtractor.isHlsUrl(episodeId);
      }
      final title = rawEntry.substring(0, separator).trim();
      episodes.add(
        Episode(
          episodeId,
          episodes.length,
          title.isEmpty ? 'Episode ${episodes.length + 1}' : title,
        ),
      );
    }
    if (episodes.isEmpty) continue;
    final source = Source(
      episodes,
      name.isEmpty ? '线路${sourceIndex + 1}' : name,
    );
    if (others != null && !isHls) {
      others.add(source);
    } else {
      yield source;
    }
  }
  if (others != null) yield* others;
}
