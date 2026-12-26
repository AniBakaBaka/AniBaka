import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/instance.dart';
import 'package:baka/models/playback_episode.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_search_result.dart';

class _Catalog extends SourceCatalog {
  _Catalog() : super(Instances.sp);

  @override
  Iterable<({String key, String label})> get searchSources => const [
    (key: 'empty', label: '空源'),
    (key: 'a', label: '甲'),
    (key: 'b', label: '乙'),
  ];
}

class _Sources extends SourceAdapterService {
  _Sources() : super(_Catalog());

  final pending = Completer<void>();
  bool delaySecondLine = false;
  int loads = 0;

  @override
  Future<void> init() async {}

  @override
  Future<List<SourceSearchResult>> search(
    String sourceKey,
    String query, {
    bool enhanceWithBgm = true,
  }) async => [
    if (sourceKey != 'empty')
      SourceSearchResult(
        Series('42', query),
        source: sourceKey,
        displayName: sourceKey,
      ),
  ];

  @override
  Future<PlaybackRequest> buildPlaybackRequest(
    SourceSearchResult item, {
    Map<String, dynamic> metadata = const {},
  }) async {
    loads++;
    return PlaybackRequest(
      source: item.source,
      sourceNames: const ['主线', '备用'],
      episodes: const [
        PlaybackEpisode(title: '第2集', lines: ['2a', '2b']),
        PlaybackEpisode(title: '第1集', lines: ['1a', '1b']),
      ],
    );
  }

  @override
  Future<PlaybackMedia> resolveLineMedia(String source, String token) async {
    if (delaySecondLine && token == '1b') await pending.future;
    if (token == '2a') throw StateError('offline');
    return (
      url: 'https://media.test/$token.mp4',
      httpHeaders: {'source': source},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Sources sources;
  late VideoSourceSearchController search;
  const seed = {'title': '测试番剧'};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    sources = _Sources();
    addTearDown(sources.catalog.dispose);
    addTearDown(sources.dispose);
    search = VideoSourceSearchController(repository: sources, seedData: seed)
      ..targetEpisodeNumber = 1;
    addTearDown(search.dispose);
  });

  test('自动匹配时优先线路失败，仍可使用另一条线路的媒体和请求头', () async {
    PlaybackRequest? selected;
    final automatic = VideoSourceSearchController(
      repository: sources,
      seedData: seed,
      autoMatchMode: true,
      onMatchFound: (request) => selected = request,
    )..targetEpisodeNumber = 2;
    addTearDown(automatic.dispose);
    await automatic.startSearch();
    expect(selected?.prefetched?.episodeId, '2b');
    expect(selected?.cachedMediaAt(0, 2)?.httpHeaders, {
      'source': selected?.source,
    });
  });

  test('切集后丢弃延迟的手选结果，当前集首条线路失败时自动回退', () async {
    await search.startSearch();
    search.updateSwitchRoutes();
    await pumpEventQueue();
    sources.delaySecondLine = true;
    final pick = search.selectManually(
      search.switchRoutes.single.primary,
      closed: Completer<void>().future,
      lineIndex: 2,
      accept: (_) => fail('旧集的手选结果不应生效'),
    );
    await pumpEventQueue();
    final maySwitch = search.maySwitchAutomatically;
    search.targetEpisodeNumber = 2;
    search.updateSwitchRoutes(episodeIndex: 1);
    sources.pending.complete();
    await pick;
    expect(await maySwitch, isTrue);
    search.updateSwitchRoutes(episodeIndex: 1);
    await pumpEventQueue();
    expect(
      search.switchRoutes.single.primary.data?.prefetched?.episodeId,
      '2b',
    );
    expect(sources.loads, 2);
  });
}
