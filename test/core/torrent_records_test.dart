import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:test/test.dart';

import '../support/fake_pipeline_host.dart';

const _base = 'https://catalog.test';
const _releases = '''
  <ul>
    <li><a href="low">[A] 星 [02] 720p</a></li>
    <li><a href="high">[A] 星 [02] 1080p</a></li>
    <li><a href="five">[B] 星 [05]</a></li>
    <li><a href="batch">[A] 星 [03] Batch</a></li>
    <li><a href="moon">[A] 月 [01]</a></li>
  </ul>
''';
const _fields = {
  'rowSelector': 'li',
  'titleSelector': 'a',
  'idSelector': 'a',
  'animeNamePatterns': [r'\]\s*(.+?)\s*\['],
  'episodePatterns': [r'\[(\d+)\]'],
  'fansubPattern': r'^\[([^\]]+)\]',
  'excludePatterns': ['Batch'],
};

void main() {
  const rule = SourceRule(
    id: 'torrent',
    name: 'Torrent',
    baseUrl: _base,
    search: [
      PipelineStep('fetch', {'url': '/releases/list'}),
      PipelineStep('torrentRecords', {
        ..._fields,
        'seriesIdTemplate': '/releases/list?q={animeName}',
        'descriptionTemplate': '{count:raw} releases',
      }),
    ],
    detail: [
      PipelineStep('follow', {}),
      PipelineStep('torrentRecords', {
        ..._fields,
        'mode': 'episodes',
        'episodeIndexMode': 'number',
        'expectedAnimeNameQuery': 'q',
        'scoreRules': [
          {'pattern': '1080p', 'score': 1},
        ],
      }),
    ],
  );
  const engine = PipelineInterpreter();

  test('同名容器各自选集，表格文字节点不计入列号', () async {
    const html =
        '<h3>A</h3><h3>A</h3>'
        '<table><tr><td>忽略</td> <td><a href="one">星 [02]</a></td></tr></table>'
        '<table><tr><td>忽略</td> <td><a href="two">月 [02]</a></td></tr></table>';
    final sources = await engine.runDetail(
      rule.copyWith(
        detail: const [
          PipelineStep('template', {'value': html}),
          PipelineStep('torrentRecords', {
            'mode': 'episodes',
            'sourceContainerSelector': 'table',
            'sourceLabelSelector': 'h3',
            'rowSelector': 'tr',
            'titleSelector': 'td:nth-child(2)',
            'idSelector': 'a',
            'episodePatterns': [r'\[(\d+)\]'],
            'episodeIndexMode': 'number',
          }),
        ],
      ),
      FakeHost(),
      '/list/',
    );
    expect(
      sources.map(
        (s) => (
          s.sourceName,
          s.episodes.single.episode,
          s.episodes.single.episodeId,
        ),
      ),
      [('A', 1, '$_base/list/one'), ('A', 1, '$_base/list/two')],
    );
  });

  test('普通模板和种子查询模板各自保留空格和加号的编码约定', () async {
    const title = 'A B+C';
    expect(
      renderRuleTemplate(
        '{title}/{title:raw}/{missing}',
        (key) => key == 'title' ? title : null,
      ),
      'A%20B%2BC/A B+C/',
    );
    final host = FakeHost({
      '$_base/releases/list': '<li><a href="video">[A] $title [01]</a></li>',
    });
    final result = await engine.runSearch(rule, host, '');
    expect(result.single.seriesId, '$_base/releases/list?q=A+B%2BC');
  });

  test('种子搜索按作品合并发布记录，过滤合集', () async {
    final host = FakeHost({'$_base/releases/list': _releases});
    final series = await engine.runSearch(rule, host, '');
    expect(series.map((s) => (s.name, s.description)), [
      ('星', '3 releases'),
      ('月', '1 releases'),
    ]);
    expect(series.first.seriesId, '$_base/releases/list?q=%E6%98%9F');
  });

  test('种子详情只返回所选作品，按字幕组保留集号和优先版本', () async {
    const page = '$_base/releases/list?q=%E6%98%9F';
    final sources = await engine.runDetail(
      rule,
      FakeHost({page: _releases}),
      page,
    );
    expect(sources.map((s) => s.sourceName), ['A', 'B']);
    expect(
      sources
          .map((s) => s.episodes.single)
          .map((e) => (e.episode, e.episodeId)),
      [(1, '$_base/releases/high'), (4, '$_base/releases/five')],
    );
  });
}
