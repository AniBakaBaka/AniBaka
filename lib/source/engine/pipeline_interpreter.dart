import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/html_parser.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';

import 'pipeline_catalog_steps.dart' as catalog;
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

  Future<void> _runSteps(List<PipelineStep> steps, PipelineRun ctx) async {
    final stack = <_First>[];
    var current = steps.iterator;
    // null 表示当前分支只转换值，false 表示收集过但没有命中。
    bool? matched;
    while (true) {
      SourceOperation.check();
      if (!current.moveNext()) {
        if (stack.isEmpty) return;
        final choice = stack.last;
        if (!(matched ?? _hasValue(ctx.value))) {
          choice.restore();
          if (matched == false) choice.missedCollection = true;
          if (choice.branches.moveNext()) {
            current = choice.branches.current.iterator;
            matched = null;
            continue;
          }
          ctx.value = '';
          matched = choice.missedCollection ? false : null;
        }
        if (matched != true) matched = choice.parentMatch ?? matched;
        current = stack.removeLast().resume;
        continue;
      }
      final step = current.current;
      bool? produced;
      switch (step.op) {
        case 'first':
          final branches = step.branches.iterator;
          if (branches.moveNext()) {
            stack.add(_First(current, branches, matched, ctx.checkpoint()));
            current = branches.current.iterator;
            matched = null;
          } else {
            ctx.value = '';
          }
        case 'template':
          ctx.value = ctx.render(step.str('value') ?? '');
        case 'setVar':
          ctx.setVar(
            step.str('name') ?? '_',
            ctx.render(step.str('value') ?? ''),
          );
        case 'query':
          transforms.readQuery(step, ctx);
        case 'fetch':
        case 'follow':
          await ctx.fetchDocument(step);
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
          ctx.value = readJsonPath(ctx.json, step.str('path') ?? '');
        case 'pick':
          transforms.pick(step, ctx);
        case 'baseN':
          ctx.value = transforms.baseN(step, ctx);
        case 'ecPlayer':
          media.ecPlayer(step, ctx);
        case 'maccmsVerify':
          await media.macCmsVerify(step, ctx);
        case 'searchList':
          produced = ctx.addSeries(searchList(step, ctx));
        case 'episodes':
          produced = ctx.addSources(htmlEpisodes(step, ctx));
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
  }

  bool _hasValue(Object? value) => switch (value) {
    null => false,
    String() => value.trim().isNotEmpty,
    List() => value.isNotEmpty,
    Map() => value.isNotEmpty,
    _ => true,
  };
}

class _First {
  _First(this.resume, this.branches, this.parentMatch, this.restore);

  final Iterator<PipelineStep> resume;
  final Iterator<List<PipelineStep>> branches;
  final bool? parentMatch;
  final void Function() restore;
  bool missedCollection = false;
}
