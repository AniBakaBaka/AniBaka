import 'dart:convert';

import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/engine/rule_validator.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/source_operation.dart';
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
    test('JSON 搜索编码关键词，按 ID 去重并解析详情和封面地址', () async {
      final host = FakeHost({
        'https://example.com/api?wd=%E5%AD%A4%E7%8B%AC':
            '{"list":[{"id":"42","name":"孤独摇滚","pic":"/p.jpg"},'
            '{"id":"42","name":"重复结果"}]}',
      });
      final series = (await _search(
        const [
          PipelineStep('fetch', {'url': '/api?wd={keyword}'}),
          PipelineStep('jsonSeries', {
            'listPath': 'list',
            'detailUrlTemplate': '/detail/{id}',
          }),
        ],
        keyword: '孤独',
        host: host,
      )).single;
      expect(series.name, '孤独摇滚');
      expect(series.seriesId, 'https://example.com/detail/42');
      expect(series.image, 'https://example.com/p.jpg');
    });

    test('HTML 搜索找不到指定列表时使用备用选择器', () async {
      final results = await _search(const [
        PipelineStep('template', {
          'value':
              '<a href="/detail/wrong">Wrong</a>'
              '<section><a href="/detail/right" title="Right">Right</a></section>',
        }),
        PipelineStep.first([
          [
            PipelineStep('searchList', {'selectors': '.missing'}),
          ],
          [
            PipelineStep('searchList', {'selectors': 'section'}),
          ],
        ]),
      ]);
      expect(results.map((series) => series.name), ['Right']);
    });

    test('搜索只对当前同源页面报告需要验证', () async {
      const form = '<button class="verify">Continue</button>';
      const search = '/search?q={keyword}';
      final host = FakeHost({
        '$_baseUrl/search?q=one': form,
        '$_baseUrl/search?q=two': '<main>No results</main>',
        'https://other.test/search?q=one': form,
      });
      SourceRule rule(String url) => _fixture.copyWith(
        search: [
          PipelineStep('fetch', {'url': url}),
          const PipelineStep('searchList', {
            'selectors': ['a.result'],
            'verificationSelector': '.verify',
          }),
        ],
      );
      await expectLater(
        _engine.runSearch(rule(search), host, 'one'),
        throwsA(
          isA<SourceSearchVerificationRequired>().having(
            (error) => error.page.toString(),
            'page',
            '$_baseUrl/search?q=one',
          ),
        ),
      );
      expect(await _engine.runSearch(rule(search), host, 'two'), isEmpty);
      expect(
        await _engine.runSearch(rule('https://other.test$search'), host, 'one'),
        isEmpty,
      );
    });
  });

  group('剧集和线路', () {
    test('JSON 详情按线路生成剧集名称和播放 ID', () async {
      final host = FakeHost({
        'https://example.com/detail/1':
            '{"playlist":[{"id":"a","name":"线路A","eps":'
            '[{"vid":"e1","t":"第1集"},{"vid":"e2","t":"第2集"}]}]}',
      });
      final sources = await _detail(
        const [
          PipelineStep('follow', {}),
          PipelineStep('jsonEpisodes', {
            'sourcesPath': 'playlist',
            'episodesKey': 'eps',
            'episodeNameKey': 't',
            'sourceNameKey': 'name',
            'episodeIdTemplate': '/watch/{vid}?s={source_id}&ep={index}',
          }),
        ],
        seriesId: '/detail/1',
        host: host,
      );
      final source = sources.single;
      expect(source.sourceName, '线路A');
      expect(source.episodes.map((e) => (e.episodeId, e.name)), [
        ('/watch/e1?s=a&ep=1', '第1集'),
        ('/watch/e2?s=a&ep=2', '第2集'),
      ]);
    });

    test('MacCMS 跳过空线路并保留后续线路的名称', () async {
      final sources = await _detail(
        const [PipelineStep('maccmsApiEpisodes', {})],
        seriesId: jsonEncode({
          'list': [
            {
              'vod_play_from': r'Empty$$$Second',
              'vod_play_url': r'$$$broken##$opaque$id#end$',
            },
          ],
        }),
      );
      expect(sources.single.sourceName, 'Second');
      final episode = sources.single.episodes.single;
      expect(
        (episode.episodeId, episode.episode, episode.name),
        (r'opaque$id', 0, 'Episode 1'),
      );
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

    test('目录合并线路时保留缺集的位置', () {
      final catalog = PlaybackCatalog.fromSources([
        Source([Episode('a', 0, 'One'), Episode('c', 1000000, 'Special')]),
        Source([Episode('b', 1, 'Two'), Episode('d', 0, 'Alternate')]),
      ]);
      expect(catalog.episodes.map((e) => e.title), ['One', 'Two', 'Special']);
      expect(catalog.episodes.map((e) => e.lines), [
        ['a', 'd'],
        ['', 'b'],
        ['c', ''],
      ]);
    });
  });

  group('播放', () {
    test('播放页的默认和自定义 meta 选择器解析相同的本地样例', () async {
      const html =
          '<meta charset="utf-8" id=""><meta charset="utf-8" id="now_1">'
          '<meta name="VIEWPORT" id="now_K">'
          '<script>var config={"url":"GeuNsrCogplZ5fAtPU/Hlw=="};</script>';
      for (final selectors in [
        const <String, String>{},
        const {'viewportSelector': '#now_K', 'charsetSelector': '#now_1'},
      ]) {
        final result = await _play([
          const PipelineStep('template', {'value': html}),
          PipelineStep('playerDecrypt', {'salt': 'fixture', ...selectors}),
        ]);
        expect(result.url, '$_baseUrl/video.mp4');
      }
    });

    test('AES 规则继续接受带分隔符和末尾半字节的十六进制输入', () async {
      final media = await _play(const [
        PipelineStep('crypto', {
          'algo': 'aes-cbc',
          'key': '00010203:04050607:08090a0b:0c0d0e0f',
          'keyEncoding': 'hex',
          'iv': '101112131415161718191a1b1c1d1e1f',
          'ivEncoding': 'hex',
          'input': 'D58596DB 91CEDB2B 62392542 2FCE65A0 F',
          'inputEncoding': 'hex',
        }),
      ]);
      expect(media.url, '$_baseUrl/media/file.mp4');
    });

    test('播放页命中直链后结束分支选择', () async {
      const direct = 'https://cdn.example.com/v.m3u8';
      final host = FakeHost({
        '$_baseUrl/watch':
            '<i data-src="${base64Encode(utf8.encode(direct))}"></i>',
      });
      final media = await _play(
        const [
          PipelineStep('follow', {}),
          PipelineStep.first([
            [
              PipelineStep('regex', {
                'pattern': 'data-src="([^"]+)"',
                'group': 1,
              }),
              PipelineStep('crypto', {'algo': 'base64', 'mode': 'decrypt'}),
            ],
            [
              PipelineStep('fetch', {'url': '/fallback'}),
            ],
          ]),
        ],
        episodeId: '/watch',
        host: host,
      );
      expect(media.url, direct);
      expect(host.requests.single.url, '$_baseUrl/watch');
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

    test('WebView 等页面就绪后提取视频地址', () async {
      const ready = '<video src="https://cdn.example.com/ready.mp4"></video>';
      final host = FakeWebviewHost((url, isReady) {
        expect(url, '$_baseUrl/watch');
        expect(isReady!('<p>Loading</p>'), isFalse);
        expect(isReady(ready), isTrue);
        return ready;
      });
      final media = await _play(
        const [
          PipelineStep('sniff', {
            'goal': 'html',
            'readyContains': ['<video'],
          }),
          PipelineStep('videoUrl', {}),
        ],
        episodeId: '/watch',
        host: host,
      );
      expect(media.url, 'https://cdn.example.com/ready.mp4');
    });
  });

  group('回退和取消', () {
    test('嵌套分支只收集到已有 ID 也算命中', () async {
      const collect = PipelineStep('jsonSeries', {});
      final host = FakeHost();
      final result = await _search(
        const [
          collect,
          PipelineStep.first([
            [
              PipelineStep.first([
                [collect],
              ]),
              PipelineStep('template', {'value': ''}),
            ],
            [
              PipelineStep('fetch', {'url': '/unexpected'}),
            ],
          ]),
        ],
        keyword: '[{"id":"show","name":"Title"}]',
        host: host,
      );
      expect(result.single.seriesId, 'show');
      expect(host.requests, isEmpty);
    });

    test('深层 first 分支返回选中的值并传播步骤错误', () async {
      List<PipelineStep> nested(PipelineStep leaf) {
        var steps = [leaf];
        for (var depth = 0; depth < 2048; depth++) {
          steps = [
            PipelineStep.first([steps]),
          ];
        }
        return steps;
      }

      final result = await _play(
        nested(const PipelineStep('template', {'value': '/video.mp4'})),
      );
      expect(result.url, '$_baseUrl/video.mp4');
      await expectLater(
        _detail(
          nested(const PipelineStep('episodes', {'episodeNumberPattern': '('})),
          seriesId: '<p></p>',
        ),
        throwsFormatException,
      );
    });

    test('详情只有无效剧集 ID 时会继续尝试备用分支', () async {
      final host = FakeHost({
        'https://example.com/bad':
            '{"episodes":[{"name":"missing"},{"id":null},{"id":"  "}]}',
        'https://example.com/good':
            '{"episodes":[{"id":"valid","name":"episode"}]}',
      });
      final result = await _detail(
        const [
          PipelineStep.first([
            [
              PipelineStep('fetch', {'url': '/bad'}),
              PipelineStep('jsonEpisodes', {'episodesPath': 'episodes'}),
            ],
            [
              PipelineStep('fetch', {'url': '/good'}),
              PipelineStep('jsonEpisodes', {'episodesPath': 'episodes'}),
            ],
          ]),
        ],
        seriesId: '/series',
        host: host,
      );
      expect(result.single.episodes.single.episodeId, 'valid');
      expect(host.requests, hasLength(2));
    });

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

    test('规则校验报告非法正则和未知操作', () {
      final rule = _fixture.copyWith(
        search: const [
          PipelineStep('regex', {'pattern': '('}),
          PipelineStep('bogusOp', {}),
        ],
      );
      final v = RuleValidator.validate(rule);
      expect(v.isValid, isFalse);
      expect(v.errors, contains(contains('正则')));
      expect(v.errors, contains(contains('未知 op')));
    });
  });
}
