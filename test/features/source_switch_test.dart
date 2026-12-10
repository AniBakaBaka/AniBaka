import 'dart:async';
import 'package:baka/instance.dart';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/widgets/anime_detail/video_source_search_sheet.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SourceSearchResult result([String id = 'one', String source = 'test']) =>
    SourceSearchResult(
      Series(id, 'Example'),
      source: source,
      displayName: source,
    );

PlaybackRequest playbackCatalog(
  List<List<String>> lines, {
  String source = 'test',
}) => PlaybackRequest(
  source: source,
  episodes: [
    for (final values in lines)
      PlaybackEpisode(title: 'Episode', lines: values),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repository repository;
  late _Catalog sourceCatalog;

  VideoSourceSearchController createController({
    bool autoMatch = false,
    void Function(PlaybackRequest)? onMatch,
    VoidCallback? onMatchFailed,
  }) => VideoSourceSearchController(
    repository: repository,
    title: 'Example',
    autoMatchMode: autoMatch,
    onMatchFound: onMatch,
    onMatchFailed: onMatchFailed,
  );
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    sourceCatalog = _Catalog();
    repository = _Repository(sourceCatalog);
    addTearDown(sourceCatalog.dispose);
    addTearDown(repository.dispose);
  });

  test('concurrent probes share one request and immutable catalog', () async {
    repository.data = playbackCatalog([
      ['direct'],
    ]);
    final controller = createController();
    addTearDown(controller.dispose);
    final item = result();
    final a = controller.ensureCandidatePlayable(
      item,
      episodeIndex: 0,
      preferredLine: 1,
    );
    final b = controller.ensureCandidatePlayable(
      item,
      episodeIndex: 0,
      preferredLine: 1,
    );
    expect(a, same(b));
    final probe = await a;
    expect(probe, same(await b));
    expect(probe.isInstantPlayable, isTrue);
    expect(repository.loads, 1);
    expect(repository.calls, ['direct']);
    expect(probe.data!.episodes, same(repository.data.episodes));
    expect(repository.data.prefetched, isNull);
    expect(repository.data.lineIndex, isNull);
    expect(
      await controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      ),
      same(probe),
    );
  });

  test(
    'missing episode and empty lines cannot fall back to episode zero',
    () async {
      repository.data = PlaybackRequest(
        source: 'test',
        episodes: const [
          PlaybackEpisode(title: 'EP9', lines: []),
          PlaybackEpisode(title: 'EP7', lines: ['valid']),
        ],
      );
      final controller = createController();
      addTearDown(controller.dispose);
      final missing = await controller.ensureCandidatePlayable(
        result(),
        episodeIndex: 20,
        preferredLine: 1,
      );
      final empty = await controller.ensureCandidatePlayable(
        result(),
        episodeIndex: 0,
        preferredLine: 1,
      );
      expect(missing.isReady, isFalse);
      expect(empty.isReady, isFalse);
      expect(repository.calls, isEmpty);
      controller.targetEpisodeNumber = 7;
      final reordered = await controller.ensureCandidatePlayable(
        result(),
        episodeIndex: 0,
        preferredLine: 1,
      );
      expect(reordered.data?.episodeIndex, 1);
      expect(reordered.data?.prefetched?.episodeId, 'valid');
      controller.targetEpisodeNumber = 8;
      final absent = await controller.ensureCandidatePlayable(
        result(),
        episodeIndex: 1,
        preferredLine: 1,
      );
      expect(absent.isReady, isFalse);
    },
  );

  test(
    'changing episode cancels stale probes and reuses the catalog',
    () async {
      repository.data = playbackCatalog([
        ['slow'],
        ['fast'],
      ]);
      final controller = createController();
      repository.pending['slow'] = Completer<String>();
      addTearDown(controller.dispose);
      final item = result();
      final old = controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      );
      final cancelled = expectLater(
        old,
        throwsA(isA<RequestCancelledException>()),
      );
      await repository.started.future;
      final next = await controller.ensureCandidatePlayable(
        item,
        episodeIndex: 1,
        preferredLine: 1,
      );
      await cancelled;
      expect(next.data!.episodeIndex, 1);
      expect(repository.loads, 1);
      repository.pending['slow']!.complete('https://fixture.test/late.mp4');
      await Future<void>.delayed(Duration.zero);
      expect(next.data!.prefetched!.episodeId, 'fast');
    },
  );

  testWidgets('fast failures cannot cancel a slower playable source', (
    tester,
  ) async {
    final sources = AdapterRegistry.builtinSources.take(3).toList();
    sourceCatalog.sources = sources;
    final lateSearch = Completer<List<SourceSearchResult>>();
    repository.searcher = (source, _) async {
      if (source == sources.first.key) throw StateError('offline');
      if (source == sources.last.key) return lateSearch.future;
      return [result('dead', source)];
    };
    repository.catalogFor = (item) => playbackCatalog([
      [item.id],
    ]);
    final matches = <PlaybackRequest>[];
    var failures = 0;
    final controller = createController(
      autoMatch: true,
      onMatch: matches.add,
      onMatchFailed: () => failures++,
    );
    repository
      ..fail.add('dead')
      ..pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    addTearDown(() => MatchMemoryService.remove(title: 'Example'));

    final search = controller.startSearch();
    await tester.pump();
    expect(repository.calls, ['dead']);
    await tester.pump(const Duration(seconds: 20));
    expect(failures, 0);
    lateSearch.complete([result('slow', sources.last.key)]);
    await tester.pump();
    expect(repository.calls, ['dead', 'slow']);
    await tester.pump(const Duration(seconds: 20));
    expect(controller.isSearching, isTrue);
    repository.pending['slow']!.complete('https://fixture.test/slow.mp4');
    await search;
    expect(matches.single.prefetched!.episodeId, 'slow');
    expect(failures, 0);
  });

  test('automatic fallback never switches to a low-confidence work', () async {
    repository.searcher = (source, _) async => [
      SourceSearchResult(
        Series('wrong', 'Example Unrelated Story'),
        source: source,
        displayName: source,
      ),
    ];
    final controller = createController();
    addTearDown(controller.dispose);
    await controller.startSearch();

    expect(controller.results, hasLength(1));
    expect(
      await controller
          .remainingPlaybackRoutes(playbackCatalog([]), {})
          .toList(),
      isEmpty,
    );
    expect(repository.loads, 0);
  });

  for (final outcome in ['confirmed', 'dismissed', 'failed']) {
    testWidgets('a ready fallback respects a $outcome manual pick', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      final search = createController();
      addTearDown(search.dispose);
      repository.searcher = (source, _) async => [
        result('a', source),
        result('b', source),
      ];
      repository.catalogFor = (item) => playbackCatalog([
        [item.id],
      ], source: item.source);
      repository.pending['a'] = Completer<String>();
      repository.pending['b'] = Completer<String>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );

      final played = <String>[];
      final fallback = search
          .remainingPlaybackRoutes(playbackCatalog([]), {})
          .first
          .then((route) async {
            if (await search.maySwitchAutomatically) played.add(route.$2!.id);
          });
      await tester.idle();
      expect(repository.calls, ['a']);
      final sheet = VideoSourceSearchSheet.show(
        navigator.currentContext!,
        searchController: search,
        seedData: const {'title': 'Example'},
      );
      await tester.pumpAndSettle();
      expect(await search.maySwitchAutomatically, isTrue);
      final picked = search.switchRoutes.singleWhere(
        (g) => g.primary.item.id == 'b',
      );
      final row = find.byKey(ValueKey(picked.key));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pump();
      expect(find.text('切换中'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      repository.pending['a']!.complete('https://fixture.test/a.mp4');
      await tester.idle();
      expect(played, isEmpty);
      expect(repository.operations.last.isCancelled, isFalse);
      if (outcome == 'dismissed') navigator.currentState!.pop();
      repository.pending['b']!.complete(
        outcome == 'failed' ? '' : 'https://fixture.test/b.mp4',
      );
      await tester.pumpAndSettle();
      await fallback;
      expect(played, outcome == 'confirmed' ? isEmpty : ['a']);
      if (outcome == 'failed') {
        expect(find.byType(VideoSourceSearchSheet), findsOneWidget);
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
      }
      expect(
        (await sheet)?.prefetched?.episodeId,
        outcome == 'confirmed' ? 'b' : null,
      );
      expect(repository.calls, ['a', 'b']);
      expect(repository.loads, 2);
    });
  }

  test(
    'recovery exhausts earlier lines and other entries on the same source',
    () async {
      final source = AdapterRegistry.builtinSources.first.key;
      repository.searcher = (_, _) async => [
        result('old', source),
        result('next', source),
      ];
      repository.catalogFor = (_) => PlaybackRequest(
        source: source,
        episodes: const [
          PlaybackEpisode(title: 'EP8', lines: ['wrong-episode']),
          PlaybackEpisode(title: 'EP7', lines: ['next-fast', 'next-backup']),
        ],
      );
      final controller = createController()..targetEpisodeNumber = 7;
      addTearDown(controller.dispose);
      final current = PlaybackRequest(
        episodes: const [
          PlaybackEpisode(
            title: 'EP7',
            lines: ['earlier', '', 'dead', 'earlier'],
          ),
        ],
        source: source,
        lineIndex: 3,
        metadata: {'seriesId': 'old'},
      );
      final tried = {(source, 'dead')};
      final routes = controller.remainingPlaybackRoutes(current, tried);
      final tokens = <String>[];
      await for (final (route, _) in routes) {
        final episode = route.episodes[route.episodeIndex!];
        expect(episode.title, 'EP7');
        tokens.add(episode.lineAt(route.lineIndex!)!);
        if (tokens.length == 1) expect(repository.loads, 0);
      }
      expect(tokens, ['earlier', 'next-fast', 'next-backup']);
      expect(repository.loads, 1);
    },
  );

  test(
    'resolved remote direct links merge across sources while loopback proxies stay separate',
    () async {
      final pair = AdapterRegistry.builtinSources.take(2).toList();
      sourceCatalog.sources = pair;
      repository.searcher = (source, _) async => [result('ep-$source', source)];
      repository.catalogFor = (item) => PlaybackRequest(
        source: item.source,
        episodes: [
          PlaybackEpisode(
            title: 'EP1',
            lines: ['/play/${item.source}-1-1.html'],
          ),
        ],
      );
      repository.resolvedUrlFor = (_, _) =>
          'https://cdn.example.com/anime/ep01/index.m3u8';

      final controller = createController();
      addTearDown(controller.dispose);
      await controller.startSearch();
      controller.updateSwitchRoutes(probePending: true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.switchRoutes, hasLength(1));
      expect(
        controller.switchRoutes.single.key,
        'https://cdn.example.com/anime/ep01/index.m3u8',
      );
      expect(controller.switchRoutes.single.origins, hasLength(2));

      repository.resolvedUrlFor = (_, _) =>
          'http://127.0.0.1:45678/proxy.m3u8';
      await controller.startSearch();
      controller.updateSwitchRoutes(probePending: true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(controller.switchRoutes, hasLength(2));
    },
  );

  for (final scenario in [
    (name: 'desktop dark', size: const Size(1024, 768), dark: true),
    (name: 'mobile light', size: const Size(360, 780), dark: false),
  ]) {
    testWidgets(
      'redesigned sheet renders shared links, rule icons, header score and episode on ${scenario.name}',
      (tester) async {
        tester.view.physicalSize = scenario.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pair = AdapterRegistry.builtinSources.take(2).toList();
        sourceCatalog.sources = pair;
        sourceCatalog.configs[pair[0].key] = CustomSourceConfig(
          id: pair[0].key,
          name: pair[0].displayName,
          baseUrl: 'https://a.example.test',
          iconUrl: 'https://a.example.test/icon.png',
        );
        sourceCatalog.configs[pair[1].key] = CustomSourceConfig(
          id: pair[1].key,
          name: pair[1].displayName,
          baseUrl: 'https://b.example.test',
          iconUrl: 'https://b.example.test/icon.png',
        );

        repository.searcher = (source, _) async {
          final desc = pair.firstWhere((d) => d.key == source);
          return [
            SourceSearchResult(
              Series('id-$source', 'Example'),
              source: source,
              displayName: desc.displayName,
            ),
          ];
        };
        repository.catalogFor = (item) => PlaybackRequest(
          source: item.source,
          sourceNames: const ['极速云', '备用线路'],
          episodes: [
            for (var i = 1; i <= 12; i++)
              PlaybackEpisode(
                title: '第$i集',
                lines: [
                  '/play/${item.source}-$i-1.html',
                  '/play/${item.source}-$i-2.html',
                ],
              ),
          ],
        );
        repository.resolvedUrlFor = (_, token) => token.endsWith('-1.html')
            ? 'https://cdn.example.com/ep05/index.m3u8'
            : 'https://backup.example.com/ep05.mp4';

        final navigator = GlobalKey<NavigatorState>();
        final search = createController()..targetEpisodeNumber = 5;
        addTearDown(search.dispose);
        await search.startSearch();

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigator,
            theme: ThemeData.light(),
            darkTheme: ThemeData.dark(),
            themeMode: scenario.dark ? ThemeMode.dark : ThemeMode.light,
            home: const Scaffold(),
          ),
        );

        Future<PlaybackRequest?> openSheet() => VideoSourceSearchSheet.show(
          navigator.currentContext!,
          searchController: search,
          currentEpisodeIndex: 4,
          currentLineIndex: 1,
          seedData: const {
            'title': 'Example',
            'score': 9.1,
            'bgmImageUrl': 'https://fixture.test/poster.jpg',
            'bgmDetailData': {
              'eps': 28,
              'name': 'Example JP',
              'date': '2025-04-06',
              'rating': {'rank': 42, 'total': 1280},
            },
          },
        );
        final sheet = openSheet();
        await tester.pumpAndSettle();

        final scoreFinder = find.text('9.1');
        final titleFinder = find.text('Example').first;
        final epFinder = find.text(' / 28 集');
        expect(scoreFinder, findsOneWidget);
        expect(find.text('2025-04-06 首播 · Bangumi #42'), findsOneWidget);
        expect(find.textContaining('人评分'), findsNothing);
        expect(find.text('优选'), findsNothing);
        expect(find.text('优选推荐'), findsNothing);
        expect(find.textContaining('组线路'), findsNothing);
        expect(find.byIcon(Icons.star_rounded), findsNothing);
        expect(find.byIcon(Icons.refresh_rounded), findsNothing);
        expect(find.text('5'), findsOneWidget);
        expect(epFinder, findsOneWidget);
        final posters = find.byWidgetPredicate(
          (w) =>
              w is CachedNetworkImage &&
              w.imageUrl == 'https://fixture.test/poster.jpg',
        );
        final headerPoster = find
            .ancestor(of: posters.first, matching: find.byType(Container))
            .first;
        expect(
          tester.getSize(headerPoster),
          scenario.size.width < 520 ? const Size(68, 96) : const Size(84, 118),
        );
        final headerFrame =
            tester.widget<Container>(headerPoster).decoration as BoxDecoration;
        expect(headerFrame.borderRadius, BorderRadius.circular(10));
        expect(
          tester.getTopLeft(headerPoster).dx,
          greaterThan(
            tester.getTopLeft(find.byType(VideoSourceSearchSheet)).dx,
          ),
        );

        final row = find.byKey(ValueKey(search.switchRoutes.single.key));
        final card = find
            .descendant(of: row, matching: find.byType(Material))
            .first;
        final frame = tester.widget<Material>(card);
        expect(
          frame.color,
          scenario.dark ? const Color(0xFF1B1B20) : Colors.white,
        );
        expect(
          (frame.shape! as RoundedRectangleBorder).borderRadius,
          BorderRadius.circular(14),
        );
        final cardPoster = find.descendant(of: row, matching: posters);
        final cardBounds = tester.getRect(card);
        final posterBounds = tester.getRect(cardPoster);
        expect(posterBounds.topLeft, cardBounds.topLeft);
        final summary = find
            .ancestor(of: cardPoster, matching: find.byType(Stack))
            .first;
        expect(posterBounds.bottomLeft, tester.getRect(summary).bottomLeft);
        for (final label in ['同链源', '线路']) {
          final dock = tester.getRect(find.text(label));
          expect(dock.top, greaterThanOrEqualTo(posterBounds.bottom));
          expect(dock.left, lessThan(posterBounds.right));
        }
        expect(tester.widget<CachedNetworkImage>(cardPoster).fit, BoxFit.cover);
        expect(
          tester.getTopLeft(scoreFinder).dx,
          greaterThan(tester.getTopLeft(titleFinder).dx),
        );
        expect(
          tester.getTopLeft(epFinder).dy,
          greaterThan(tester.getBottomLeft(scoreFinder).dy),
        );

        // Shared direct link is clearly indicated with participating sources and host.
        expect(find.text('2 源共用直链'), findsOneWidget);
        expect(find.text('HLS · cdn.example.com'), findsOneWidget);
        expect(find.text('同链源'), findsOneWidget);
        expect(find.text(pair[0].displayName), findsWidgets);
        expect(find.text(pair[1].displayName), findsWidgets);

        // Rule library iconUrl is rendered via CachedNetworkImage.
        final iconImages = tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .map((w) => w.imageUrl)
            .toSet();
        expect(iconImages, contains('https://a.example.test/icon.png'));
        expect(iconImages, contains('https://b.example.test/icon.png'));

        // Tapping the second source in the shared dock selects that source.
        final secondChip = find.text(pair[1].displayName).last;
        await tester.ensureVisible(secondChip);
        await tester.tap(secondChip);
        await tester.pumpAndSettle();

        final selected = await sheet;
        expect(selected?.source, pair[1].key);
        expect(selected?.episodeIndex, 4);

        final alternate = openSheet();
        await tester.pumpAndSettle();
        final filter = find.text(pair[1].displayName).first;
        await tester.ensureVisible(filter);
        await tester.pumpAndSettle();
        await tester.tap(filter);
        await tester.pumpAndSettle();
        expect(find.text('2 源共用直链'), findsNothing);
        final line = find.text('备用线路');
        await tester.ensureVisible(line);
        await tester.pumpAndSettle();
        await tester.tap(line);
        await tester.pumpAndSettle();
        final backup = await alternate;
        expect(backup?.source, pair[1].key);
        expect(backup?.lineIndex, 2);
        expect(
          backup?.prefetched?.media.url,
          'https://backup.example.com/ep05.mp4',
        );
      },
    );
  }
}

class _Catalog extends SourceCatalog {
  _Catalog() : super(Instances.sp);
  List<AdapterDescriptor> sources = [AdapterRegistry.builtinSources.first];
  final Map<String, CustomSourceConfig> configs = {};
  @override
  List<AdapterDescriptor> get enabledBuiltinSources => sources;
  @override
  CustomSourceConfig? sourceForKey(String key) =>
      configs[key] ?? super.sourceForKey(key);
}

class _Repository extends SourceAdapterService {
  _Repository(super.catalog);
  PlaybackRequest data = playbackCatalog([
    ['fast'],
  ]);
  int loads = 0;
  PlaybackRequest Function(SourceSearchResult)? catalogFor;
  Future<List<SourceSearchResult>> Function(String, String) searcher =
      (_, _) async => [];
  @override
  Future<void> init() async {}
  @override
  Future<PlaybackRequest?> buildPlaybackRequest(
    SourceSearchResult item, {
    Map<String, dynamic> metadata = const {},
  }) async {
    loads++;
    return catalogFor?.call(item) ?? data;
  }

  @override
  Future<List<SourceSearchResult>> search(
    String sourceKey,
    String query, {
    bool enhanceWithBgm = true,
  }) {
    if (sourceKey == 'internal') return Future.value([]);
    return searcher(sourceKey, query);
  }

  final pending = <String, Completer<String>>{};
  final calls = <String>[];
  final fail = <String>{};
  final operations = <SourceOperation>[];
  final started = Completer<void>();
  String Function(String sourceKey, String lineToken)? resolvedUrlFor;
  @override
  Future<PlaybackMedia> resolveLineMedia(
    String sourceKey,
    String lineToken,
  ) async {
    calls.add(lineToken);
    operations.add(SourceOperation.current!);
    if (!started.isCompleted) started.complete();
    if (fail.contains(lineToken)) throw StateError('Fixture unavailable');
    final url = pending[lineToken] != null
        ? await SourceOperation.current!.wait(pending[lineToken]!.future)
        : resolvedUrlFor?.call(sourceKey, lineToken) ??
              'https://fixture.test/$lineToken.mp4';
    return (url: url, httpHeaders: const <String, String>{});
  }
}
