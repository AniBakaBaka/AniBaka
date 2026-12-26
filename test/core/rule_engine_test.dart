import 'dart:convert';

import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:test/test.dart';

import '../support/fake_pipeline_host.dart';

const _baseUrl = 'https://example.com';
const _fixture = SourceRule(
  id: 'fixture',
  name: 'Fixture',
  baseUrl: _baseUrl,
  useWebview: true,
);
const _engine = PipelineInterpreter();

Future<List<Series>> _search(
  List<PipelineStep> steps, {
  String keyword = '',
  PipelineHost? host,
}) => _engine.runSearch(
  _fixture.copyWith(search: steps),
  host ?? FakeHost(),
  keyword,
);

Future<List<Source>> _detail(
  List<PipelineStep> steps, {
  String seriesId = '',
  PipelineHost? host,
}) => _engine.runDetail(
  _fixture.copyWith(detail: steps),
  host ?? FakeHost(),
  seriesId,
);

Future<PipelinePlayResult> _play(
  List<PipelineStep> steps, {
  String episodeId = '',
  PipelineHost? host,
}) => _engine.runPlayMedia(
  _fixture.copyWith(play: steps),
  host ?? FakeHost(),
  episodeId,
);

void main() {
  group('搜索', () {
    test('建议接口保留别名匹配，正常空列表不再请求另一条路径', () async {
      const steps = [PipelineStep('maccmsSuggest', {})];
      const url = '$_baseUrl/index.php/ajax/suggest?mid=1&wd=ABC&limit=20';
      final host = FakeHost({url: '{"list":[{"id":1,"name":"动画"}]}'});
      final results = await _search(steps, keyword: 'ABC', host: host);
      expect(results.single.name, '动画');
      final empty = FakeHost({url: '{"list":[]}'});
      expect(await _search(steps, keyword: 'ABC', host: empty), isEmpty);
      expect(empty.requests.single.url, url);
    });

    test('首个选择器只有无关标题时继续匹配后续选择器', () async {
      final results = await _search(const [
        PipelineStep('template', {
          'value':
              '<a class="related" href="/other">Other</a>'
              '<a class="results" href="/show">My Show</a>',
        }),
        PipelineStep('searchList', {
          'selectors': ['.related', '.results'],
          'keywordMatch': true,
        }),
      ], keyword: 'show');
      expect(results.single.seriesId, '$_baseUrl/show');
    });
  });

  group('剧集和线路', () {
    test('稀疏集号按序合并，标题取首条线路，同一线路保留最后一个地址', () {
      final catalog = PlaybackCatalog.fromSources([
        Source([Episode('old', 9), Episode('new', 9, '第十集')]),
        Source([Episode('start', 0), Episode('other', 9, '10')]),
      ]);
      expect(catalog.episodes.first.lines, ['', 'start']);
      expect(catalog.episodes.last.lines, ['new', 'other']);
      expect(catalog.episodes.last.title, '第十集');
    });

    test('剧集 ID 和标题可以使用指定字段，缺失的 ID 不生成空链接', () async {
      final sources = await _detail(const [
        PipelineStep('jsonEpisodes', {
          'episodesPath': '',
          'idKey': 'key',
          'episodeIdTemplate': '/play/{id}',
          'episodeNameTemplate': '第{index}集 #{id:raw}',
        }),
      ], seriesId: '[{"key":7},{"id":"wrong"}]');
      expect(sources.single.episodes.single.episodeId, '/play/7');
      expect(sources.single.episodes.single.name, '第1集 #7');
    });

    test('分页收集剧集时去重，并在下一页指回首页时停止', () async {
      final host = FakeHost({
        '$_baseUrl/list': '<b>1</b><b>2</b><a href="pages/2">Next</a>',
        '$_baseUrl/pages/2': '<b>2</b><b>3</b><a href="../list#top">Next</a>',
      });
      final sources = await _detail(
        const [
          PipelineStep('follow', {}),
          PipelineStep('select', {
            'css': 'b',
            'all': true,
            'unique': true,
            'nextSelector': 'a',
            'maxPages': 5,
          }),
          PipelineStep('jsonEpisodes', {'episodesPath': ''}),
        ],
        seriesId: '/list',
        host: host,
      );
      expect(sources.single.episodes.map((e) => e.episodeId), ['1', '2', '3']);
      expect(host.requests.map((r) => r.url), [
        '$_baseUrl/list',
        '$_baseUrl/pages/2',
      ]);
    });
  });

  group('播放', () {
    test('广告文件名要有边界，保留完整媒体链接和签名', () {
      const url = '$_baseUrl/download.mp4?from=1&key=2';
      expect(VideoUrlExtractor.extractBest(url, _baseUrl), url);
      expect(
        VideoUrlExtractor.classify('$_baseUrl/upload.m3u8'),
        VideoUrlKind.playlist,
      );
      expect(
        VideoUrlExtractor.classify('$_baseUrl/ad.mp4'),
        VideoUrlKind.nonMedia,
      );
    });

    test('通用表单播放管线保留令牌、相对 URL 和媒体 Cookie 声明', () async {
      final host = FakeHost({
        'https://example.com/api': '{"s":[{"src":"media/video.mp4"}]}',
      });
      const steps = [
        PipelineStep('urlDecode', {}),
        PipelineStep('setVar', {'name': 'token', 'value': '{url:raw}'}),
        PipelineStep('fetch', {
          'url': '/api',
          'method': 'POST',
          'contentType': 'form',
          'body': {'d': '{token:raw}'},
        }),
        PipelineStep('json', {'path': 's[0].src'}),
        PipelineStep('setMediaHeaders', {
          'headers': {'Referer': 'https://example.com/'},
          'cookieNames': ['e'],
          'cookiePrefixes': ['cf_'],
        }),
      ];

      const token = '{"id":42,"key":"a+b%/=& 字"}';
      final result = await _play(
        steps,
        episodeId: Uri.encodeComponent(token),
        host: host,
      );
      final request = host.requests.single;
      expect(request.method, 'POST');
      expect(request.contentType, 'form');
      expect(request.body, {'d': token});
      expect(result.url, 'https://example.com/media/video.mp4');
      expect(result.mediaHeaders['Referer'], 'https://example.com/');
      expect(result.cookieNames, ['e']);
      expect(result.cookiePrefixes, ['cf_']);
    });
  });

  group('回退和取消', () {
    test('外层分支回退还原内层写入的变量、页面地址和播放元数据', () async {
      final media = await _play(const [
        PipelineStep('setVar', {'name': 'id', 'value': 'original'}),
        PipelineStep.first([
          [
            PipelineStep.first([
              [
                PipelineStep('fetch', {'url': '/other/page'}),
                PipelineStep('setVar', {'name': 'id', 'value': 'inner'}),
                PipelineStep('setVar', {'name': 'added', 'value': 'leaked'}),
                PipelineStep('template', {'value': 'selected'}),
              ],
            ]),
            PipelineStep('setMediaHeaders', {
              'headers': {'X-Leak': 'yes'},
              'cookieNames': ['private'],
              'cookiePrefixes': ['session_'],
            }),
            PipelineStep('setVar', {'name': 'id', 'value': 'discarded'}),
            PipelineStep('template', {'value': ''}),
          ],
          [
            PipelineStep('template', {'value': '{id:raw}{added:raw}'}),
          ],
        ]),
      ], episodeId: '/shows/watch');
      expect(media.url, 'https://example.com/shows/original');
      expect(media.mediaHeaders, isEmpty);
      expect(media.cookieNames, isEmpty);
      expect(media.cookiePrefixes, isEmpty);
    });

    test('取消后停止当前分支，也不请求备用分支', () async {
      final host = FakeHost();
      final operation = SourceOperation();
      addTearDown(operation.close);
      late Future<List<Series>> pipeline;
      final work = operation.run(
        () => pipeline = _search(
          const [
            PipelineStep.first([
              [
                PipelineStep('delay', {'ms': 10000}),
                PipelineStep('fetch', {'url': '/obsolete'}),
              ],
              [
                PipelineStep('fetch', {'url': '/fallback'}),
              ],
            ]),
          ],
          keyword: 'query',
          host: host,
        ),
      );
      final cancelled = throwsA(isA<RequestCancelledException>());
      final stopped = Future.wait([
        expectLater(work, cancelled),
        expectLater(pipeline, cancelled),
      ]);
      operation.cancel();
      await stopped;
      expect(host.requests, isEmpty);
    });
  });

  group('规则配置', () {
    test('配方补齐缺少的阶段，保存并重新载入后仍能播放', () async {
      const search = [
        PipelineStep('fetch', {'url': '/custom-search'}),
      ];
      final rule = const SourceRule(
        id: 's',
        name: 'S',
        baseUrl: _baseUrl,
        recipes: ['maccms', 'player_aaaa'],
        search: search,
      ).expandRecipes();
      expect(rule.search.single.params['url'], '/custom-search');
      expect(rule.detail.first.op, 'follow');
      final restored = SourceRule.fromJson(
        jsonDecode(jsonEncode(rule.toJson())) as Map<String, dynamic>,
      );
      final host = FakeHost({
        '$_baseUrl/watch':
            'var player_aaaa={"url":"https://cdn.example.com/v.m3u8","encrypt":0};',
      });
      expect(
        (await _engine.runPlayMedia(restored, host, '/watch')).url,
        'https://cdn.example.com/v.m3u8',
      );
    });
  });
}
