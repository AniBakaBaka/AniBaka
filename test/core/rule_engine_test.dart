import 'package:baka/source/engine/torrent_records.dart';
import 'package:baka/source/html_parser.dart';
import 'package:html/parser.dart' as html;
import 'package:baka/source/runtime/source_operation.dart';
import 'dart:convert';
import 'dart:io';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/engine/recipes.dart';
import 'package:baka/source/engine/rule_validator.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:test/test.dart';

/// Stub only I/O; fixtures run through the same parsers as production.
class FakeHost implements PipelineHost {
  FakeHost(this.responses);
  final Map<String, String> responses;
  final requests =
      <({String url, String method, Object? body, String? contentType})>[];

  @override
  bool get allowWebview => false;

  @override
  Future<String> fetch(
    String url, {
    String method = 'GET',
    Map<String, String>? headers,
    Object? body,
    String? referer,
    String? contentType,
    RequestPriority priority = RequestPriority.search,
  }) async {
    requests.add((
      url: url,
      method: method,
      body: body,
      contentType: contentType,
    ));
    return responses[url] ?? '';
  }

  @override
  Future<String> renderWithWebview(
    String url, {
    bool Function(String html)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async => '';
  @override
  Future<String> sniffWithWebview(
    String url, {
    required Duration timeout,
    String? stopWhenVisible,
  }) async => '';
}

class VerifyCheckHost extends FakeHost {
  VerifyCheckHost() : super(const {});

  var pageFetches = 0;
  String? verifyMethod;
  Object? verifyBody;
  String? verifyContentType;

  @override
  Future<String> fetch(
    String url, {
    String method = 'GET',
    Map<String, String>? headers,
    Object? body,
    String? referer,
    String? contentType,
    RequestPriority priority = RequestPriority.search,
  }) async {
    if (url == 'https://example.com/index.php/ajax/verify_check?type=search') {
      verifyMethod = method;
      verifyBody = body;
      verifyContentType = contentType;
      return '{"code":1,"msg":"ok"}';
    }
    if (url == 'https://example.com/search/x') {
      pageFetches++;
      if (pageFetches == 1) {
        return '''
          <script>
            const key = new Uint8Array([0x4e, 0x3f, 0xa9, 0xc2]);
            MAC.Ajax('/index.php/ajax/verify_check?type=search', 'post');
          </script>
        ''';
      }
      return '<li><a href="/detail/1" title="verified">verified</a></li>';
    }
    return '';
  }
}

class _WebviewHost extends FakeHost {
  _WebviewHost(this.render, {Map<String, String> responses = const {}})
    : super(responses);

  final String Function(String, bool Function(String)?, Duration, Duration)
  render;
  Duration? videoTimeout;
  String? stopSelector;

  @override
  bool get allowWebview => true;

  @override
  Future<String> renderWithWebview(
    String url, {
    bool Function(String)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async => render(url, isReady, timeout, settleDelay);

  @override
  Future<String> sniffWithWebview(
    String url, {
    required Duration timeout,
    String? stopWhenVisible,
  }) async {
    videoTimeout = timeout;
    stopSelector = stopWhenVisible;
    return url;
  }
}

SourceRule _rule(List<Map<String, dynamic>> play) => SourceRule.fromJson({
  'format': kSourceRuleFormatV2,
  'id': 'test',
  'name': 'Test',
  'baseUrl': 'https://example.com',
  'search': const [],
  'detail': const [],
  'play': play,
  'useWebview': true,
});

SourceRule _pipelineRule({
  List<PipelineStep> search = const [],
  List<PipelineStep> detail = const [],
  List<PipelineStep> play = const [],
}) => SourceRule(
  id: 'fixture',
  name: 'Fixture',
  baseUrl: 'https://example.com',
  search: search,
  detail: detail,
  play: play,
);

const _baseUrl = 'https://example.com';

Map<String, dynamic> _torrentParams([
  Map<String, dynamic> overrides = const {},
]) => {
  'rowSelector': 'li',
  'titleSelector': 'a',
  'idSelector': 'a',
  'sourceNameSelector': 'b',
  'sizeSelector': 'small',
  'imageSelector': 'img',
  'fansubPattern': r'^\[([^\]]+)\]',
  'animeNamePatterns': [r'\]\s*(.+?)\s*\['],
  'episodePatterns': [r'\[(\d+(?:\.\d+)?)\]'],
  'excludePatterns': ['Batch'],
  ...overrides,
};

String _release(
  String id,
  String title, {
  String group = '',
  String image = '',
}) =>
    '<li><a href="$id">$title</a><b>$group</b><small>500 MB</small>'
    '${image.isEmpty ? '' : '<img src="$image">'}</li>';

void main() {
  test('catalog keeps line positions when a later line fills a gap', () {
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

  group('JSON and MacCMS output', () {
    const interpreter = PipelineInterpreter();
    final host = FakeHost(const {});

    test('search detail URLs render encoded and raw placeholders once', () async {
      const id = 'A/B &{rawId}';
      final results = await interpreter.runSearch(
        _pipelineRule(
          search: const [
            PipelineStep('setVar', {
              'name': 'section',
              'value': 'catalog/show',
            }),
            PipelineStep('fetch', {'url': '/search'}),
            PipelineStep('jsonSeries', {
              'detailUrlTemplate': '/{section:raw}?id={id}&original={rawId}',
            }),
          ],
        ),
        FakeHost({
          '$_baseUrl/search': jsonEncode([
            {'id': id, 'name': 'Show'},
          ]),
        }),
        '',
      );
      expect(
        results.single.seriesId,
        '$_baseUrl/catalog/show?id=A%2FB%20%26%7BrawId%7D&original=A%2FB%20%26%7BrawId%7D',
      );
    });

    for (final raw in [false, true]) {
      test(
        'JSON IDs preserve encoding, nulls, indexes and variables: raw=$raw',
        () async {
          final rule = _pipelineRule(
            detail: [
              const PipelineStep('setVar', {
                'name': 'id',
                'value': 'fallback /',
              }),
              PipelineStep('template', {
                'value': jsonEncode({
                  'episodes': [
                    {'id': null},
                    {'id': '\t\u00a0 '},
                    {'id': 17, 'name': 'Number'},
                    {'id': '剧 1/?#'},
                    {'id': '%20'},
                    {'id': '%2F'},
                    {'id': '50%'},
                    {'name': 'Inherited'},
                  ],
                }),
              }),
              PipelineStep('jsonEpisodes', {
                'episodesPath': 'episodes',
                'episodeIdTemplate': raw ? '{id:raw}' : '{id}',
              }),
            ],
          );
          final episodes = (await interpreter.runDetail(
            rule,
            host,
            '42',
          )).single.episodes;
          expect(
            episodes.map((episode) => episode.episodeId),
            raw
                ? ['17', '剧 1/?#', '%2F', '50%', 'fallback /']
                : [
                    '17',
                    '%E5%89%A7%201%2F%3F%23',
                    '%2520',
                    '%252F',
                    '50%25',
                    'fallback%20%2F',
                  ],
          );
          expect(
            episodes.map((episode) => episode.episode),
            raw ? [2, 3, 5, 6, 7] : [2, 3, 4, 5, 6, 7],
          );
          expect(episodes.first.name, 'Number');
          expect(episodes.last.name, 'Inherited');
        },
      );
    }

    test('MacCMS keeps line positions and numbers untitled episodes', () async {
      final sources = await interpreter.runDetail(
        _pipelineRule(detail: const [PipelineStep('maccmsApiEpisodes', {})]),
        host,
        jsonEncode({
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

    for (final preferHls in [false, true]) {
      test(
        'MacCMS appends stable source groups and filters before numbering: HLS=$preferHls',
        () async {
          final rule = _pipelineRule(
            detail: [
              const PipelineStep('template', {
                'value': '{"episodes":[{"id":"prior"}]}',
              }),
              const PipelineStep('jsonEpisodes', {
                'episodesPath': 'episodes',
                'sourceName': 'Prior',
              }),
              PipelineStep('template', {
                'value': jsonEncode({
                  'list': [
                    {
                      'vod_play_from':
                          r'MP4 A$$$Mixed$$$Filtered$$$HLS B$$$MP4 B',
                      'vod_play_url': [
                        r'One$https://cdn.test/1.mp4',
                        r'Invalid$token#First$https://cdn.test/2.mp4#Second$https://cdn.test/2.M3U8?sign=A%2FB',
                        r'No direct$token',
                        r'Next$https://cdn.test/3.m3u8',
                        r'Last$https://cdn.test/4.mp4',
                      ].join(r'$$$'),
                    },
                  ],
                }),
              }),
              PipelineStep('maccmsApiEpisodes', {
                'directOnly': true,
                'preferHls': preferHls,
              }),
            ],
          );
          final sources = await interpreter.runDetail(rule, host, '42');
          expect(
            sources.map((source) => source.sourceName),
            preferHls
                ? ['Prior', 'Mixed', 'HLS B', 'MP4 A', 'MP4 B']
                : ['Prior', 'MP4 A', 'Mixed', 'HLS B', 'MP4 B'],
          );
          final mixed = sources.singleWhere(
            (source) => source.sourceName == 'Mixed',
          );
          expect(mixed.episodes.map((episode) => episode.episode), [0, 1]);
          expect(mixed.episodes.map((episode) => episode.name), [
            'First',
            'Second',
          ]);
          expect(
            mixed.episodes.last.episodeId,
            'https://cdn.test/2.M3U8?sign=A%2FB',
          );
        },
      );
    }

    test(
      'JSON series transforms IDs and preserves string IDs and deduplication',
      () async {
        final rule = _pipelineRule(
          search: [
            PipelineStep('template', {
              'value': jsonEncode([
                {'id': 12, 'name': 'Numeric'},
                {'id': 12, 'name': 'Duplicate'},
                {'id': 'word', 'name': 'Text'},
                {'id': -1, 'name': 'Negative'},
                {'id': '', 'name': 'Empty'},
              ]),
            }),
            const PipelineStep('jsonSeries', {
              'idTransform': 'baseN',
              'idAlphabet': '0123456789',
              'idPrefix': 'p',
              'idSuffix': 's',
              'detailUrlTemplate': '/detail/{id}',
            }),
          ],
        );
        final series = await interpreter.runSearch(rule, host, '');
        expect(series.map((item) => item.seriesId), [
          'https://example.com/detail/p21s',
          'https://example.com/detail/pwords',
          'https://example.com/detail/p-1s',
        ]);
        expect(series.map((item) => item.name), [
          'Numeric',
          'Text',
          'Negative',
        ]);
      },
    );
  });

  group('HTML episode parsing', () {
    for (final xpath in [false, true]) {
      test(
        'reversing HTML keeps declared episode numbers and page-relative links (XPath=$xpath)',
        () async {
          const page = 'https://catalog.test/shows/one/detail';
          final sources = await const PipelineInterpreter().runDetail(
            _pipelineRule(
              detail: [
                const PipelineStep('follow', {}),
                PipelineStep('episodes', {
                  if (xpath) ...{
                    'roadsXPath': '//section',
                    'itemsXPath': './/a',
                  } else ...{
                    'listSelectors': 'section',
                    'tabSelectors': 'nav b',
                  },
                  'episodeNumberPattern': r'ep/(\d+)',
                  'reverseEpisodes': true,
                }),
              ],
            ),
            FakeHost({
              page:
                  '<nav><b>Empty</b><b></b><b>Main</b></nav>'
                  '<section></section><section><a href="ep/8">Eight</a></section>'
                  '<section><a href="ep/5">Five</a><a href="ep/2">Episode Two</a></section>',
            }),
            page,
          );
          if (!xpath) {
            expect(sources.map((s) => s.sourceName), ['播放源 2', 'Main']);
          }
          expect(sources.last.episodes.map((e) => e.episode), [1, 4]);
          expect(
            sources.last.episodes.first.episodeId,
            'https://catalog.test/shows/one/ep/2',
          );
          expect(sources.last.episodes.first.name, 'Episode Two');
        },
      );
    }

    test(
      'keeps sparse explicit indexes and removes only unusable or duplicate links',
      () {
        final doc = html.parse('''
        <nav><b>Main</b><b>Duplicate</b><b>Second</b></nav>
        <section>
          <a>No link</a><a href="#top">Top</a><a href="javascript:void(0)">JS</a>
          <a href=" /watch?ep=2 "> Two   words </a>
          <a href="/watch?ep=2">Duplicate</a>
          <a href="/watch?ep=5">Five</a>
        </section>
        <section><a href="/watch?ep=2">Two</a><a href="/watch?ep=5">Five</a></section>
        <section><a href="/other/sid/1/nid/5">Five</a></section>
      ''');
        final sources = HtmlParser.parseSources(
          doc,
          baseUrl: _baseUrl,
          listSelectors: ['.absent', 'section'],
          tabSelectors: ['nav b'],
          episodeNumberPattern: RegExp(r'(?:[?&]ep=|/nid/)(\d+)'),
        );
        expect(sources.map((source) => source.sourceName), ['Main', 'Second']);
        expect(sources.first.episodes.map((episode) => episode.episode), [
          1,
          4,
        ]);
        expect(sources.first.episodes.first.name, 'Two words');
        expect(sources.last.episodes.single.episode, 4);
      },
    );

    test('numbers in document order without guessing from URL columns', () {
      final sources = HtmlParser.parseSources(
        html.parse('''
        <section><a href="/play/show-3-2">Two</a><a href="/play/show-3-5">Five</a></section>
        <section><a href="/play/show_2_3">Two</a><a href="/play/show_5_3">Five</a></section>
        <section><a href="/play/show-2-3">A</a><a href="/play/show-5-6">B</a></section>
      '''),
        baseUrl: _baseUrl,
        listSelectors: ['section'],
        tabSelectors: [],
      );
      expect(sources.map((s) => s.episodes.map((e) => e.episode).toList()), [
        [0, 1],
        [0, 1],
        [0, 1],
      ]);
    });

    test('distinguishes missing selectors from invalid selectors', () {
      final doc = html.parse('<section><a href="/a">A</a></section>');
      expect(
        HtmlParser.parseSources(
          doc,
          baseUrl: _baseUrl,
          listSelectors: ['.missing'],
          tabSelectors: [],
        ),
        isEmpty,
      );
      expect(
        () => HtmlParser.parseSources(
          doc,
          baseUrl: _baseUrl,
          listSelectors: ['section'],
          tabSelectors: ['['],
        ),
        throwsFormatException,
      );
    });
  });

  group('torrent record parsing', () {
    test('torrent fields use the page URL and keep distinct Unicode titles', () {
      final rows = html.parse(
        '<ul>${_release('a', '[A] 별 [01]')}${_release('b', '[B] 달 [01]')}</ul>',
      );
      final parser = TorrentRecordParser(
        document: rows,
        baseUrl: _baseUrl,
        pageUrl: 'https://catalog.test/releases/list',
        params: _torrentParams({'sourceContainerSelector': 'section'}),
      );
      expect(parser.parseSeries().map((s) => (s.name, s.seriesId)), [
        ('별', 'https://catalog.test/releases/a'),
        ('달', 'https://catalog.test/releases/b'),
      ]);
      expect(parser.parseSources(), isEmpty);
    });
    test(
      'filters releases and preserves numbered selection and sparse indexes',
      () {
        final sources = TorrentRecordParser(
          document: html.parse(
            '<ul>${[_release('/low', '[A] Anime [02] 720'), _release('/high', '[A] Anime [02] 1080'), _release('/tie', '[A] Anime [02] 1080'), _release('/five', '[A] Anime [05] 720'), _release('/zero', '[A] Anime [00]'), _release('/fraction', '[A] Anime [02.5]'), _release('/batch', '[A] Anime [03] Batch'), _release('/other', '[A] Other [03]'), _release('/missing', '[A] Anime [Special]'), _release('', '[A] Anime [04]'), _release('/b-five', '[B] Anime [05]')].join()}</ul>',
          ),
          params: _torrentParams({
            'episodeIndexMode': 'number',
            'expectedAnimeNameQuery': 'keyword',
            'scoreRules': [
              {'pattern': '1080', 'score': 40},
            ],
            'episodeNameTemplate': '第{episode:raw}话{sizeSuffix:raw}',
          }),
          baseUrl: _baseUrl,
          pageUrl: '$_baseUrl/?keyword=Anime',
        ).parseSources();
        expect(sources.map((s) => s.sourceName), ['A', 'B']);
        expect(sources.first.episodes.map((e) => e.episode), [1, 4]);
        expect(sources.first.episodes.map((e) => e.episodeId), [
          '$_baseUrl/high',
          '$_baseUrl/five',
        ]);
        expect(sources.first.episodes.first.name, '第2话 [500 MB]');
        expect(sources.last.episodes.single.episode, 4);
      },
    );

    test('sequence sorting retains tie order and supports descending order', () {
      final content =
          '<ul>${[_release('/three', '[A] Anime [03]'), _release('/one', '[A] Anime [01]'), _release('/one-again', '[A] Anime [01]'), _release('/special', '[A] Anime [Special]')].join()}</ul>';
      for (final descending in [false, true]) {
        final episodes = TorrentRecordParser(
          document: html.parse(content),
          params: _torrentParams({'sortDescending': descending}),
          baseUrl: _baseUrl,
        ).parseSources().single.episodes;
        expect(
          episodes.map((e) => e.episodeId),
          (descending
                  ? ['/special', '/three', '/one-again', '/one']
                  : ['/one', '/one-again', '/three', '/special'])
              .map((id) => '$_baseUrl$id'),
        );
        expect(episodes.map((e) => e.episode), [0, 1, 2, 3]);
      }
    });

    test(
      'fractional numbers and descending tie selection keep their rule semantics',
      () {
        final content =
            '<ul>${[_release('/two', '[A] Anime [02]'), _release('/fraction', '[A] Anime [02.5]')].join()}</ul>';
        for (final descending in [false, true]) {
          final source = TorrentRecordParser(
            document: html.parse(content),
            params: _torrentParams({
              'episodeIndexMode': 'number',
              'allowFractionalEpisode': true,
              'sortDescending': descending,
            }),
            baseUrl: _baseUrl,
          ).parseSources().single;
          expect(source.episodes.single.episode, 1);
          expect(
            source.episodes.single.episodeId,
            '$_baseUrl/${descending ? 'fraction' : 'two'}',
          );
        }
      },
    );

    test(
      'container labels and declared resource alternatives retain exact-source magnets',
      () {
        final sources = TorrentRecordParser(
          document: html.parse('''<nav><b>Group A</b><b>Group B</b></nav>
          <section><ul><li><span>[A] Anime [02]</span>
            <input data-magnet="magnet:?xt=urn:btih:a">
            <a href="/a.torrent">torrent</a></li></ul></section>
          <section><ul><li><span>[B] Anime [05]</span>
            <a href="magnet:?xt=urn:btih:b&amp;xs=https%3A%2F%2Fexample.com%2Fb.torrent">magnet</a>
            <a href="/b.torrent">torrent</a></li></ul></section>'''),
          params: _torrentParams({
            'sourceContainerSelectors': ['.missing', 'section'],
            'sourceLabelSelector': 'nav b',
            'titleSelector': 'span',
            'idSelectors': [
              'input[data-magnet]',
              'a[href^="magnet:"]',
              r'a[href$=".torrent"]',
            ],
            'idAttrs': ['data-magnet', 'href'],
            'exactSourceSelector': r'a[href^="/"][href$=".torrent"]',
            'episodeIndexMode': 'number',
          }),
          baseUrl: _baseUrl,
        ).parseSources();
        expect(sources.map((s) => s.sourceName), ['Group A', 'Group B']);
        expect(sources.map((s) => s.episodes.single.episode), [1, 4]);
        for (final source in sources) {
          final uri = Uri.parse(source.episodes.single.episodeId);
          expect(uri.queryParametersAll['xs'], hasLength(1));
          expect(uri.queryParameters['xs'], startsWith('$_baseUrl/'));
        }
      },
    );

    test('source order follows the first accepted release', () {
      final sources = TorrentRecordParser(
        document: html.parse(
          '<ul>${[_release('/excluded', '[A] Anime [01] Batch'), _release('/b', '[B] Anime [01]'), _release('/a', '[A] Anime [02]')].join()}</ul>',
        ),
        params: _torrentParams(),
        baseUrl: _baseUrl,
      ).parseSources();
      expect(sources.map((source) => source.sourceName), ['B', 'A']);
    });

    test(
      'missing selectors are empty while invalid selectors and patterns fail',
      () {
        final content = '<ul>${_release('/one', '[A] Anime [01]')}</ul>';
        expect(
          TorrentRecordParser(
            document: html.parse(content),
            params: _torrentParams({'rowSelector': '.missing'}),
            baseUrl: _baseUrl,
          ).parseSeries(),
          isEmpty,
        );
        for (final params in [
          {
            'rowSelectors': ['[', 'li'],
          },
          {
            'titleSelectors': ['[', 'a'],
          },
          {
            'episodePatterns': ['['],
          },
          {
            'titleStripPatterns': ['['],
          },
        ]) {
          expect(
            () => TorrentRecordParser(
              document: html.parse(content),
              params: _torrentParams(params),
              baseUrl: _baseUrl,
            ).parseSeries().toList(),
            throwsFormatException,
          );
        }
        expect(
          () => TorrentRecordParser(
            document: html.parse(content),
            params: _torrentParams({
              'episodePatterns': [
                {'pattern': r'\[(\d+)\]', 'group': 2},
              ],
            }),
            baseUrl: _baseUrl,
          ).parseSeries().toList(),
          throwsRangeError,
        );
      },
    );
  });

  test('rule edits isolate mutable input and survive persistence', () {
    final config = CustomSourceConfig.fromJson({
      'id': 'shared',
      'name': 'Shared',
      'baseUrl': 'https://example.test',
      'directConnection': true,
      'pipeline': {
        'headers': {'Referer': 'https://example.test'},
        'search': [
          {'op': 'template', 'value': '{keyword}'},
        ],
        'detail': [],
        'play': [
          {
            'op': 'first',
            'branches': [
              [
                {'op': 'template', 'value': 'video.mp4'},
              ],
            ],
          },
        ],
      },
    });
    final changed = config.copyWith(enabled: false, updatedAt: DateTime(2026));
    final renamed = changed.copyWith(name: 'Renamed');
    expect(() => renamed.rule.play.clear(), throwsUnsupportedError);
    final replaced = config.rule.copyWith(
      play: const [PipelineStep('follow', {})],
    );
    expect(replaced.play.single.op, 'follow');
    expect(config.rule.play.single.branches.single.single.op, 'template');
    final restored = CustomSourceConfig.fromJson(
      jsonDecode(jsonEncode(renamed.toJson())) as Map<String, dynamic>,
    );
    expect(restored.rule.toJson(), renamed.rule.toJson());
    expect(restored.enabled, isFalse);
    expect(restored.updatedAt, DateTime(2026));
    expect(SourceAdapter(restored.rule).useSystemProxy, isFalse);
  });

  group('pipeline', () {
    const interp = PipelineInterpreter();

    test(
      'JSON paths do not guess envelopes and alternatives are explicit',
      () async {
        const payload =
            '{"list":[{"id":"wrong","name":"Wrong"}],'
            '"data":{"list":[{"id":"right","name":"Right"}]}}';
        for (final (path, expected) in [
          ('missing', <String>[]),
          ('missing|data.list', ['right']),
          ('list', ['wrong']),
        ]) {
          final results = await interp.runSearch(
            _pipelineRule(
              search: [
                const PipelineStep('template', {'value': payload}),
                PipelineStep('jsonSeries', {'listPath': path}),
              ],
            ),
            FakeHost({}),
            'query',
          );
          expect(results.map((series) => series.seriesId), expected);
        }
        final result = await interp.runSearch(
          _pipelineRule(
            search: const [
              PipelineStep('template', {'value': payload}),
              PipelineStep('json', {'path': 'missing'}),
              PipelineStep('jsonSeries', {}),
            ],
          ),
          FakeHost({}),
          'query',
        );
        expect(result, isEmpty);
      },
    );

    test(
      'new responses replace decoded data without losing prior results',
      () async {
        final results = await interp.runSearch(
          _pipelineRule(
            search: const [
              PipelineStep('template', {
                'value': '[{"id":"1","name":"First"}]',
              }),
              PipelineStep('jsonSeries', {}),
              PipelineStep('jsonSeries', {}),
              PipelineStep('template', {
                'value': '[{"id":"2","name":"Second"}]',
              }),
              PipelineStep('jsonSeries', {}),
            ],
          ),
          FakeHost({}),
          'query',
        );
        expect(results.map((series) => series.name), ['First', 'Second']);
      },
    );

    test('missing CSS selectors advance to the declared branch', () async {
      final results = await interp.runSearch(
        _pipelineRule(
          search: const [
            PipelineStep('template', {
              'value':
                  '<div class="module-items"><div class="module-item">'
                  '<a href="/detail/wrong" title="Wrong">Wrong</a></div></div>'
                  '<section><a href="/detail/right" title="Right">Right</a></section>',
            }),
            PipelineStep.first([
              [
                PipelineStep('searchList', {
                  'selectors': ['.missing'],
                  'detailPattern': '/detail/',
                }),
              ],
              [
                PipelineStep('searchList', {
                  'selectors': ['section'],
                }),
              ],
            ]),
          ],
        ),
        FakeHost({}),
        'query',
      );
      expect(results.map((series) => series.name), ['Right']);
    });

    test(
      'search verification identifies the current same-origin search page',
      () async {
        const form = '<button class="verify">Continue</button>';
        const search = '/search?q={keyword}';
        final host = FakeHost({
          '$_baseUrl/search?q=one': form,
          '$_baseUrl/search?q=two': '<main>No results</main>',
          'https://other.test/search?q=one': form,
        });
        SourceRule rule(String url) => _pipelineRule(
          search: [
            PipelineStep('fetch', {'url': url}),
            const PipelineStep('searchList', {
              'selectors': ['a.result'],
              'verificationSelector': '.verify',
            }),
          ],
        );
        await expectLater(
          interp.runSearch(rule(search), host, 'one'),
          throwsA(
            isA<SourceSearchVerificationRequired>().having(
              (error) => error.page.toString(),
              'page',
              '$_baseUrl/search?q=one',
            ),
          ),
        );
        expect(await interp.runSearch(rule(search), host, 'two'), isEmpty);
        expect(
          await interp.runSearch(
            rule('https://other.test$search'),
            host,
            'one',
          ),
          isEmpty,
        );
      },
    );

    test(
      'searchList filters the cleaned title of the selected CSS rows',
      () async {
        final rule = _pipelineRule(
          search: const [
            PipelineStep('fetch', {'url': '/list'}),
            PipelineStep('searchList', {
              'selectors': ['a.primary', 'a.secondary'],
              'nameFilter': r'^\[(.+?)\]',
              'keywordMatch': true,
            }),
          ],
        );
        final host = FakeHost({
          '$_baseUrl/list':
              '<a class="primary" href="/1">[One] Two</a>'
              '<a class="secondary" href="/2">[Two]</a>',
        });
        expect((await interp.runSearch(rule, host, 'ONE')).single.name, 'One');
        expect(await interp.runSearch(rule, host, 'Two'), isEmpty);
      },
    );

    test(
      'video URL decoding and nested query extraction are explicit',
      () async {
        const direct = 'https://media.test/list.m3u8?sign=A%2FB';
        for (final steps in <List<PipelineStep>>[
          [
            PipelineStep('template', {
              'value': base64.encode(utf8.encode(direct)),
            }),
            const PipelineStep('crypto', {'algo': 'base64', 'mode': 'decrypt'}),
          ],
          [
            PipelineStep('template', {'value': Uri.encodeComponent(direct)}),
            const PipelineStep('urlDecode', {}),
          ],
          [
            PipelineStep('template', {
              'value':
                  'https://player.test/embed?url=${Uri.encodeComponent(direct)}',
            }),
            const PipelineStep('query', {'name': 'url', 'input': '{url:raw}'}),
          ],
        ]) {
          final result = (await interp.runPlayMedia(
            _pipelineRule(play: [...steps, const PipelineStep('videoUrl', {})]),
            FakeHost({}),
            '/episode',
          )).url;
          expect(result, direct);
        }
      },
    );

    test('video URL extraction failure advances the declared branch', () async {
      final result = (await interp.runPlayMedia(
        _pipelineRule(
          play: const [
            PipelineStep('template', {'value': '<html>No media</html>'}),
            PipelineStep.first([
              [PipelineStep('videoUrl', {})],
              [
                PipelineStep('template', {'value': 'https://media.test/1.mp4'}),
              ],
            ]),
          ],
        ),
        FakeHost({}),
        '/episode',
      )).url;
      expect(result, 'https://media.test/1.mp4');
    });

    test(
      'videoUrl distinguishes a single endpoint from a list of links',
      () async {
        const opaque = 'https://media.test/stream?id=42';
        const playlist = 'https://media.test/index.m3u8?sig=A%2FB';
        final rule = _pipelineRule(
          play: const [
            PipelineStep.first([
              [PipelineStep('videoUrl', {})],
              [
                PipelineStep('template', {'value': '/fallback.mp4'}),
              ],
            ]),
          ],
        );
        for (final (text, expected) in [
          (opaque, opaque),
          ('https://media.test/first.mp4\n$playlist', playlist),
          ('$_baseUrl/player.html', '$_baseUrl/fallback.mp4'),
        ]) {
          expect(
            (await interp.runPlayMedia(rule, FakeHost({}), text)).url,
            expected,
          );
        }
      },
    );

    test(
      'torrent search groups releases with ordered fansubs and first cover',
      () async {
        final results = await interp.runSearch(
          _pipelineRule(
            search: const [
              PipelineStep('template', {
                'value':
                    '<ul>'
                    '<li><a href="/a">[A] Series - 01</a></li>'
                    '<li><a href="/b">[B] Series - 02</a><img src="/cover.jpg"></li>'
                    '<li><a href="/c">[A] Series - 03</a><img src="/later.jpg"></li>'
                    '<li><a href="/d">[C] Other - 01</a></li>'
                    '<li><a href="/e">[A] Series - 04 Trailer</a></li>'
                    '</ul>',
              }),
              PipelineStep('torrentRecords', {
                'rowSelector': 'li',
                'titleSelector': 'a',
                'idSelector': 'a',
                'imageSelector': 'img',
                'fansubPattern': r'^\[([^\]]+)\]',
                'animeNamePatterns': [r'\]\s*(.+?)\s+- \d+'],
                'episodePatterns': [r'- (\d+)'],
                'excludePatterns': ['Trailer'],
                'seriesIdTemplate': '/?q={animeName}',
                'descriptionTemplate': '{count:raw} releases {fansubs:raw}',
              }),
            ],
          ),
          FakeHost({}),
          'query',
        );
        expect(results.map((series) => series.name), ['Series', 'Other']);
        expect(results.first.seriesId, 'https://example.com/?q=Series');
        expect(results.first.description, '3 releases A, B');
        expect(results.first.image, 'https://example.com/cover.jpg');
        expect(results.last.description, '1 releases C');
      },
    );

    test('jsonSeries 搜索：fetch → jsonSeries 构建 Series 列表', () async {
      final host = FakeHost({
        'https://example.com/api?wd=%E5%AD%A4%E7%8B%AC':
            '{"list":[{"id":"42","name":"孤独摇滚","pic":"/p.jpg"}]}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [
          {'op': 'fetch', 'url': '/api?wd={keyword}'},
          {
            'op': 'jsonSeries',
            'listPath': 'list',
            'detailUrlTemplate': '/detail/{id}',
          },
        ],
        'detail': [],
        'play': [],
      });

      final results = await interp.runSearch(rule, host, '孤独');
      expect(results, hasLength(1));
      expect(results.first.name, '孤独摇滚');
      expect(results.first.seriesId, 'https://example.com/detail/42');
      expect(results.first.image, 'https://example.com/p.jpg');
    });

    test('play：follow → first 分支，regex 命中直链', () async {
      final host = FakeHost({
        'https://example.com/play/1':
            'var conf = {"u":"aHR0cHM6Ly9jZG4uZXhhbXBsZS5jb20vdi5tM3U4"};',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {'op': 'follow', 'url': '{episodeId:raw}'},
          {
            'op': 'first',
            'branches': [
              [
                {'op': 'regex', 'pattern': '"u":"([^"]+)"', 'group': 1},
                {'op': 'crypto', 'algo': 'base64', 'mode': 'decrypt'},
              ],
              [
                {'op': 'videoUrl'},
              ],
            ],
          },
        ],
      });

      final url = (await interp.runPlayMedia(rule, host, '/play/1')).url;
      expect(url, 'https://cdn.example.com/v.m3u8');
    });

    test('query + pick + rendered regex choose current episode id', () async {
      final host = FakeHost({
        'https://example.com/video/1600/play?source=1&episode=2':
            'openlistPath:null,sort:0,episodes:[{id:"episodea00000000000001",url:"protected",sort:0}]},'
            'openlistPath:null,sort:0,episodes:[{id:"episodeb00000000000001",url:"protected",sort:0},{id:"episodeb00000000000002",url:"protected",sort:2}]}',
        'https://example.com/api/resolve?episodeId=episodeb00000000000002':
            '{"data":{"url":"https://cdn.example.com/current.m3u8"}}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {
            'op': 'query',
            'name': 'source',
            'input': '{episodeId:raw}',
            'default': '0',
            'var': 'sourceIndex',
          },
          {
            'op': 'query',
            'name': 'episode',
            'input': '{episodeId:raw}',
            'default': '0',
            'var': 'episodeSort',
          },
          {'op': 'follow', 'url': '{episodeId:raw}'},
          {
            'op': 'regex',
            'pattern': r'episodes:\[([\s\S]*?)\]\}',
            'group': 1,
            'all': true,
          },
          {'op': 'pick', 'index': '{sourceIndex:raw}'},
          {
            'op': 'regex',
            'pattern':
                'id:"([a-z0-9]{20,})"[^{}]{0,180}url:"protected"[^{}]{0,80}sort[^0-9]{1,24}{episodeSort:raw}\\D',
            'group': 1,
          },
          {'op': 'fetch', 'url': '/api/resolve?episodeId={url}'},
          {'op': 'json', 'path': 'data.url'},
        ],
      });

      final currentUrl = (await interp.runPlayMedia(
        rule,
        host,
        '/video/1600/play?source=1&episode=2',
      )).url;
      expect(currentUrl, 'https://cdn.example.com/current.m3u8');
    });

    test('jsonEpisodes：从 JSON 构建播放线路', () async {
      final host = FakeHost({
        'https://example.com/detail/1':
            '{"playlist":[{"id":"a","name":"线路A","eps":[{"vid":"e1","t":"第1集","source_id":"ignored","index":99,"nullable":null},{"vid":"e2","t":"第2集"}]}]}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [
          {'op': 'follow'},
          {
            'op': 'jsonEpisodes',
            'sourcesPath': 'playlist',
            'episodesKey': 'eps',
            'episodeNameKey': 't',
            'sourceNameKey': 'name',
            'episodeIdTemplate':
                '/watch/{vid}?s={source_id}&line={source_index}&ep={index}&n={nullable}',
          },
        ],
        'play': [],
      });

      final sources = await interp.runDetail(rule, host, '/detail/1');
      expect(sources, hasLength(1));
      expect(sources.first.sourceName, '线路A');
      expect(sources.first.episodes, hasLength(2));
      expect(
        sources.first.episodes.first.episodeId,
        '/watch/e1?s=a&line=0&ep=1&n=',
      );
      expect(
        sources.first.episodes.last.episodeId,
        '/watch/e2?s=a&line=0&ep=2&n=',
      );
      expect(sources.first.episodes[1].name, '第2集');
    });

    test(
      'episodes can reverse a newest-first list and rebuild indexes',
      () async {
        final host = FakeHost(const {
          'https://example.com/detail':
              '<section><a href="/episode/3">第3集</a><a href="/episode/2">第2集</a><a href="/episode/1">第1集</a></section>',
        });
        final rule = SourceRule.fromJson({
          'format': kSourceRuleFormatV2,
          'id': 'reverse-episodes',
          'name': 'Reverse episodes',
          'baseUrl': 'https://example.com',
          'search': [],
          'detail': [
            {'op': 'follow'},
            {
              'op': 'episodes',
              'roadsXPath': '//section',
              'itemsXPath': './/a',
              'reverseEpisodes': true,
            },
          ],
          'play': [],
        });

        final sources = await interp.runDetail(rule, host, '/detail');
        expect(sources.single.episodes.map((episode) => episode.name), [
          '第1集',
          '第2集',
          '第3集',
        ]);
        expect(sources.single.episodes.map((episode) => episode.episode), [
          0,
          1,
          2,
        ]);
      },
    );

    test('jsonEpisodes：支持单线路扁平剧集数组', () async {
      final host = FakeHost({
        'https://example.com/api/video/76':
            '{"data":{"episodes":[{"episodeId":61864,"episodeLabel":"第0001集"},{"episodeId":61865,"episodeLabel":"第0002集"}]}}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [
          {'op': 'follow'},
          {
            'op': 'jsonEpisodes',
            'episodesPath': 'data.episodes',
            'episodeNameKey': 'episodeLabel',
            'episodeIdTemplate': '{episodeId:raw}',
            'sourceName': '青空次元',
          },
        ],
        'play': [],
      });

      final sources = await interp.runDetail(rule, host, '/api/video/76');
      expect(sources, hasLength(1));
      expect(sources.single.sourceName, '青空次元');
      expect(sources.single.episodes, hasLength(2));
      expect(sources.single.episodes.first.episodeId, '61864');
      expect(sources.single.episodes.last.name, '第0002集');
    });

    test(
      'jsonEpisodes filters unavailable episodes while keeping site order',
      () async {
        const rule = SourceRule(
          id: 'filtered',
          name: 'Filtered',
          baseUrl: _baseUrl,
          detail: [
            PipelineStep('follow', {}),
            PipelineStep('jsonEpisodes', {
              'episodesPath': '',
              'episodeWhere': {'status': 1},
            }),
          ],
        );
        final host = FakeHost({
          '$_baseUrl/list':
              '[{"id":"a","status":1},{"id":"b","status":0},{"id":"c"},{"id":"d","status":"1"}]',
        });
        final result = await interp.runDetail(rule, host, '/list');
        expect(result.single.episodes.map((episode) => episode.episodeId), [
          'a',
          'd',
        ]);
      },
    );

    test('baseN 短码与已发布的剧集 ID 兼容', () async {
      const alphabet =
          'CSqxIWYbLFQjsvy9RZdDu0HPait4MTU7NVenrwABXf2GK8EJOhklmp56cg13oz';
      for (final (mode, input, expected) in [
        ('encode', '33930', 'RlLCCS'),
        ('decode', 'RlLCCS', '33930'),
      ]) {
        final media = await interp.runPlayMedia(
          _rule([
            {
              'op': 'baseN',
              'mode': mode,
              'alphabet': alphabet,
              'suffix': 'CCS',
            },
          ]),
          FakeHost({}),
          input,
        );
        expect(media.url, '$_baseUrl/$expected');
      }
    });

    test('jsonSeries：支持 baseN id 转换生成短码详情页', () async {
      const alphabet =
          'CSqxIWYbLFQjsvy9RZdDu0HPait4MTU7NVenrwABXf2GK8EJOhklmp56cg13oz';
      final host = FakeHost({
        'https://example.com/api?wd=x': '{"list":[{"id":"33930","name":"A"}]}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [
          {'op': 'fetch', 'url': '/api?wd={keyword}'},
          {
            'op': 'jsonSeries',
            'listPath': 'list',
            'idTransform': 'baseN',
            'idAlphabet': alphabet,
            'idSuffix': 'CCS',
            'detailUrlTemplate': '/bangumi/{id}.html',
          },
        ],
        'detail': [],
        'play': [],
      });

      final results = await interp.runSearch(rule, host, 'x');
      expect(
        results.single.seriesId,
        'https://example.com/bangumi/RlLCCS.html',
      );
    });

    test('ecPlayer：解密 ConFig.url 为直链', () async {
      const direct = 'https://cdn.example.com/video/index.m3u8';
      const uid = 'GFIZ0b';
      const key = '2890${uid}tB959C';
      const iv = '2F131BE91247866E';
      final cipher = encrypt.Encrypter(
        encrypt.AES(
          encrypt.Key.fromUtf8(key),
          mode: encrypt.AESMode.cbc,
          padding: 'PKCS7',
        ),
      ).encrypt(direct, iv: encrypt.IV.fromUtf8(iv)).base64;
      final encoded = jsonEncode({
        'config': {'uid': uid},
        'url': cipher,
      });
      final host = FakeHost({
        'https://example.com/player':
            'let ConFig = $encoded,box = \$("#player");',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {'op': 'follow'},
          {'op': 'ecPlayer'},
        ],
      });

      final url = (await interp.runPlayMedia(rule, host, '/player')).url;
      expect(url, direct);
    });

    test('AkiAnime reads the top-level player source after vod_data', () async {
      final rule = CustomSourceConfig.fromJson(
        jsonDecode(File('assets/rules/akianime.json').readAsStringSync()),
      ).rule;
      const episode = 'https://www.akianime.com/bgmplay/test-2-1.html';
      const config = 'https://www.akianime.com/static/js/playerconfig.js';
      const frame = 'https://player.example/mui/?url=episode%2BA%26B';
      const api = 'https://player.example/mui/api_config.php';
      const media = 'https://cdn.example/film.mp4';
      final bootstrap = jsonEncode({
        'encrypt': 0,
        'vod_data': {'vod_name': 'Film', 'from': 'other'},
        'url': 'episode+A&B',
        'from': 'YDY',
      });
      final host = FakeHost({
        episode: '<script>var player_aaaa=$bootstrap;</script>',
        config:
            'var players={"YDY":{"parse":"https://player.example/mui/?url="}};',
        frame: '''
          <script>
          var config = {
            "url":"canonical+A&B", "time":"123", "key":"sample",
          }
          player(config);
          </script>
        ''',
        api: jsonEncode({'url': media}),
      });

      expect((await interp.runPlayMedia(rule, host, episode)).url, media);
      expect(host.requests.map((request) => request.url), [
        episode,
        config,
        frame,
        api,
      ]);
      expect(host.requests.last.body, {
        'url': 'canonical+A&B',
        'time': '123',
        'key': 'sample',
      });
    });

    test(
      'Xifan requests playback for the source selected on the episode page',
      () async {
        final rule = SourceRule.fromJson(
          jsonDecode(File('assets/rules/xifanacg.json').readAsStringSync())
              as Map<String, dynamic>,
        );
        const page =
            'https://next.xifanacg.com/anime/3252/play/47463?source=xfxf1';
        const endpoint =
            'https://api.xifanacg.com/functions/v1/issue-web-playback';
        const media = 'https://cdn.example/episode.mp4';
        final host = FakeHost({
          page:
              r'<script>self.__next_f.push([1,"{\"initialSourceId\":4}"])</script>',
          endpoint: jsonEncode({'url': media}),
        });
        expect((await interp.runPlayMedia(rule, host, page)).url, media);
        expect(host.requests.map((request) => request.url), [page, endpoint]);
        expect(jsonDecode(host.requests.last.body as String), {
          'action': 'fallback',
          'episode_id': 47463,
          'source_id': 4,
        });

        final missingSource = FakeHost({page: '<html></html>'});
        expect(
          (await interp.runPlayMedia(rule, missingSource, page)).url,
          isEmpty,
        );
        expect(missingSource.requests.map((request) => request.url), [page]);
      },
    );

    test(
      'TvTFun retains each official watch path and accepts earlier episode IDs',
      () async {
        final rule = SourceRule.fromJson(
          jsonDecode(File('assets/rules/tvtfun.json').readAsStringSync()),
        );
        final base = rule.baseUrl;
        final host = _WebviewHost(
          (_, _, _, _) => fail('expected video sniff'),
          responses: {
            '$base/api/client/anime/548156': jsonEncode({
              'data': {
                'seasons': [
                  {
                    'episodes': [
                      {'id': 'episodeA', 'watchPath': '/watch/548156/1'},
                      {'id': 'episodeB', 'watchPath': '/watch/548156/2'},
                    ],
                  },
                ],
              },
            }),
          },
        );
        final catalog = await interp.runDetail(
          rule,
          host,
          '$base/anime/548156',
        );
        final episodes = catalog.single.episodes;
        expect(episodes, hasLength(2));
        for (final (index, episode) in episodes.indexed) {
          final result = await interp.runPlayMedia(
            rule,
            host,
            episode.episodeId,
          );
          expect(result.url, '$base/watch/548156/${index + 1}');
        }
        expect(host.requests.map((r) => r.url), [
          '$base/api/client/anime/548156',
          '$base/api/client/anime/episodes/episodeA/playback',
          '$base/api/client/anime/episodes/episodeB/playback',
        ]);
        const direct = 'https://cdn.example/ep.mp4';
        for (final token in ['episodeB', episodes.last.episodeId]) {
          final api = FakeHost({
            '$base/api/client/anime/episodes/episodeB/playback':
                '{"data":{"items":[{"id":"line1"}]}}',
            '$base/api/site-auth/playback-resolve':
                '{"data":{"playback":{"url":"$direct"}}}',
          });
          expect((await interp.runPlayMedia(rule, api, token)).url, direct);
          expect(api.requests.last.body, {
            'episodeId': 'episodeB',
            'sourceId': 'line1',
          });
        }
        final untrusted = _WebviewHost(
          (_, _, _, _) => fail('unexpected render'),
        );
        expect(
          (await interp.runPlayMedia(
            rule,
            untrusted,
            '//other.example/watch/1/2#id',
          )).url,
          isEmpty,
        );
        expect(untrusted.requests, isEmpty);
        expect(untrusted.videoTimeout, isNull);
      },
    );

    test('7sefun ndx resolves MP4 inputs through its selected player', () async {
      final rule = SourceRule.fromJson(
        jsonDecode(File('assets/rules/7sefun.json').readAsStringSync())
            as Map<String, dynamic>,
      );
      const page = 'https://www.7sefun.top/vodplay/32644-2-1.html';
      const input = 'https://origin.example/01.mp4';
      const media = 'https://cdn.example/01.mp4';
      const parser =
          'https://www.7sefun.top/addons/dp/player/art.php'
          '?key=0&from=ndx&id=32644&uid=0&url=$input&jump=';
      final host = FakeHost({
        page:
            '<script>var player_aaaa={"from":"ndx","url":"$input","encrypt":0};</script>',
        parser: '<script>const config={"url":"$media"};</script>',
      });
      expect((await interp.runPlayMedia(rule, host, page)).url, media);
      expect(host.requests.map((r) => r.url), [page, parser]);
    });

    test(
      'MuteFun reads titles and detail links from search result cards',
      () async {
        final rule = SourceRule.fromJson(
          jsonDecode(File('assets/rules/2kdm.json').readAsStringSync())
              as Map<String, dynamic>,
        );
        const search = 'https://www.mutedm.com/search?q=%E8%91%AC%E9%80%81';
        const cover =
            'https://bgmimg.anibt.net/r/400/pic/cover/l/13/c5/400602_ZI8Y9.jpg';
        final host = FakeHost({
          search:
              '''
          <section class="content-section search-results-section">
            <aside><a href="/ad">Ads_game</a></aside>
            <a class="video-card" href="https://www.mutedm.com/video/2989">
              <span class="poster-status">10集全</span>
              <span class="video-card-title">葬送的芙莉莲 第二季</span>
            </a>
            <a class="video-card" href="https://www.mutedm.com/video/2383">
              <span class="poster-wrap"><img class="poster-image" src="$cover">
                <span class="poster-status">28集全</span></span>
              <span class="video-card-title">葬送的芙莉莲</span>
            </a>
          </section>
          <a class="video-card" href="/video/3158"><span class="video-card-title">推荐</span></a>
        ''',
        });
        final results = await interp.runSearch(rule, host, '葬送');
        expect(host.requests.map((r) => r.url), [search]);
        expect(results.map((s) => (s.name, s.seriesId)), [
          ('葬送的芙莉莲 第二季', 'https://www.mutedm.com/video/2989'),
          ('葬送的芙莉莲', 'https://www.mutedm.com/video/2383'),
        ]);
        expect(results.last.image, cover);
      },
    );

    test(
      'MuteFun resolves the selected source using the player config',
      () async {
        final rule = SourceRule.fromJson(
          jsonDecode(File('assets/rules/2kdm.json').readAsStringSync())
              as Map<String, dynamic>,
        );
        const page = 'https://www.mutedm.com/video/3158/play/2/1';
        const api =
            'https://www.mutedm.com/api/playback/resolve'
            '?player_from=m2&url=https%3A%2F%2Fmedia.example%2F02.mp4%3Fa%3D1%26b%3D2';
        const media = 'https://cdn.example/02.mp4';
        final host = FakeHost({
          page: r'''<script>window.MXPRO_DPLAYER_CONFIG = {
          source: "https:\/\/media.example\/02.mp4?a=1\u0026b=2",
          playerFrom: "m2", nextEpisodeUrl: "/video/3158/play/2/2"
        };</script>''',
          api: jsonEncode({
            'data': {'url': media},
          }),
        });
        expect((await interp.runPlayMedia(rule, host, page)).url, media);
        expect(host.requests.map((r) => r.url), [page, api]);
      },
    );

    test(
      'Girigiri reads the info object independently of JSON field order',
      () async {
        for (final id in ['girigirilove', 'girigirilove_beta']) {
          final rule = SourceRule.fromJson(
            jsonDecode(File('assets/rules/$id.json').readAsStringSync())
                as Map<String, dynamic>,
          );
          const api =
              'https://m3u8.girigirilove.com/api.php/Vod/get_detail'
              '?vod_id=25524&user_id=';
          final host = FakeHost({
            api: jsonEncode({
              'info': {'vod_play_url': r'01$https://cdn.example/01.mp4'},
              'code': 200,
            }),
          });
          final groups = await interp.runDetail(
            rule,
            host,
            '${rule.baseUrl}/detail/25524',
          );
          expect(
            groups.single.episodes.single.episodeId,
            'https://cdn.example/01.mp4',
          );
        }
      },
    );

    test(
      'bundled lm6 rule preserves encoded player IDs and decodes the token',
      () async {
        final rule = SourceRule.fromJson(
          jsonDecode(File('assets/rules/lm6.json').readAsStringSync())
              as Map<String, dynamic>,
        );
        const episode = 'https://m.lm6.net/play/6046_1_166.html';
        const vid = 'fixture+id/=';
        const token =
            '4uOkSoteAreu7396bZhOlGA5l2mo/qz2aI8uvnAkIxamBqw7CSlI5NIilxd9EzgT';
        const player =
            'https://yun.92cj.com/yunbox/?type=ecvod&vid=fixture%2Bid%2F%3D'
            '&referer=https%3A%2F%2Fm.lm6.net%2Fplay%2F6046_1_166.html';
        const api = 'https://yun.92cj.com/yunbox/ecvod.php';
        const direct =
            'https://cdn.example.com/video/tos/episode?signature=abc%2B';
        final host = FakeHost({
          episode:
              '<script>var player_aaaa = '
              '{"encrypt":0,"vod_data":{"vod_name":"仙逆"},'
              '"url":"$vid&t=ecvod","from":"ykbox"};</script>',
          player:
              '''
          var vid = "$vid";
          var t = "1794832750";
          var token = "$token";
          var act = "0";
          var play = "1";
          \$.post("ecvod.php", {});
        ''',
          api: jsonEncode({'code': 200, 'ext': 'mp4', 'url': direct}),
        });

        expect((await interp.runPlayMedia(rule, host, episode)).url, direct);
        expect(host.requests.map((r) => r.url), [episode, player, api]);
        final request = host.requests.last;
        expect(request.method, 'POST');
        expect(request.contentType, 'form');
        expect(request.body, {
          'vid': vid,
          't': '1794832750',
          'token': '0123456789abcdef0123456789abcdef',
          'act': '0',
          'play': '1',
        });
      },
    );

    test('crypto aes-cbc decrypts a payload with a prefixed IV', () async {
      const key = '0123456789abcdef';
      const plain = 'https://cdn.example.com/episode.mp4';
      final iv = encrypt.IV.fromUtf8('abcdef0123456789');
      final cipher = encrypt.Encrypter(
        encrypt.AES(encrypt.Key.fromUtf8(key), mode: encrypt.AESMode.cbc),
      ).encrypt(plain, iv: iv);
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'play': [
          {'op': 'crypto', 'algo': 'aes-cbc', 'key': key, 'ivPrefix': true},
        ],
      });
      final host = FakeHost(const {});
      final input = base64.encode([...iv.bytes, ...cipher.bytes]);
      expect((await interp.runPlayMedia(rule, host, input)).url, plain);
      expect(
        (await interp.runPlayMedia(rule, host, base64.encode(iv.bytes))).url,
        isEmpty,
      );
    });

    test('crypto aes-gcm：base64 密钥 + 随机 IV 加密后可解密回明文', () async {
      final host = FakeHost(const {});
      // 16 字节密钥 "0123456789abcdef" 的 base64。
      const keyB64 = 'MDEyMzQ1Njc4OWFiY2RlZg==';
      const plain = 'https://cdn.example.com/secure/v.m3u8';
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {
            'op': 'crypto',
            'algo': 'aes-gcm',
            'mode': 'encrypt',
            'key': keyB64,
            'keyEncoding': 'base64',
            'ivRandom': 12,
            'ivVar': 'iv',
          },
          {'op': 'setVar', 'name': 'ct', 'value': '{url:raw}'},
          {
            'op': 'crypto',
            'algo': 'aes-gcm',
            'mode': 'decrypt',
            'key': keyB64,
            'keyEncoding': 'base64',
            'iv': '{iv:raw}',
            'ivEncoding': 'base64',
            'input': '{ct:raw}',
            'inputEncoding': 'base64',
          },
        ],
      });
      final out = (await interp.runPlayMedia(rule, host, plain)).url;
      expect(out, plain);
    });

    test(
      'maccmsVerify supports verify_check timestamp xor challenge',
      () async {
        final host = VerifyCheckHost();
        final rule = SourceRule.fromJson({
          'format': kSourceRuleFormatV2,
          'id': 's',
          'name': 'S',
          'baseUrl': 'https://example.com',
          'search': [
            {'op': 'fetch', 'url': '/search/{keyword}'},
            {'op': 'maccmsVerify'},
            {
              'op': 'searchList',
              'selectors': ['li'],
              'detailPattern': '/detail/',
            },
          ],
          'detail': [],
          'play': [],
        });

        final result = await interp.runSearch(rule, host, 'x');
        expect(result.single.name, 'verified');
        expect(host.pageFetches, 2);
        expect(host.verifyMethod, 'POST');
        expect(host.verifyContentType, 'form');

        final body = host.verifyBody as Map;
        final encrypted = base64.decode(body['i'] as String);
        const key = [0x4e, 0x3f, 0xa9, 0xc2];
        final timestamp = utf8.decode(
          List<int>.generate(
            encrypted.length,
            (index) => encrypted[index] ^ key[index % key.length],
          ),
        );
        final millis = int.parse(timestamp);
        expect(
          (DateTime.now().millisecondsSinceEpoch - millis).abs(),
          lessThan(10000),
        );
      },
    );

    test('ALTCHA challenge falls back to ready WebView JSON', () async {
      final host = _WebviewHost(
        expectAsync4((url, isReady, timeout, settleDelay) {
          expect(url, 'https://example.com/suggest');
          expect(
            isReady!('<html><altcha-widget></altcha-widget></html>'),
            isFalse,
          );
          const html =
              '<html><body>{"list":[{"id":30,"name":"鬼灭之刃"}]}</body></html>';
          expect(isReady(html), isTrue);
          return html;
        }),
        responses: const {
          'https://example.com/blocked':
              '<html><altcha-widget></altcha-widget><script src="/aegis_altcha_object/altcha.min.js"></script></html>',
        },
      );
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 'altcha',
        'name': 'ALTCHA',
        'baseUrl': 'https://example.com',
        'search': [
          {
            'op': 'first',
            'branches': [
              [
                {'op': 'fetch', 'url': '/blocked'},
                {'op': 'maccmsVerify'},
              ],
              [
                {
                  'op': 'sniff',
                  'goal': 'html',
                  'url': '/suggest',
                  'readyContains': ['"list"'],
                  'rejectContains': ['altcha-widget', 'aegis_altcha'],
                  'timeoutMs': 30000,
                  'settleMs': 0,
                },
                {'op': 'select', 'css': 'body', 'attr': 'text'},
                {
                  'op': 'jsonSeries',
                  'listPath': 'list',
                  'detailUrlTemplate': '/bangumi/{id}.html',
                },
              ],
            ],
          },
        ],
        'detail': const [],
        'play': const [],
        'useWebview': true,
      });

      final results = await interp.runSearch(rule, host, '鬼灭');

      expect(results, hasLength(1));
      expect(results.single.name, '鬼灭之刃');
      expect(results.single.seriesId, 'https://example.com/bangumi/30.html');
    });

    test('jsonSeries 解析数组列路径并按规则指定大小写匹配', () async {
      final host = FakeHost({
        'https://example.com/catalog': jsonEncode([
          [1, 'Sample Show', '/cover.jpg'],
          [2, 'sample sequel'],
          [3, 'Other'],
          [null, 'Sample without ID'],
          [4],
          null,
          [1, 'Sample duplicate'],
        ]),
      });
      SourceRule catalogRule(bool caseSensitive) => _pipelineRule(
        search: [
          const PipelineStep('fetch', {'url': '/catalog'}),
          PipelineStep('jsonSeries', {
            'idKey': '[0]',
            'nameKey': '[1]',
            'imageKey': '[2]',
            'keywordMatch': true,
            'caseSensitive': caseSensitive,
          }),
        ],
      );
      final exact = await interp.runSearch(catalogRule(true), host, 'Sample');
      expect(exact.map((s) => s.seriesId), ['1']);
      expect(exact.single.image, 'https://example.com/cover.jpg');
      final folded = await interp.runSearch(catalogRule(false), host, 'SAMPLE');
      expect(folded.map((s) => s.seriesId), ['1', '2']);
      final longer = await interp.runSearch(
        catalogRule(true),
        host,
        'Sample Show Season 2',
      );
      expect(longer.single.seriesId, '1');
    });

    for (final maxPages in [1, 32]) {
      test('分页 select 去重、限制页数并阻止循环：$maxPages', () async {
        final host = FakeHost({
          'https://example.com/catalog/42':
              '<i data-token="new"></i><i data-token="shared"></i>'
              '<a class="next" href="pages/2#top">Next</a>',
          'https://example.com/catalog/pages/2':
              '<i data-token="shared"></i><i data-token="old"></i>'
              '<a class="next" href="../42#again">Next</a>',
        });
        final rule = _pipelineRule(
          detail: [
            const PipelineStep('fetch', {'url': '/catalog/{seriesId}'}),
            PipelineStep('select', {
              'css': 'i[data-token]',
              'attr': 'data-token',
              'all': true,
              'unique': true,
              'nextSelector': 'a.next',
              'maxPages': maxPages,
            }),
            const PipelineStep('jsonEpisodes', {
              'episodesPath': '',
              'episodeIdTemplate': '{id:raw}',
              'sourceName': 'Catalog',
              'reverse': true,
              'episodeNameTemplate': '第{index}集',
            }),
          ],
        );
        expect(RuleValidator.validate(rule).isValid, isTrue);
        final source = (await interp.runDetail(rule, host, '42')).single;
        expect(source.sourceName, 'Catalog');
        expect(
          source.episodes.map((e) => e.episodeId),
          maxPages == 1 ? ['shared', 'new'] : ['old', 'shared', 'new'],
        );
        expect(
          source.episodes.map((e) => e.episode),
          List.generate(source.episodes.length, (i) => i),
        );
        expect(source.episodes.first.name, '第1集');
        expect(host.requests.length, maxPages == 1 ? 1 : 2);
      });
    }

    test('分页 select 不凭空追加页面，缺失、空页和非 HTTP 链接均停止', () async {
      for (final link in [
        '',
        '<a href="/empty">Next</a>',
        '<a href="javascript:next()">Next</a>',
      ]) {
        final host = FakeHost({'https://example.com/start': '<b>one</b>$link'});
        final rule = _pipelineRule(
          detail: const [
            PipelineStep('fetch', {'url': '/start'}),
            PipelineStep('select', {
              'css': 'b',
              'all': true,
              'nextSelector': 'a',
            }),
            PipelineStep('jsonEpisodes', {'episodesPath': ''}),
          ],
        );
        final source = (await interp.runDetail(rule, host, 'unused')).single;
        expect(source.episodes.single.episodeId, 'one');
        expect(host.requests.length, link.contains('/empty') ? 2 : 1);
      }
    });

    test('urlDecode 区分组件编码和表单编码，并对坏转义回退', () async {
      for (final form in [false, true]) {
        final rule = _rule([
          {'op': 'urlDecode', 'form': form},
          {'op': 'setVar', 'name': 'decoded', 'value': '{url:raw}'},
          {'op': 'template', 'value': 'https://example.com/{decoded}'},
        ]);
        expect(
          (await interp.runPlayMedia(rule, FakeHost({}), 'a+b%2Bc')).url,
          form
              ? 'https://example.com/a%20b%2Bc'
              : 'https://example.com/a%2Bb%2Bc',
        );
      }
      final fallback = _rule([
        {
          'op': 'first',
          'branches': [
            [
              {'op': 'urlDecode'},
            ],
            [
              {'op': 'template', 'value': 'https://example.com/fallback.mp4'},
            ],
          ],
        },
      ]);
      expect(
        (await interp.runPlayMedia(fallback, FakeHost({}), '%broken')).url,
        'https://example.com/fallback.mp4',
      );
    });

    test('通用表单播放管线保留令牌、相对 URL 和媒体 Cookie 声明', () async {
      final host = FakeHost({
        'https://example.com/api': '{"s":[{"src":"media/video.mp4"}]}',
      });
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 'form-api',
        'name': 'Form API',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {'op': 'urlDecode'},
          {'op': 'setVar', 'name': 'token', 'value': '{url:raw}'},
          {
            'op': 'fetch',
            'url': '/api',
            'method': 'POST',
            'contentType': 'form',
            'body': {'d': '{token:raw}'},
          },
          {'op': 'json', 'path': 's[0].src'},
          {
            'op': 'setMediaHeaders',
            'headers': {'Referer': 'https://example.com/'},
            'cookieNames': ['e'],
            'cookiePrefixes': ['cf_'],
          },
        ],
      });

      const token = '{"id":42,"key":"a+b%/=& 字"}';
      final result = await interp.runPlayMedia(
        rule,
        host,
        Uri.encodeComponent(token),
      );
      expect(host.requests.single.method, 'POST');
      expect(host.requests.single.contentType, 'form');
      expect(host.requests.single.body, {'d': token});
      expect(result.url, 'https://example.com/media/video.mp4');
      expect(result.mediaHeaders['Referer'], 'https://example.com/');
      expect(result.cookieNames, ['e']);
      expect(result.cookiePrefixes, ['cf_']);
    });

    test('嵌套 first 只统计最终采用分支实际执行的 sink', () async {
      final host = FakeHost(const {});
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 's',
        'name': 'S',
        'baseUrl': 'https://example.com',
        'search': [],
        'detail': [],
        'play': [
          {
            'op': 'first',
            'branches': [
              [
                {
                  'op': 'first',
                  'branches': [
                    [
                      {'op': 'template', 'value': '{"missing":[]}'},
                      {'op': 'jsonSeries', 'listPath': 'list'},
                    ],
                    [
                      {
                        'op': 'template',
                        'value': 'https://cdn.example.com/nested.mp4',
                      },
                    ],
                  ],
                },
              ],
              [
                {
                  'op': 'template',
                  'value': 'https://cdn.example.com/wrong.mp4',
                },
              ],
            ],
          },
        ],
      });

      expect(
        (await interp.runPlayMedia(rule, host, '/unused')).url,
        'https://cdn.example.com/nested.mp4',
      );
    });

    test('外层分支回退还原内层写入的变量、页面地址和播放元数据', () async {
      final rule = _pipelineRule(
        play: const [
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
        ],
      );
      final media = await interp.runPlayMedia(
        rule,
        FakeHost({}),
        '/shows/watch',
      );
      expect(media.url, 'https://example.com/shows/original');
      expect(media.mediaHeaders, isEmpty);
      expect(media.cookieNames, isEmpty);
      expect(media.cookiePrefixes, isEmpty);
    });

    test('setMediaHeaders 保留未声明 Cookie 选择器，空列表显式清除', () async {
      final host = FakeHost({});
      final steps = <Map<String, dynamic>>[
        {'op': 'template', 'value': 'https://example.com/video.mp4'},
        {
          'op': 'setMediaHeaders',
          'cookieNames': ['token'],
          'cookiePrefixes': ['session_'],
        },
        {
          'op': 'setMediaHeaders',
          'headers': {'X-Media': 'yes'},
        },
      ];
      final preserved = await interp.runPlayMedia(_rule(steps), host, '');
      expect(preserved.cookieNames, ['token']);
      expect(preserved.cookiePrefixes, ['session_']);
      steps.add({'op': 'setMediaHeaders', 'cookieNames': []});
      final cleared = await interp.runPlayMedia(_rule(steps), host, '');
      expect(cleared.cookieNames, isEmpty);
      expect(cleared.cookiePrefixes, ['session_']);
      expect(cleared.mediaHeaders['X-Media'], 'yes');
      final next = await interp.runPlayMedia(_rule([]), host, '/next.mp4');
      expect(next.url, '$_baseUrl/next.mp4');
      expect(next.mediaHeaders, isEmpty);
      expect(next.cookiePrefixes, isEmpty);
    });

    test('PipelineStep 支持配方中已构造的嵌套步骤', () async {
      final host = FakeHost({
        'https://example.com/watch':
            'var player_aaaa={"url":"https://cdn.example.com/v.m3u8","encrypt":0};',
      });
      final rule = Recipes.expand(
        SourceRule.fromJson({
          'format': kSourceRuleFormatV2,
          'id': 's',
          'name': 'S',
          'baseUrl': 'https://example.com',
          'recipes': ['player_aaaa'],
          'search': [],
          'detail': [],
          'play': [],
        }),
      );

      final roundTrip = SourceRule.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(rule.toJson())) as Map),
      );
      expect(
        (await interp.runPlayMedia(roundTrip, host, '/watch')).url,
        'https://cdn.example.com/v.m3u8',
      );
    });

    test('校验器捕获非法正则、退役 op 与非法 baseN', () {
      final rule = SourceRule.fromJson({
        'format': kSourceRuleFormatV2,
        'id': 'x',
        'name': 'X',
        'baseUrl': 'https://x.com',
        'search': [
          {'op': 'regex', 'pattern': '('},
          {'op': 'bogusOp'},
        ],
        'detail': [],
        'play': [
          {'op': 'baseN', 'alphabet': 'x'},
        ],
      });
      final v = RuleValidator.validate(rule);
      expect(v.isValid, isFalse);
      expect(v.errors.any((e) => e.contains('正则')), isTrue);
      expect(v.errors.any((e) => e.contains('未知 op')), isTrue);
      expect(v.errors.any((e) => e.contains('alphabet')), isTrue);

      expect(
        RuleValidator.validate(
          _rule([
            {'op': 'replace', 'pattern': r'\/', 'replacement': '/'},
            {'op': 'playerDecrypt', 'salt': 'site-salt'},
            {
              'op': 'sniff',
              'goal': 'html',
              'readyRegex': r'player_aaaa|<video',
              'rejectContains': ['DokiDoki CDN'],
            },
          ]),
        ).errors,
        isEmpty,
      );
    });
  });

  group('player operations', () {
    const interpreter = PipelineInterpreter();

    test('replace normalizes escaped parser URL', () async {
      final result = (await interpreter.runPlayMedia(
        _rule([
          {'op': 'template', 'value': r'https:\/\/player.example.com\/parse'},
          {'op': 'replace', 'pattern': r'\/', 'replacement': '/'},
        ]),
        FakeHost(const {}),
        '/unused',
      )).url;

      expect(result, 'https://player.example.com/parse');
    });

    test('playerDecrypt decrypts dynamic meta-id AES-CBC URL', () async {
      const charsetId = '2031';
      const viewportId = 'ABCD';
      const salt = 'test-salt';
      const direct = 'https://cdn.example.com/video.mp4';
      const secret = 'BDAC';
      final hash = md5.convert(utf8.encode('$secret$salt')).toString();
      final cipher = encrypt.Encrypter(
        encrypt.AES(
          encrypt.Key.fromUtf8(hash.substring(16)),
          mode: encrypt.AESMode.cbc,
          padding: 'PKCS7',
        ),
      ).encrypt(direct, iv: encrypt.IV.fromUtf8(hash.substring(0, 16))).base64;
      final html =
          '<meta charset="UTF-8" id="now_$charsetId">'
          '<meta name="viewport" id="now_$viewportId">'
          '<script>var config = {"url":"$cipher"};</script>';
      final host = FakeHost({'https://example.com/player': html});

      for (final decryptStep in <Map<String, dynamic>>[
        {'op': 'playerDecrypt', 'salt': salt},
        {
          'op': 'playerDecrypt',
          'salt': salt,
          'viewportSelector': 'meta[name="viewport"]',
          'charsetSelector': 'meta[charset]',
        },
      ]) {
        final result = (await interpreter.runPlayMedia(
          _rule([
            {'op': 'follow'},
            decryptStep,
          ]),
          host,
          '/player',
        )).url;
        expect(result, direct);
      }

      final unquotedHost = FakeHost({
        'https://example.com/player':
            '<meta charset=UTF-8 id=now_$charsetId>'
            '<meta name=viewport id=now_$viewportId>'
            '<script>var config = {"url":"$cipher"};</script>',
      });
      final unquotedResult = (await interpreter.runPlayMedia(
        _rule([
          {'op': 'follow'},
          {'op': 'playerDecrypt', 'salt': salt},
        ]),
        unquotedHost,
        '/player',
      )).url;
      expect(unquotedResult, direct);
    });

    test('sniff html forwards rule readiness and timing', () async {
      final host = _WebviewHost(
        expectAsync4((url, isReady, timeout, settleDelay) {
          expect(
            isReady!(
              '<title>DokiDoki CDN</title><script>var player_aaaa={};</script>',
            ),
            isFalse,
          );
          const html =
              '<script>var player_aaaa={};</script>https://cdn.example.com/ready.mp4';
          expect(isReady(html), isTrue);
          expect(timeout, const Duration(seconds: 35));
          expect(settleDelay, const Duration(seconds: 6));
          return html;
        }),
      );
      final result = (await interpreter.runPlayMedia(
        _rule([
          {'op': 'template', 'value': 'https://example.com/rendered'},
          {
            'op': 'sniff',
            'goal': 'html',
            'readyRegex': 'player_aaaa',
            'readyIgnoreCase': true,
            'rejectContains': ['DokiDoki CDN'],
            'timeoutMs': 35000,
            'settleMs': 6000,
          },
          {'op': 'videoUrl'},
        ]),
        host,
        '/unused',
      )).url;

      expect(result, 'https://cdn.example.com/ready.mp4');
    });
  });
  group('fallback and cancellation', () {
    const interpreter = PipelineInterpreter();
    test('first detects a changed parent list when fetch resumes', () async {
      final steps = <PipelineStep>[
        const PipelineStep.first([
          [
            PipelineStep('fetch', {'url': '/media'}),
          ],
        ]),
      ];
      final host = FakeHost({'$_baseUrl/media': '/one.mp4'});
      final play = interpreter.runPlayMedia(
        _pipelineRule(play: steps),
        host,
        '',
      );
      expect(host.requests.single.url, '$_baseUrl/media');
      steps.clear();
      await expectLater(play, throwsA(isA<ConcurrentModificationError>()));
    });

    test(
      'first follow resolves a relative episode ID once and select reads HTML',
      () async {
        final host = FakeHost({
          '$_baseUrl/shows/one': '<main><a href="two">Next</a></main>',
        });
        final media = await interpreter.runPlayMedia(
          _pipelineRule(
            play: const [
              PipelineStep('follow', {}),
              PipelineStep('select', {
                'css': 'main',
                'attr': 'html',
                'all': true,
              }),
              PipelineStep('pick', {'index': 0}),
              PipelineStep('select', {'css': 'a', 'attr': 'href'}),
            ],
          ),
          host,
          'shows/one',
        );
        expect(host.requests.single.url, '$_baseUrl/shows/one');
        expect(media.url, '$_baseUrl/shows/two');
      },
    );

    test(
      'video sniff receives its declared deadline and stop selector',
      () async {
        final host = _WebviewHost((_, _, _, _) => fail('expected video sniff'));
        final media = await interpreter.runPlayMedia(
          _pipelineRule(
            play: const [
              PipelineStep('sniff', {
                'timeoutMs': 45000,
                'stopWhenVisible': 'button.waiting',
              }),
            ],
          ),
          host,
          'nested/v.mp4',
        );
        expect(host.videoTimeout, const Duration(seconds: 45));
        expect(host.stopSelector, 'button.waiting');
        expect(media.url, '$_baseUrl/nested/v.mp4');
      },
    );

    test(
      'a link extracted from an entry URL resolves beside the entry',
      () async {
        final media = await interpreter.runPlayMedia(
          _rule([
            {'op': 'query', 'name': 'src'},
          ]),
          FakeHost({}),
          'shows/watch?src=clip.mp4',
        );
        expect(media.url, '$_baseUrl/shows/clip.mp4');
      },
    );
    test('rendered pages own their relative links', () async {
      final host = _WebviewHost((url, _, _, _) {
        expect(url, 'https://catalog.test/results/list');
        return '<a href="detail/1">One</a>';
      }, responses: {'https://catalog.test/results/start': 'list'});
      final results = await interpreter.runSearch(
        _pipelineRule(
          search: const [
            PipelineStep('fetch', {
              'url': 'https://catalog.test/results/start',
            }),
            PipelineStep('sniff', {'goal': 'html'}),
            PipelineStep('searchList', {'selectors': 'a'}),
          ],
        ),
        host,
        'one',
      );
      expect(results.single.seriesId, 'https://catalog.test/results/detail/1');
    });

    test('pick preserves a JSON row for the next step', () async {
      final media = await interpreter.runPlayMedia(
        _pipelineRule(
          play: const [
            PipelineStep('json', {}),
            PipelineStep('pick', {'index': 1}),
            PipelineStep('json', {'path': 'url'}),
          ],
        ),
        FakeHost({}),
        '[null,{"url":"https://media.test/v.mp4"}]',
      );
      expect(media.url, 'https://media.test/v.mp4');
    });

    test(
      'an already collected series still satisfies first and suggest',
      () async {
        final host = FakeHost({
          '$_baseUrl/index.php/ajax/suggest?mid=1&wd=One&limit=20':
              '{"list":[{"id":1,"meta":{"name":"One"}}]}',
        });
        final series = await interpreter.runSearch(
          _pipelineRule(
            search: const [
              PipelineStep('template', {'value': '[{"id":1,"name":"One"}]'}),
              PipelineStep('jsonSeries', {}),
              PipelineStep.first([
                [
                  PipelineStep('maccmsSuggest', {'nameKey': 'meta.name'}),
                ],
                [
                  PipelineStep('fetch', {'url': '/fallback'}),
                ],
              ]),
            ],
          ),
          host,
          'One',
        );
        expect(series.single.name, 'One');
        expect(host.requests, hasLength(1));
      },
    );
    test(
      'regex and replace preserve quantifiers alongside raw variables',
      () async {
        final source = _pipelineRule(
          play: const [
            PipelineStep('template', {'value': 'episode-2026'}),
            PipelineStep('replace', {
              'pattern': r'\d{4}',
              'replacement': '1234',
              'regex': true,
            }),
            PipelineStep('regex', {
              'pattern': r'{episodeId:raw}-(\d{4})',
              'group': 1,
            }),
          ],
        );
        expect(RuleValidator.validate(source).isValid, isTrue);
        expect(
          (await interpreter.runPlayMedia(source, FakeHost({}), 'episode')).url,
          'https://example.com/1234',
        );
        expect(
          PipelineInterpreter.renderTemplate(
            r'\d{2,4} {episodeId:raw}',
            (_) => 'episode',
          ),
          r'\d{2,4} episode',
        );
      },
    );
    test('WebView readiness preserves exact numeric quantifiers', () async {
      await interpreter.runPlayMedia(
        _pipelineRule(
          play: const [
            PipelineStep('sniff', {
              'goal': 'html',
              'url': '/page',
              'readyRegex': r'^{episodeId:raw}-\d{4}$',
            }),
          ],
        ),
        _WebviewHost(
          expectAsync4((url, isReady, timeout, settleDelay) {
            expect(settleDelay, Duration.zero);
            expect(isReady!('episode-2026'), isTrue);
            expect(isReady('episode-2'), isFalse);
            return 'episode-2026';
          }),
        ),
        'episode',
      );
    });

    test('MacCMS 第一页只有无效条目时改用备用接口', () async {
      final host = FakeHost({
        'https://example.com/index.php/ajax/suggest?mid=1&wd=naruto&limit=20':
            '{"list":[{"id":"1","name":"zzzz"},{"name":"naruto"},{"id":"1","name":""}]}',
        'https://example.com/ajax/suggest?mid=1&wd=naruto&limit=20':
            '{"list":[{"id":"2","name":"naruto"}]}',
      });
      final results = await interpreter.runSearch(
        _pipelineRule(search: const [PipelineStep('maccmsSuggest', {})]),
        host,
        'naruto',
      );
      expect(results.single.seriesId, '2');
    });
    test('MacCMS valid first result does not request fallback', () async {
      final host = FakeHost({
        'https://example.com/index.php/ajax/suggest?mid=1&wd=naruto&limit=20':
            '{"list":[{"id":"2","name":"naruto"}]}',
      });
      expect(
        await interpreter.runSearch(
          _pipelineRule(search: const [PipelineStep('maccmsSuggest', {})]),
          host,
          'naruto',
        ),
        hasLength(1),
      );
      expect(host.requests, hasLength(1));
    });
    test('invalid episode ids do not suppress detail fallback', () async {
      final host = FakeHost({
        'https://example.com/bad':
            '{"episodes":[{"name":"missing"},{"id":null},{"id":"  "}]}',
        'https://example.com/good':
            '{"episodes":[{"id":"valid","name":"episode"}]}',
      });
      final result = await interpreter.runDetail(
        _pipelineRule(
          detail: const [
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
        ),
        host,
        '/series',
      );
      expect(result.single.episodes.single.episodeId, 'valid');
      expect(host.requests, hasLength(2));
    });
    test('cancelled delay never enters following fetch or fallback', () async {
      final host = FakeHost({});
      final operation = SourceOperation();
      addTearDown(operation.close);
      late Future<List<Series>> pipeline;
      final work = operation.run(
        () => pipeline = interpreter.runSearch(
          _pipelineRule(
            search: const [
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
          ),
          host,
          'query',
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
}
