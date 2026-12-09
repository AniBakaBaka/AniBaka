import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/matching/match_memory_service.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:baka/widgets/anime_detail/video_source_search_sheet.dart';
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
    String title = 'Example',
    Map<String, dynamic>? seedData,
    bool autoMatch = false,
    void Function(PlaybackRequest)? onMatch,
    VoidCallback? onMatchFailed,
  }) => VideoSourceSearchController(
    repository: repository,
    title: title,
    seedData: seedData,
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
    'switching compares series, episode and line across catalog formats',
    () {
      PlaybackRequest item(Map<String, dynamic> data) =>
          PlaybackRequest.fromMap(data, source: 'internal');
      final current = item({'id': 7});
      expect(current.selectsSameLine(item({'id': 8})), isFalse);
      expect(current.selectsSameLine(item({'id': '7', 'currUrl': 1})), isTrue);
      expect(
        current.selectsSameLine(item({'seriesUrl': '7', 'currPlayIndex': 1})),
        isFalse,
      );
      expect(
        current.selectsSameLine(item({'seriesId': '7', 'currUrl': 2})),
        isFalse,
      );
      expect(item({}).selectsSameLine(item({})), isFalse);
    },
  );

  testWidgets('same-title source sheets return only their own selection', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    repository.searcher = (source, _) async => [result('one', source)];
    for (final id in [1, 2]) {
      final seed = <String, dynamic>{'bgmId': id, 'title': 'Example'};
      final search = createController(seedData: seed);
      addTearDown(search.dispose);
      final selection = VideoSourceSearchSheet.show(
        navigator.currentContext!,
        seedData: seed,
        searchController: search,
      );
      await tester.pumpAndSettle();
      final group = search.switchRoutes.single;
      expect(group.isReady, isTrue);
      if (id == 1) {
        navigator.currentState!.pop();
      } else {
        await tester.tap(find.text('优选'));
      }
      await tester.pumpAndSettle();
      expect(await selection, id == 1 ? isNull : same(group.primary.data));
      expect(search.isDisposed, isFalse);
    }
  });

  test(
    'listeners joining a starting probe share the same media request',
    () async {
      final controller = createController();
      addTearDown(controller.dispose);
      final item = result();
      late Future<SourceProbeState> joined;
      void join() {
        controller.removeListener(join);
        joined = controller.ensureCandidatePlayable(
          item,
          episodeIndex: 0,
          preferredLine: 1,
        );
      }

      controller.addListener(join);
      final first = controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      );
      expect(joined, same(first));
      await first;
      expect(repository.calls, ['fast']);
    },
  );

  test('slow resolution stays pending until its actual result', () async {
    repository.data = playbackCatalog([
      ['slow'],
    ]);
    final controller = createController();
    repository.pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    final work = controller.ensureCandidatePlayable(
      result(),
      episodeIndex: 0,
      preferredLine: 1,
      automatic: true,
    );
    await repository.started.future;
    expect(
      await Future.any<SourceProbeState?>([work, Future.value(null)]),
      isNull,
    );
    repository.pending['slow']!.complete('https://fixture.test/slow.mp4');
    expect((await work).isInstantPlayable, isTrue);
    expect(repository.calls.length, 1);
  });

  test('a transport timeout settles the failed line', () async {
    repository.data = playbackCatalog([
      ['slow'],
    ]);
    final controller = createController();
    repository.pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    final work = controller.ensureCandidatePlayable(
      result(),
      episodeIndex: 0,
      preferredLine: 1,
      automatic: true,
    );
    await repository.started.future;
    repository.pending['slow']!.completeError(TimeoutException('media'));
    final probe = await work;
    expect(repository.operations.single.isCancelled, isTrue);
    expect(probe.status, SourceProbeStatus.failed);
    expect(probe.data, isNull);
  });

  test('first ready line cancels siblings and deduplicates tokens', () async {
    repository.data = playbackCatalog([
      ['slow', 'slow', 'fast'],
    ]);
    final controller = createController();
    repository.pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    final probe = await controller.ensureCandidatePlayable(
      result(),
      episodeIndex: 0,
      preferredLine: 1,
      automatic: true,
    );
    expect(repository.calls, ['slow', 'fast']);
    expect(probe.data!.lineIndex, 3);
    expect(probe.data!.prefetched!.episodeId, 'fast');
    expect(repository.operations.every((op) => op.isCancelled), isTrue);
    repository.pending['slow']!.complete('https://fixture.test/late.mp4');
    await Future<void>.delayed(Duration.zero);
    expect(probe.data!.prefetched!.episodeId, 'fast');
  });

  test('manual probes scan sparse unique lines sequentially', () async {
    repository.data = playbackCatalog([
      ['', 'bad', 'bad', 'fast'],
    ]);
    final controller = createController();
    repository.fail.add('bad');
    addTearDown(controller.dispose);
    final probe = await controller.ensureCandidatePlayable(
      result(),
      episodeIndex: 0,
      preferredLine: 1,
    );
    expect(repository.calls, ['bad', 'fast']);
    expect(probe.isInstantPlayable, isTrue);
    expect(probe.resolvedLineIndex, 4);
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

  test(
    'changing selection cancels an unfinished catalog and starts a fresh one',
    () async {
      repository.catalogGate = Completer<void>();
      repository.data = playbackCatalog([
        ['old'],
        ['new'],
      ]);
      final controller = createController();
      addTearDown(controller.dispose);
      final item = result();
      final old = controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      );
      final rejected = expectLater(
        old,
        throwsA(isA<RequestCancelledException>()),
      );
      await repository.catalogStarted.future;
      final oldOperation = repository.catalogOperation!;
      final oldGate = repository.catalogGate!;
      repository.catalogGate = null;
      final next = await controller.ensureCandidatePlayable(
        item,
        episodeIndex: 1,
        preferredLine: 1,
      );
      await rejected;
      expect(oldOperation.isCancelled, isTrue);
      expect(repository.loads, 2);
      expect(next.data!.prefetched!.episodeId, 'new');
      oldGate.complete();
      await Future<void>.delayed(Duration.zero);
      final revisited = await controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      );
      expect(revisited.data!.episodes, same(repository.data.episodes));
      expect(repository.loads, 2);
    },
  );

  for (final recoveryFirst in [true, false]) {
    test(
      'different preferred lines share a catalog when recovery starts ${recoveryFirst ? 'first' : 'last'}',
      () async {
        final controller = createController();
        addTearDown(controller.dispose);
        repository.catalogGate = Completer<void>();
        repository.data = playbackCatalog([
          ['first', 'second'],
        ]);
        final item = result();
        Future<SourceProbeState> resolve(bool recovery) =>
            controller.ensureCandidatePlayable(
              item,
              episodeIndex: 0,
              preferredLine: recovery ? 1 : 2,
              automatic: recovery,
            );
        final first = resolve(recoveryFirst);
        await repository.catalogStarted.future;
        final second = resolve(!recoveryFirst);
        expect(repository.catalogOperation!.isCancelled, isFalse);
        repository.catalogGate!.complete();
        final picked = await (recoveryFirst ? second : first);
        expect(picked.data!.lineIndex, 2);
        expect(
          (await (recoveryFirst ? first : second)).isInstantPlayable,
          isTrue,
        );
        expect(repository.loads, 1);
      },
    );
  }

  test('a catalog timeout fails the candidate without probing media', () async {
    repository.catalogGate = Completer<void>();
    final controller = createController();
    addTearDown(controller.dispose);
    final work = controller.ensureCandidatePlayable(
      result(),
      episodeIndex: 0,
      preferredLine: 1,
    );
    await repository.catalogStarted.future;
    repository.catalogGate!.completeError(TimeoutException('catalog'));
    expect((await work).status, SourceProbeStatus.failed);
    expect(repository.catalogOperation!.isCancelled, isTrue);
    expect(repository.calls, isEmpty);
  });

  test('immediate retry survives cleanup from a cancelled probe', () async {
    repository.data = playbackCatalog([
      ['slow'],
    ]);
    final controller = createController();
    repository.pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    final item = result();
    final first = controller.ensureCandidatePlayable(
      item,
      episodeIndex: 0,
      preferredLine: 1,
    );
    final cancelled = expectLater(
      first,
      throwsA(isA<RequestCancelledException>()),
    );
    await repository.started.future;
    controller.cancelSearch();
    repository.pending['slow']!.complete('https://fixture.test/first.mp4');
    repository.pending['slow'] = Completer<String>();
    final second = controller.ensureCandidatePlayable(
      item,
      episodeIndex: 0,
      preferredLine: 1,
    );
    await cancelled;
    expect(
      controller.ensureCandidatePlayable(
        item,
        episodeIndex: 0,
        preferredLine: 1,
      ),
      same(second),
    );
    repository.pending['slow']!.complete('https://fixture.test/second.mp4');
    expect(
      (await second).data!.prefetched!.media.url,
      'https://fixture.test/second.mp4',
    );
  });

  test('route keys preserve URL case and namespace source tokens', () async {
    final controller = createController();
    addTearDown(controller.dispose);
    Future<String?> key(String source, String token) async {
      repository.data = playbackCatalog([
        [token],
      ], source: source);
      return (await controller.ensureCandidatePlayable(
        result(token, source),
        episodeIndex: 0,
        preferredLine: 1,
      )).routeKey;
    }

    expect(
      await key('a', 'https://cdn.test/A.mp4'),
      isNot(await key('b', 'https://cdn.test/a.mp4')),
    );
    expect(await key('a', 'token'), isNot(await key('b', 'token')));
    expect(
      await key('a', 'https://cdn.test/shared.mp4'),
      await key('b', 'https://cdn.test/shared.mp4'),
    );
  });

  test(
    'empty search succeeds and first keyword hit cancels siblings',
    () async {
      final controller = createController();
      addTearDown(controller.dispose);
      controller.manualAliases = ['Alias'];
      final slow = Completer<List<SourceSearchResult>>();
      repository.searcher = (source, query) async {
        if (query == 'Example') {
          return SourceOperation.current!.wait(slow.future);
        }
        return [result('found', source)];
      };
      await controller.startSearch();
      expect(controller.results.length, 1);
      expect(repository.searchOperations.every((op) => op.isCancelled), isTrue);
      expect(repository.loads, 0);
      slow.complete([]);
      repository.searcher = (_, _) async => [];
      await controller.startSearch();
      expect(controller.results, isEmpty);
      expect(
        controller.searchErrors.where((e) => !e.startsWith('站内')),
        isEmpty,
      );
    },
  );

  testWidgets('unrelated keyword results leave the other alias in the race', (
    tester,
  ) async {
    final controller = createController()..manualAliases = ['Alias'];
    addTearDown(controller.dispose);
    final alias = Completer<List<SourceSearchResult>>();
    repository.searcher = (source, query) async => query == 'Alias'
        ? alias.future
        : [
            SourceSearchResult(
              Series('other', 'Unrelated'),
              source: source,
              displayName: source,
            ),
          ];
    final search = controller.startSearch();
    await tester.pump();
    alias.complete([
      result('correct', sourceCatalog.enabledBuiltinSources.first.key),
    ]);
    await search;
    expect(controller.results.single.id, 'correct');
  });

  test(
    'official titles keep their slashes during automatic matching',
    () async {
      final controller = createController(
        title: '命运之夜',
        seedData: {
          'bgmDetailData': {'name': 'Fate/stay night'},
        },
        autoMatch: true,
      );
      addTearDown(controller.dispose);
      repository.searcher = (source, _) async => [
        SourceSearchResult(
          Series('wrong', 'Fate'),
          source: source,
          displayName: source,
        ),
      ];
      await controller.startSearch();
      expect(controller.automaticAliases, ['Fate/stay night']);
      expect(repository.loads, 0);
    },
  );

  test(
    'switching episodes releases prior states and keeps the probe window full',
    () async {
      repository.searcher = (source, _) async => [
        for (var i = 0; i < 5; i++) result('$i', source),
      ];
      repository.catalogFor = (item) => playbackCatalog([
        [item.id],
        [item.id],
      ]);
      final controller = createController();
      for (var i = 0; i < 5; i++) {
        repository.pending['$i'] = Completer<String>();
      }
      addTearDown(controller.dispose);
      await controller.startSearch();
      controller.updateSwitchRoutes(probePending: false);
      final first = controller.switchRoutes;
      final candidates = first.expand((group) => group.origins).toList();
      controller.updateSwitchRoutes();
      await repository.started.future;
      expect(repository.calls.length, 4);
      final completed = candidates.first.future!;
      repository.pending['0']!.complete('https://fixture.test/0.mp4');
      await completed;
      controller.updateSwitchRoutes();
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls.length, 5);
      controller.updateSwitchRoutes(episodeIndex: 1, probePending: false);
      controller.updateSwitchRoutes(probePending: false);
      final revisited = controller.switchRoutes;
      expect(revisited.first.primary, isNot(same(first.first.primary)));
      expect(
        revisited.every((group) => group.status == SourceProbeStatus.pending),
        isTrue,
      );
      for (var i = 1; i < 5; i++) {
        repository.pending['$i']!.complete('https://fixture.test/$i.mp4');
      }
    },
  );

  testWidgets(
    'the open switcher refills without a frame and stops on dismissal',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      final search = createController();
      addTearDown(search.dispose);
      repository.searcher = (source, _) async => [
        for (var i = 0; i < 6; i++) result('$i', source),
      ];
      repository.catalogFor = (item) => playbackCatalog([
        [item.id],
      ], source: item.source);
      for (var i = 0; i < 6; i++) {
        repository.pending['$i'] = Completer<String>();
      }
      final sheet = VideoSourceSearchSheet.show(
        navigator.currentContext!,
        searchController: search,
        seedData: {'title': 'Example'},
      );
      await tester.pump();
      await tester.idle();
      expect(repository.calls, ['0', '1', '2', '3']);
      repository.pending['1']!.complete('https://fixture.test/1.mp4');
      await tester.idle();
      expect(repository.calls.last, '4');
      navigator.currentState!.pop();
      expect(await sheet, isNull);
      repository.pending['2']!.complete('https://fixture.test/2.mp4');
      await tester.idle();
      expect(repository.calls, ['0', '1', '2', '3', '4']);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('stopping after search cancels probes until an explicit retry', (
    tester,
  ) async {
    final search = createController();
    addTearDown(search.dispose);
    repository.searcher = (source, _) async => [result('one', source)];
    repository.pending['fast'] = Completer<String>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSourceSearchSheet(
            seedData: const {'title': 'Example'},
            searchController: search,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(search.isSearching, isFalse);
    expect(search.isProbing, isTrue);
    await tester.tap(find.byTooltip('停止搜索和检测'));
    await tester.pumpAndSettle();
    expect(repository.operations.single.isCancelled, isTrue);
    repository.pending['fast']!.complete('https://fixture.test/fast.mp4');
    await tester.idle();
    expect(search.switchRoutes.single.status, SourceProbeStatus.pending);
    expect(search.isProbing, isFalse);
    await tester.tap(find.byTooltip('重新搜索'));
    await tester.pumpAndSettle();
    expect(repository.calls, ['fast', 'fast']);
    expect(search.switchRoutes.single.isInstantPlayable, isTrue);
  });

  test('filtered switch probes only resolve the selected source', () async {
    final sources = sourceCatalog.sources = AdapterRegistry.builtinSources
        .take(2)
        .toList();
    repository.searcher = (source, _) async => [result('one', source)];
    repository.catalogFor = (item) => playbackCatalog([
      ['https://fixture.test/shared.mp4'],
    ], source: item.source);
    final controller = createController();
    addTearDown(controller.dispose);
    await controller.startSearch();
    List<DirectSourceGroup> groups([String? filter]) {
      controller.updateSwitchRoutes(sourceFilter: filter, probePending: false);
      return controller.switchRoutes;
    }

    final first = groups(sources.first.key).single.primary;
    controller.updateSwitchRoutes(sourceFilter: sources.first.key);
    await first.future!;
    expect(repository.loads, 1);
    final second = groups(sources.last.key).single.primary;
    expect(second.status, SourceProbeStatus.pending);
    controller.updateSwitchRoutes(sourceFilter: sources.last.key);
    await second.future!;
    expect(groups().single.origins, unorderedEquals([first, second]));
    expect(groups(sources.last.key).single.primary, same(second));
  });

  test('empty automatic search finishes with one failure callback', () async {
    var failures = 0;
    final controller = VideoSourceSearchController(
      repository: repository,
      title: 'No matches',
      autoMatchMode: true,
      onMatchFailed: () => failures++,
    );
    addTearDown(controller.dispose);
    await controller.startSearch();
    expect(failures, 1);
    expect(controller.isSearching, isFalse);
    expect(controller.progressingSources, isEmpty);
  });

  testWidgets('late exact matches replace lower scores in a full switcher', (
    tester,
  ) async {
    final sources = sourceCatalog.sources = AdapterRegistry.builtinSources
        .take(6)
        .toList();
    final last = Completer<List<SourceSearchResult>>();
    repository.searcher = (source, _) async {
      if (source == sources.last.key) return last.future;
      return [
        for (var i = 0; i < 20; i++)
          SourceSearchResult(
            Series('$i', 'Example Unrelated Story'),
            source: source,
            displayName: source,
          ),
      ];
    };
    final controller = createController();
    addTearDown(controller.dispose);
    final search = controller.startSearch();
    await tester.pump();
    controller.updateSwitchRoutes(probePending: false);
    expect(controller.switchRoutes, hasLength(100));
    last.complete([result('exact', sources.last.key)]);
    await search;
    expect(controller.results, hasLength(100));
    controller.updateSwitchRoutes(probePending: false);
    expect(controller.switchRoutes.first.primary.item.id, 'exact');
    expect(controller.resultCountFor(sources.last.key), 1);
    expect(
      sources
          .map((s) => controller.resultCountFor(s.key))
          .reduce((a, b) => a + b),
      100,
    );
  });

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

  test('a later matching entry and its later lines remain eligible', () async {
    repository.searcher = (source, _) async => [
      for (var i = 0; i < 21; i++) result('entry$i', source),
    ];
    repository.catalogFor = (item) => playbackCatalog([
      if (item.id == 'entry20') ['slow', 'slow', '', 'broken', 'valid'] else [],
    ]);
    final matches = <PlaybackRequest>[];
    final controller = createController(autoMatch: true, onMatch: matches.add);
    repository
      ..pending['slow'] = Completer<String>()
      ..fail.add('broken');
    addTearDown(controller.dispose);
    addTearDown(() => MatchMemoryService.remove(title: 'Example'));
    await controller.startSearch();
    expect(matches.single.lineIndex, 5);
    expect(matches.single.prefetched!.episodeId, 'valid');
    expect(repository.calls, ['slow', 'broken', 'valid']);
    expect(repository.operations.first.isCancelled, isTrue);
  });

  test('short-title search only probes the actual work', () async {
    repository.searcher = (source, _) async => [
      SourceSearchResult(
        Series('other', '深海鱼'),
        source: source,
        displayName: source,
      ),
      SourceSearchResult(
        Series('exact', '深海'),
        source: source,
        displayName: source,
      ),
      SourceSearchResult(
        Series('adventure', '深海历险记'),
        source: source,
        displayName: source,
      ),
    ];
    repository.catalogFor = (item) => playbackCatalog([
      [item.id],
    ]);
    final matches = <PlaybackRequest>[];
    final controller = createController(
      title: '深海',
      autoMatch: true,
      onMatch: matches.add,
    );
    addTearDown(controller.dispose);
    addTearDown(() => MatchMemoryService.remove(title: '深海'));

    await controller.startSearch();

    expect(controller.results.map((item) => item.id), ['exact']);
    expect(repository.calls, ['exact']);
    expect(matches.single.prefetched!.episodeId, 'exact');
  });

  test('does not reuse a playable but unrelated remembered match', () async {
    for (final rememberedTitle in ['深海鱼', 'Totally Different Show', null]) {
      await MatchMemoryService.writeSuccess(
        SourceSearchResult(
          Series('wrong-memory', rememberedTitle ?? ''),
          source: sourceCatalog.enabledBuiltinSources.single.key,
          displayName: 'test',
        ),
        title: '深海',
        bgmId: 999001,
      );
      final matches = <PlaybackRequest>[];
      var failures = 0;
      final controller = createController(
        title: '深海',
        seedData: {'bgmId': 999001},
        autoMatch: true,
        onMatch: matches.add,
        onMatchFailed: () => failures++,
      );
      addTearDown(controller.dispose);

      await controller.startSearch();

      expect(matches, isEmpty, reason: rememberedTitle);
      expect(repository.calls, isEmpty);
      expect(failures, 1);
      expect(MatchMemoryService.read(title: '深海', bgmId: 999001), isNull);
    }
  });

  test(
    'still reuses an exact remembered match after title validation',
    () async {
      await MatchMemoryService.writeSuccess(
        SourceSearchResult(
          Series('correct-memory', '深海【国语】'),
          source: sourceCatalog.enabledBuiltinSources.single.key,
          displayName: 'test',
        ),
        title: '深海',
        bgmId: 999002,
      );
      repository.catalogFor = (item) => playbackCatalog([
        [item.id],
      ]);
      final matches = <PlaybackRequest>[];
      final controller = createController(
        title: '深海',
        seedData: {'bgmId': 999002},
        autoMatch: true,
        onMatch: matches.add,
      );
      addTearDown(controller.dispose);
      addTearDown(() => MatchMemoryService.remove(title: '深海', bgmId: 999002));

      await controller.startSearch();

      expect(repository.calls, ['correct-memory']);
      expect(matches.single.prefetched!.episodeId, 'correct-memory');
    },
  );

  test('a disabled source cannot win from match memory', () async {
    await MatchMemoryService.writeSuccess(
      result('disabled', AdapterRegistry.builtinSources.last.key),
      title: 'Example',
    );
    final controller = createController(autoMatch: true);
    addTearDown(controller.dispose);
    await controller.startSearch();
    expect(repository.loads, 0);
    expect(controller.hasMatched, isFalse);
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

  test(
    'recovery merges source rankings and resolves only consumed routes',
    () async {
      sourceCatalog.sources = AdapterRegistry.builtinSources.take(2).toList();
      repository.searcher = (source, _) async => [
        SourceSearchResult(
          Series('near', 'Examples'),
          source: source,
          displayName: source,
        ),
        result('exact', source),
      ];
      repository.catalogFor = (item) => playbackCatalog([
        [item.id],
      ], source: item.source);
      final controller = createController();
      addTearDown(controller.dispose);
      await controller.startSearch();
      final expected = controller.results.map((item) => item.key).toList();
      expect(expected, hasLength(4));
      final routes = StreamIterator(
        controller.remainingPlaybackRoutes(playbackCatalog([]), {}),
      );
      addTearDown(routes.cancel);
      for (final (index, key) in expected.indexed) {
        expect(await routes.moveNext(), isTrue);
        expect(routes.current.$2!.key, key);
        expect(repository.loads, index + 1);
      }
      expect(await routes.moveNext(), isFalse);
    },
  );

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

  testWidgets('recovery waits for sources still searching in the switcher', (
    tester,
  ) async {
    final sources = AdapterRegistry.builtinSources.take(2).toList();
    sourceCatalog.sources = sources;
    final lateRows = Completer<List<SourceSearchResult>>();
    repository.searcher = (source, _) async => source == sources.first.key
        ? [result('dead', source)]
        : lateRows.future;
    repository.catalogFor = (item) => playbackCatalog([
      ['', item.id],
    ], source: item.source);
    final controller = createController();
    repository.fail.add('dead');
    addTearDown(controller.dispose);
    final search = controller.startSearch();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSourceSearchSheet(
            seedData: const {'title': 'Example'},
            searchController: controller,
            currentLineIndex: 2,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(controller.results.single.id, 'dead');
    final current = playbackCatalog([
      ['', 'broken'],
    ])..lineIndex = 2;
    final recovery = controller.remainingPlaybackRoutes(current, {
      (current.source, 'broken'),
    }).first;
    lateRows.complete([result('good', sources.last.key)]);
    await search;
    expect((await recovery).$1.prefetched!.episodeId, 'good');
    expect(repository.calls, ['dead', 'good']);
    expect(repository.searchOperations.length, 2);
  });

  test(
    'TvTFun recovery tries only untried lines of the same episode',
    () async {
      final rule = SourceRule.fromJson(
        jsonDecode(File('assets/rules/tvtfun.json').readAsStringSync()),
      );
      expect(rule.stayOnSource, isTrue);
      expect(
        SourceRule.fromJson(rule.copyWith().toJson()).stayOnSource,
        isTrue,
      );
      final controller = createController();
      addTearDown(controller.dispose);
      final current = PlaybackRequest(
        source: rule.id,
        episodeIndex: 1,
        lineIndex: 1,
        episodes: const [
          PlaybackEpisode(title: '第26集', lines: ['previous']),
          PlaybackEpisode(title: '第27集', lines: ['failed', 'same-site']),
        ],
      );
      final routes = await controller.remainingPlaybackRoutes(current, {
        (rule.id, 'failed'),
      }, stayOnSource: rule.stayOnSource).toList();
      final (route, origin) = routes.single;
      expect(route.source, rule.id);
      expect(route.episodeIndex, 1);
      expect(route.lineIndex, 2);
      expect(origin, isNull);
      expect(repository.searchOperations, isEmpty);
      expect(repository.loads, 0);
    },
  );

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
    'manual selection joins the automatic probe and takes its result',
    () async {
      repository.data = playbackCatalog([
        ['slow'],
      ]);
      repository.searcher = (source, _) async => [result('found', source)];
      final matches = <PlaybackRequest>[];
      final controller = createController(
        autoMatch: true,
        onMatch: matches.add,
        seedData: {'bgmId': 9245},
      );
      repository.pending['slow'] = Completer<String>();
      addTearDown(controller.dispose);
      final search = controller.startSearch();
      await repository.started.future;
      controller.updateSwitchRoutes(probePending: false);
      PlaybackRequest? chosen;
      final picked = controller.selectManually(
        controller.switchRoutes.single.primary,
        closed: Completer<PlaybackRequest?>().future,
        accept: (request) => (chosen = request) != null,
      );
      expect(repository.operations.single.isCancelled, isFalse);
      repository.pending['slow']!.complete('https://fixture.test/picked.mp4');
      await picked;
      expect(chosen?.prefetched?.episodeId, 'slow');
      await search;
      expect(controller.isSearching, isFalse);
      expect(repository.calls, ['slow']);
      expect(matches, isEmpty);
    },
  );

  test('automatic search claims once and cancels pending line work', () async {
    repository.data = playbackCatalog([
      ['slow', 'fast'],
    ]);
    repository.searcher = (source, _) async => [result('found', source)];
    final matches = <PlaybackRequest>[];
    final controller = createController(autoMatch: true, onMatch: matches.add);
    repository.pending['slow'] = Completer<String>();
    addTearDown(controller.dispose);
    await controller.startSearch();
    expect(matches.length, 1);
    expect(controller.hasMatched, isTrue);
    expect(controller.isSearching, isFalse);
    expect(matches.single.prefetched!.episodeId, 'fast');
    expect(repository.operations.every((op) => op.isCancelled), isTrue);
    repository.pending['slow']!.complete('https://fixture.test/late.mp4');
    await Future<void>.delayed(Duration.zero);
    expect(matches.length, 1);
  });
}

class _Catalog extends SourceCatalog {
  _Catalog() : super(Instances.sp);
  List<AdapterDescriptor> sources = [AdapterRegistry.builtinSources.first];
  @override
  List<AdapterDescriptor> get enabledBuiltinSources => sources;
}

class _Repository extends SourceAdapterService {
  _Repository(super.catalog);
  PlaybackRequest data = playbackCatalog([
    ['fast'],
  ]);
  int loads = 0;
  PlaybackRequest Function(SourceSearchResult)? catalogFor;
  Completer<void>? catalogGate;
  SourceOperation? catalogOperation;
  final catalogStarted = Completer<void>();
  final searchOperations = <SourceOperation>[];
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
    catalogOperation = SourceOperation.current!;
    if (!catalogStarted.isCompleted) catalogStarted.complete();
    if (catalogGate != null) await catalogOperation!.wait(catalogGate!.future);
    return catalogFor?.call(item) ?? data;
  }

  @override
  Future<List<SourceSearchResult>> search(
    String sourceKey,
    String query, {
    bool enhanceWithBgm = true,
  }) {
    if (sourceKey == 'internal') return Future.value([]);
    searchOperations.add(SourceOperation.current!);
    return searcher(sourceKey, query);
  }

  final pending = <String, Completer<String>>{};
  final calls = <String>[];
  final fail = <String>{};
  final operations = <SourceOperation>[];
  final started = Completer<void>();
  @override
  Future<PlaybackMedia> resolveLineMedia(
    String sourceKey,
    String lineToken,
  ) async {
    calls.add(lineToken);
    operations.add(SourceOperation.current!);
    if (!started.isCompleted) started.complete();
    if (fail.contains(lineToken)) throw StateError('Fixture unavailable');
    final url = pending[lineToken] == null
        ? 'https://fixture.test/$lineToken.mp4'
        : await SourceOperation.current!.wait(pending[lineToken]!.future);
    return (url: url, httpHeaders: const <String, String>{});
  }
}
