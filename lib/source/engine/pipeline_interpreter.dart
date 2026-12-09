import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';

import 'pipeline_catalog_steps.dart' as catalog;
import 'pipeline_document_steps.dart';
import 'pipeline_media_steps.dart' as media;
import 'pipeline_transform_steps.dart' as transforms;

typedef PipelinePlayResult = ({
  String url,
  HlsPlaylist? playlist,
  Map<String, String> mediaHeaders,
  List<String> cookieNames,
  List<String> cookiePrefixes,
});

/// anx-rule/2 顺序解释器；实例无状态，可并发复用。
class PipelineInterpreter {
  const PipelineInterpreter();

  Future<List<Series>> runSearch(
    SourceRule rule,
    PipelineHost host,
    String keyword,
  ) async {
    final ctx = PipelineRun(host, rule.baseUrl, 'keyword', keyword);
    await _runSteps(rule.search, ctx);
    return ctx.seriesById.values.toList(growable: false);
  }

  Future<List<Source>> runDetail(
    SourceRule rule,
    PipelineHost host,
    String seriesId,
  ) async {
    final ctx = PipelineRun(host, rule.baseUrl, 'seriesId', seriesId);
    await _runSteps(rule.detail, ctx);
    return ctx.sources;
  }

  Future<PipelinePlayResult> runPlayMedia(
    SourceRule rule,
    PipelineHost host,
    String episodeId,
  ) async {
    final ctx = PipelineRun(host, rule.baseUrl, 'episodeId', episodeId);
    await _runSteps(rule.play, ctx);
    final url = ctx.currentString;
    final playlist = ctx.value is HlsPlaylist ? ctx.value as HlsPlaylist : null;
    if (url.isEmpty && playlist == null) {
      return (
        url: '',
        playlist: null,
        mediaHeaders: const <String, String>{},
        cookieNames: const <String>[],
        cookiePrefixes: const <String>[],
      );
    }
    return (
      url: VideoUrlExtractor.normalizeResolvedUrl(url, ctx.baseFor(url)),
      playlist: playlist,
      mediaHeaders: ctx.media.headers,
      cookieNames: ctx.media.cookieNames,
      cookiePrefixes: ctx.media.cookiePrefixes,
    );
  }

  Future<bool?> _runSteps(List<PipelineStep> steps, PipelineRun ctx) async {
    // 有收集步骤时看是否命中，重复 ID 也算命中。其余分支看当前值。
    bool? matched;
    for (final step in steps) {
      SourceOperation.check();
      bool? produced;
      switch (step.op) {
        case 'first':
          produced = await _runFirst(step.branches, ctx);
        case 'template':
          ctx.value = ctx.render(step.str('value') ?? '');
        case 'setVar':
          ctx.vars[step.str('name') ?? '_'] = ctx.render(
            step.str('value') ?? '',
          );
        case 'query':
          transforms.readQuery(step, ctx);
        case 'fetch':
        case 'follow':
          await fetchDocument(step, ctx);
        case 'delay':
          final ms = step.intValue('ms') ?? step.intValue('delay') ?? 0;
          if (ms > 0) {
            await SourceOperation.delay(Duration(milliseconds: ms));
          }
        case 'select':
          await selectFromDocument(step, ctx);
        case 'urlDecode':
          final input = ctx.render(step.str('input'));
          ctx.value = decodeUrlComponent(input, form: step.flag('form')) ?? '';
        case 'regex':
        case 'replace':
        case 'crypto':
          ctx.value = transforms.transform(step, ctx);
        case 'json':
          ctx.value = jsonPath(ctx.json, step.str('path') ?? '');
        case 'pick':
          transforms.pick(step, ctx);
        case 'baseN':
          ctx.value = transforms.baseN(step, ctx);
        case 'ecPlayer':
          media.ecPlayer(step, ctx);
        case 'maccmsVerify':
          await media.macCmsVerify(step, ctx);
        case 'searchList':
          produced = ctx.addSeries(catalog.searchList(step, ctx));
        case 'episodes':
          produced = ctx.addSources(catalog.htmlEpisodes(step, ctx));
        case 'torrentRecords':
          produced = catalog.collectTorrentRecords(step, ctx);
        case 'jsonSeries':
          produced = ctx.addSeries(catalog.jsonSeries(ctx.json, step, ctx));
        case 'jsonEpisodes':
          produced = ctx.addSources(catalog.jsonEpisodes(step, ctx));
        case 'maccmsApiEpisodes':
          produced = ctx.addSources(catalog.macCmsApiEpisodes(step, ctx));
        case 'videoUrl':
          ctx.value = VideoUrlExtractor.extractBest(
            ctx.currentString.trim(),
            ctx.resolutionBase,
          );
        case 'hlsManifest':
          ctx.value = HlsPlaylist.tryParseVod(
            ctx.currentString,
            ctx.resolutionBase,
          );
        case 'setMediaHeaders':
          media.setMediaHeaders(step, ctx);
        case 'playerAaaa':
          media.playerAaaa(step, ctx);
        case 'playerDecrypt':
          media.playerDecrypt(step, ctx);
        case 'sniff':
          await media.sniff(step, ctx);
        case 'hhPlayer':
          await media.hhPlayer(step, ctx);
        case 'maccmsSuggest':
          produced = await media.macCmsSuggest(step, ctx);
        default:
          Log.w('Pipeline', '未知 op: ${step.op}');
          ctx.value = '';
      }
      if (produced != null) matched = produced || matched == true;
    }
    SourceOperation.check();
    return matched;
  }

  Future<bool?> _runFirst(
    List<List<PipelineStep>> branches,
    PipelineRun ctx,
  ) async {
    final input = ctx.value;
    final page = ctx.loadedUrl;
    final mediaOptions = ctx.media;
    final variables = Map.of(ctx.vars);
    for (final branch in branches) {
      // Dart may resume awaiters synchronously. Yield in both directions for
      // deeply nested rules, including when a step throws.
      try {
        final collected = await Future.microtask(() => _runSteps(branch, ctx));
        if (collected ?? _isNonEmpty(ctx.value)) return collected;
      } finally {
        await null;
      }
      ctx.value = input;
      ctx.loadedUrl = page;
      ctx.media = mediaOptions;
      ctx.vars
        ..clear()
        ..addAll(variables);
    }
    ctx.value = '';
    return null;
  }

  bool _isNonEmpty(Object? value) {
    if (value == null) return false;
    if (value is String) return value.trim().isNotEmpty;
    if (value is List) return value.isNotEmpty;
    if (value is Map) return value.isNotEmpty;
    return true;
  }

  /// 渲染字符串模板：把 `{name}` 替换为 [resolve] 的返回值（`null` 视为空串），
  /// 并做 URL 编码（除非用 `{name:raw}`）。
  static String renderTemplate(
    String template,
    String? Function(String) resolve,
  ) => renderRuleTemplate(template, resolve);

  static Object? jsonPath(Object? value, String path) =>
      readJsonPath(value, path);

  static String decodeMappedBase64(
    String encoded,
    Map<String, String> charMap,
  ) => transforms.decodeMappedBase64(encoded, charMap);
}
