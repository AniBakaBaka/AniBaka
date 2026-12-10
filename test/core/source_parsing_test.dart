import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/html_parser.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:test/test.dart';

import '../support/fake_pipeline_host.dart';

const _baseUrl = 'https://example.com/detail/show';

PipelineRun _page(String html) =>
    PipelineRun(FakeHost(), _baseUrl, 'keyword', '')..value = html;

void main() {
  test('XPath fields use the selected attribute, including missing values', () {
    final series = searchList(
      const PipelineStep('searchList', {
        'listXPath': '//section',
        'linkXPath': './/a/@data-detail',
        'nameXPath': './/img/@alt',
      }),
      _page(
        '<section><a href="wrong" data-detail="2"><img alt="Moon"></a></section>'
        '<section><a href="missing"><img alt="Other"></a></section>',
      ),
    ).single;
    expect(series.seriesId, 'https://example.com/detail/2');
    expect(series.name, 'Moon');
  });

  test('declared episode numbers preserve sparse slots in CSS and XPath', () {
    final document = _page('''
      <section>
        <a href="/play?ep=2">Two</a><a href="/play?ep=5">Five</a>
        <a href="/play?ep=0">Zero</a><a href="/extras">Extras</a>
      </section>
    ''');
    for (final useXPath in [false, true]) {
      final sources = htmlEpisodes(
        PipelineStep('episodes', {
          'listSelectors': useXPath ? [] : ['section'],
          'roadsXPath': useXPath ? '//section' : null,
          'itemsXPath': './/a',
          'episodeNumberPattern': r'[?&]ep=(\d+)',
        }),
        document,
      );
      expect(sources.single.episodes.map((e) => e.episode), [1, 4]);
      expect(sources.single.episodes.map((e) => e.name), ['Two', 'Five']);
    }
  });

  test('线路按分集地址和顺序去重，倒序后再为分集编号', () {
    final page = _page('''
      <section><a href="a">First</a><a href="b"></a><a href="a">Later</a></section>
      <section><a href="a">Other title</a><a href="b">Other title</a></section>
      <section><a href="b">B</a><a href="a">A</a></section>
    ''');
    final sources = htmlEpisodes(
      const PipelineStep('episodes', {
        'listSelectors': 'section',
        'reverseEpisodes': true,
        'reverse': true,
      }),
      page,
    ).toList();
    expect(sources.map((source) => source.sourceName), ['播放源 3', '播放源 1']);
    expect(sources.first.episodes.map((episode) => episode.name), ['A', 'B']);
    expect(
      sources.last.episodes.map((episode) => (episode.episode, episode.name)),
      [(0, 'Episode 1'), (1, 'First')],
    );
  });

  test(
    'media classification distinguishes playlists, segments and page parameters',
    () {
      const root = 'https://media.test';
      for (final (path, kind) in [
        ('/hls/series/part.ts', VideoUrlKind.video),
        ('/player.html?next=/index.m3u8', VideoUrlKind.nonMedia),
        ('/player.html?next=https://i.xhscdn.com/a.mp4', VideoUrlKind.nonMedia),
        ('/player.html#x-amz-signature=other', VideoUrlKind.nonMedia),
        ('/video.mp4?cover=/poster.jpg', VideoUrlKind.video),
        ('/file?sign=token%3A1800000000', VideoUrlKind.video),
        ('/episode.php?mode=playlist', VideoUrlKind.playlist),
        ('/index/listres/video.webp', VideoUrlKind.playlist),
        ('/unknown?id=123', VideoUrlKind.unknown),
        ('/img/poster.mp4?mime=image', VideoUrlKind.nonMedia),
      ]) {
        expect(VideoUrlExtractor.classify('$root$path'), kind, reason: path);
        expect(
          VideoUrlExtractor.isHlsUrl('$root$path'),
          kind == VideoUrlKind.playlist,
        );
      }
      expect(
        VideoUrlExtractor.normalizeResolvedUrl('"BLOB:file.mp4"', root),
        isEmpty,
      );
    },
  );

  test('normalization preserves endpoints, signed queries and path bytes', () {
    for (final url in [
      'https://media.test/api?url=https%3A%2F%2Fother.test%2F1.m3u8&sign=A%2FB',
      'https://media.test/api?path=episodes%2F1.m3u8&verify=1800000000-abcd',
      'https://media.test/file.mp4?file=https%3A%2F%2Fother.test%2F2.mp4',
      'https://media.test/file.mp4?sign=A%2FB;',
      'https://media.test/file.mp4?sign=A%252FB',
    ]) {
      expect(VideoUrlExtractor.normalizeResolvedUrl(url, _baseUrl), url);
    }
    expect(
      VideoUrlExtractor.normalizeResolvedUrl('../media/a%252Fb.mp4', _baseUrl),
      'https://example.com/media/a%252Fb.mp4',
    );
    expect(VideoUrlExtractor.toAbsolute('http://[', _baseUrl), isEmpty);
    expect(VideoUrlExtractor.toAbsolute('/file.mp4', 'http://['), isEmpty);
  });
}
