import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/app/app_runtime.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/token_response.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_adapter.dart';

import '../support/app_dependencies.dart';

/// Replaces the shared transport with one that records request paths.
List<String> _recordRequestPaths(
  FutureOr<http.Response> Function(http.Request request) respond,
) {
  final paths = <String>[];
  final client = MockClient((request) async {
    paths.add(request.url.path);
    return respond(request);
  });
  apiTransport = ApiTransport(
    session: apiTransport.session,
    client: client,
    version: 'test',
    credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
  );
  addTearDown(client.close);
  return paths;
}

/// UTF-8 is explicit: `http.Response` encodes a plain string as latin1.
http.Response _jsonResponse(Map<String, Object?> envelope) => http.Response(
  jsonEncode(envelope),
  200,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

class _PendingLocalPlayback extends PlaybackContent {
  _PendingLocalPlayback(AppRuntime runtime)
    : super(
        sources: runtime.sources,
        collections: runtime.collections,
        history: runtime.history,
        danmaku: runtime.danmaku,
        request: PlaybackRequest(source: '_local'),
      );

  final ready = Completer<bool>();
  final release = Completer<void>();

  @override
  Future<void> dispose() async {
    await super.dispose();
    await release.future;
  }

  late SourceOperation preparation;

  @override
  Future<bool> prepareCatalog() {
    preparation = SourceOperation.current!;
    return ready.future;
  }
}

class _PendingCollections extends Fake implements CollectionRepository {
  final readStarted = Completer<void>();
  final initial = Completer<AnimeCollection?>();
  final saved = Completer<AnimeCollection>();
  final removed = Completer<bool>();

  @override
  Future<AnimeCollection?> find({int? bgmId, int? postId}) {
    readStarted.complete();
    return initial.future;
  }

  @override
  Future<AnimeCollection> addOrUpdate(
    AnimeCollection collection, {
    bool statusOnly = false,
  }) => saved.future;

  @override
  Future<bool> delete(AnimeCollection collection) => removed.future;
}

class _PendingProgressHistory extends HistoryRepository {
  _PendingProgressHistory(AppRuntime runtime)
    : super(runtime.account, runtime.bangumi);

  final started = Completer<void>();
  final release = Completer<void>();
  final positions = <Duration>[];

  @override
  Future<void> saveProgress(
    String key,
    Duration position, {
    required Duration duration,
    int? bgmId,
    int? episodeNumber,
  }) {
    positions.add(position);
    if (!started.isCompleted) started.complete();
    return release.future;
  }
}

class _DelayedOpenController extends PlaybackController {
  final firstStarted = Completer<void>();
  final finishFirst = Completer<void>();
  final opened =
      <({String url, Map<String, String>? headers, Duration? start})>[];

  Object? initializeError;

  @override
  Future<void> initialize() async {
    if (initializeError case final error?) throw error;
  }

  @override
  Future<void> open(
    String uri, {
    bool autoplay = true,
    Map<String, String>? httpHeaders,
    Duration? start,
  }) async {
    opened.add((url: uri, headers: httpHeaders, start: start));
    if (opened.length == 1) {
      firstStarted.complete();
      await finishFirst.future;
    }
  }
}

class _PlaybackSources extends SourceAdapterService {
  _PlaybackSources(AppRuntime runtime) : super(runtime.sourceCatalog);
  final adapter = _KeepAliveAdapter();

  @override
  Future<void> init() async {}

  @override
  SourceAdapter adapterFor(String sourceKey) => adapter;

  @override
  void dispose() {
    adapter.dispose();
    super.dispose();
  }
}

class _KeepAliveAdapter extends SourceAdapter {
  _KeepAliveAdapter()
    : super(
        const SourceRule(
          id: 'keep-alive-test',
          name: 'keep-alive-test',
          baseUrl: 'https://example.com',
        ),
      );

  int starts = 0;
  int stops = 0;
  String? lastMediaUrl;
  Future<void> Function()? onStart;

  @override
  Future<PlaybackMedia> resolvePlaybackMedia(
    String episodeId, {
    bool forceRefresh = false,
    bool skipValidation = false,
  }) async => (
    url: episodeId == 'good' ? 'https://example.com/good.mp4' : '',
    httpHeaders: const <String, String>{},
  );

  @override
  Future<void> startPlaybackKeepAlive(String mediaUrl) async {
    starts++;
    lastMediaUrl = mediaUrl;
    await onStart?.call();
  }

  @override
  void stopPlaybackKeepAlive() {
    stops++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('content', () {
    late AppRuntime runtime;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      runtime = createTestRuntime();
    });
    test('追番先回显，旧读取不覆盖新状态，取消失败恢复已保存的记录', () async {
      final repo = _PendingCollections();
      final content = PlaybackContent(
        request: PlaybackRequest(
          source: 'internal',
          metadata: const {'bgmId': 42},
        ),
        sources: runtime.sources,
        collections: repo,
        history: runtime.history,
        danmaku: runtime.danmaku,
      );
      addTearDown(content.dispose);
      final seen = <CollectionStatus?>[];
      content.collection.addListener(() => seen.add(content.collectionStatus));

      final read = content.refreshCollection();
      await repo.readStarted.future;
      final write = content.setCollectionStatus(CollectionStatus.doing);
      expect(seen, [CollectionStatus.doing]);
      repo.initial.complete(null);
      await read;
      expect(seen, [CollectionStatus.doing]);

      const saved = AnimeCollection(bgmId: 42, status: 3, rating: 8);
      repo.saved.complete(saved);
      await write;
      final removal = content.setCollectionStatus(null);
      expect(seen.last, isNull);
      repo.removed.complete(false);
      await expectLater(removal, throwsException);
      expect(seen.last, CollectionStatus.doing);
      expect(content.collection.value, same(saved));
    });
    test(
      'closing the session cancels a pending initial open and ignores its result',
      () async {
        final content = _PendingLocalPlayback(runtime);
        final controller = PlaybackController();
        final party = WatchPartyService(session: runtime.account);
        addTearDown(party.dispose);
        final session = PlaybackSession(
          content: content,
          controller: controller,
          party: party,
          onNotice: (message, {isError = false}) => fail(message),
        );

        session.start(autoMatch: false);
        expect(content.preparation.isCancelled, isFalse);
        var released = false;
        late Future<void> nestedClose;
        content.preparation.onCancel(() => nestedClose = session.dispose());
        final closing = session.dispose();
        expect(nestedClose, same(closing));
        expect(session.dispose(), same(closing));
        unawaited(closing.then((_) => released = true));
        expect(content.preparation.isCancelled, isTrue);
        content.ready.complete(true);
        await Future<void>.delayed(Duration.zero);

        expect(session.hasOpenedMedia, isFalse);
        expect(session.failure, isNull);
        expect(released, isFalse);
        content.release.complete();
        await closing;
        expect(released, isTrue);
      },
    );

    test('初始化失败后可以在同一会话重试', () async {
      final controller = _DelayedOpenController()
        ..initializeError = StateError('初始化失败')
        ..finishFirst.complete();
      final party = WatchPartyService(session: runtime.account);
      addTearDown(party.dispose);
      final session = PlaybackSession(
        controller: controller,
        content: PlaybackContent(
          sources: runtime.sources,
          collections: runtime.collections,
          history: runtime.history,
          danmaku: runtime.danmaku,
          request: PlaybackRequest.fromMap({
            'source': '_local',
            'localFilePath': 'one.mp4',
          }),
        ),
        party: party,
        onNotice: (message, {isError = false}) => fail(message),
      );
      addTearDown(session.dispose);

      await session.reopen();
      expect(session.failure?.message, contains('初始化失败'));
      expect(session.hasOpenedMedia, isFalse);
      controller.initializeError = null;
      await session.reopen();
      expect(session.failure, isNull);
      expect(session.hasOpenedMedia, isTrue);
      expect(controller.opened.single.url, 'one.mp4');
    });

    test('保存旧进度时连续选集，以最后一次选择为准', () async {
      final history = _PendingProgressHistory(runtime);
      final controller = _DelayedOpenController()..finishFirst.complete();
      final party = WatchPartyService(session: history.session);
      addTearDown(party.dispose);
      final session = PlaybackSession(
        content: PlaybackContent(
          sources: runtime.sources,
          collections: runtime.collections,
          history: history,
          danmaku: runtime.danmaku,
          request: PlaybackRequest(
            source: '_local',
            episodes: const [
              PlaybackEpisode(title: 'EP1', lines: ['one.mp4']),
              PlaybackEpisode(title: 'EP2', lines: ['two.mp4']),
              PlaybackEpisode(title: 'EP3', lines: ['three.mp4']),
            ],
          ),
        ),
        controller: controller,
        party: party,
        onNotice: (message, {isError = false}) => fail(message),
      );
      addTearDown(session.dispose);
      await session.reopen();
      controller.timeline.value = const (
        position: Duration(minutes: 1),
        duration: Duration(minutes: 20),
        buffered: Duration.zero,
      );

      const seekTo = Duration(seconds: 30);
      final seeking = controller.seek(seekTo);
      controller.timeline.value = controller.timeline.value.copyWith(
        position: const Duration(minutes: 1),
      );
      await seeking;
      await history.started.future;
      final second = session.switchEpisode(1);
      controller.onCompleted?.call();
      final selectedAfterOldCompletion = session.content.currPlayIndex;
      final first = session.switchEpisode(0);
      history.release.complete();
      await Future.wait([second, first]);

      expect(selectedAfterOldCompletion, 1);
      expect(session.content.currPlayIndex, 0);
      expect(controller.opened.map((media) => media.url), [
        'one.mp4',
        'one.mp4',
      ]);
      expect(history.positions, [seekTo, const Duration(minutes: 1)]);
    });

    test(
      'background, episode change and close save captured positions in order',
      () async {
        final history = _PendingProgressHistory(runtime);
        final controller = _DelayedOpenController()..finishFirst.complete();
        final party = WatchPartyService(session: history.session);
        addTearDown(party.dispose);
        final session = PlaybackSession(
          content: PlaybackContent(
            sources: runtime.sources,
            collections: runtime.collections,
            history: history,
            danmaku: runtime.danmaku,
            request: PlaybackRequest(
              source: '_local',
              episodes: const [
                PlaybackEpisode(title: 'EP1', lines: ['one.mp4']),
                PlaybackEpisode(title: 'EP2', lines: ['two.mp4']),
              ],
            ),
          ),
          controller: controller,
          party: party,
          onNotice: (message, {isError = false}) => fail(message),
        );
        final opened = Completer<void>();
        session.addListener(() {
          if (session.hasOpenedMedia && !opened.isCompleted) opened.complete();
        });
        session.start(autoMatch: false);
        await opened.future;
        controller.timeline.value = const (
          position: Duration(minutes: 1),
          duration: Duration(minutes: 20),
          buffered: Duration.zero,
        );
        session.handleLifecycleState(AppLifecycleState.inactive);
        await history.started.future;
        controller.timeline.value = controller.timeline.value.copyWith(
          position: const Duration(minutes: 2),
        );
        final switching = session.switchEpisode(1);
        var closed = false;
        final closing = session.dispose().then((_) => closed = true);
        await pumpEventQueue();
        expect(closed, isFalse);
        expect(history.positions, [const Duration(minutes: 1)]);
        history.release.complete();
        await switching;
        await closing;
        expect(history.positions, [
          const Duration(minutes: 1),
          const Duration(minutes: 2),
        ]);
        expect(controller.opened, hasLength(1));
      },
    );

    test(
      'history matches an episode by number after a source reorders its catalog',
      () async {
        final dir = await Directory.systemTemp.createTemp('anibaka-resume');
        Hive.init(dir.path);
        await Hive.openBox<Map>(AppStorage.videoProgressBoxName);
        await Hive.openBox<List>(AppStorage.playHistoryBoxName);
        addTearDown(() async {
          await Hive.close();
          await dir.delete(recursive: true);
        });
        final original = PlaybackRequest(
          source: 'adapter-a',
          metadata: const {'bgmId': 42, 'id': 'a'},
        );
        await runtime.history.saveHistory(
          request: original,
          positionMs: 60000,
          durationMs: 1200000,
          bgmEpisodeSort: 9,
        );
        final reordered = PlaybackRequest(
          source: 'adapter-b',
          metadata: const {'bgmId': 42, 'id': 'b'},
          episodes: const [
            PlaybackEpisode(title: 'EP7', lines: ['seven']),
            PlaybackEpisode(title: 'EP9', lines: ['nine']),
          ],
        );
        final content = PlaybackContent(
          request: reordered,
          sources: runtime.sources,
          collections: runtime.collections,
          history: runtime.history,
          danmaku: runtime.danmaku,
        );
        addTearDown(content.dispose);
        Duration resumePosition() => runtime.history.getResumePosition(
          videoKey: content.videoKey,
          request: content.request,
          bgmId: 42,
          episodeNumber: content.currentBgmEpisodeSort,
        );
        expect(content.currPlayIndex, 1);
        expect(resumePosition(), const Duration(minutes: 1));
        content.request.select(0, 1);
        expect(resumePosition(), Duration.zero);
        await runtime.history.saveHistory(
          request: reordered,
          positionMs: 30000,
          durationMs: 1200000,
          bgmEpisodeSort: 7,
        );
        expect(
          runtime.history.getHistoryList().map((r) => r['episodeNumber']),
          [7, 9],
        );
      },
    );

    test('清空历史失败保留原记录，重试成功保留清空期间的新观看', () async {
      final box = await Hive.openBox<List>(
        AppStorage.playHistoryBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(box.close);
      await runtime.account.login(
        const TokenResponse('access'),
        const AppUser(id: 1, name: 'user', qq: '', sign: '', level: 0),
      );
      final old = {'id': 'old', 'index': 0};
      await box.putAll({
        'history': [old],
        'resume': [old],
      });
      var deletion = Completer<http.Response>();
      _recordRequestPaths((_) => deletion.future);
      final failed = expectLater(
        runtime.history.clearHistory(),
        throwsA(isA<ApiException>()),
      );
      deletion.complete(_jsonResponse({'code': 500}));
      await failed;
      expect(box.get('history'), [old]);
      expect(box.get('resume'), [old]);

      deletion = Completer<http.Response>();
      final clearing = runtime.history.clearHistory();
      final request = PlaybackRequest(
        source: 'adapter',
        metadata: {'id': 'new'},
      );
      await runtime.history.rememberEpisode(request: request);
      await runtime.history.saveHistory(
        request: request,
        positionMs: 30000,
        durationMs: 60000,
      );
      deletion.complete(_jsonResponse({'code': 0}));
      await clearing;
      for (final key in ['history', 'resume']) {
        expect(box.get(key)!.single['id'], 'new');
      }
    });

    test('可播放目录直接打开，倒序目录与弹幕请求使用同一个集号', () async {
      runtime.danmaku.clearCache();
      final paths = _recordRequestPaths((request) {
        expect(request.url.queryParameters['gv'], '42');
        expect(request.url.queryParameters['p'], '9');
        return _jsonResponse({'data': []});
      });
      final content = PlaybackContent(
        sources: runtime.sources,
        collections: runtime.collections,
        history: runtime.history,
        request: PlaybackRequest(
          source: 'internal',
          metadata: const {'id': 17, 'bgmId': 42},
          episodes: const [
            PlaybackEpisode(title: 'EP9', lines: ['line-a']),
            PlaybackEpisode(title: 'EP7', lines: ['line-b']),
            PlaybackEpisode(title: 'EP1.5', lines: ['special']),
          ],
        ),
      );
      addTearDown(content.dispose);
      expect(await content.prepareCatalog(), isTrue);
      expect(paths, isEmpty);
      content.bgmEpisodes = [
        {'id': 107, 'sort': 7, 'name': 'Seven'},
        {'id': 109, 'sort': 9, 'name_cn': '第九话'},
      ];
      expect(content.currentEpisodeInfo, (bgmEpisodeId: 109, title: '第九话'));
      expect(content.currentMediaInfo.episodeNumber, 9);
      await content.loadDanmaku();
      expect(paths, ['/danmu/list']);
      content.request.select(2);
      expect(content.currentEpisodeInfo, (bgmEpisodeId: null, title: 'EP1.5'));
      expect(content.currentMediaInfo.episodeNumber, isNull);
      expect(await content.loadDanmaku(), isEmpty);
      expect(paths, ['/danmu/list']);
    });

    test(
      'blank legacy lists fall back to videos; typed lists stay authoritative',
      () {
        final data = <String, dynamic>{
          'videoList': ['', 'ep1\$a', '   ', 'ep2\$b'],
        };

        expect(PlaybackEpisodeCatalog.countFrom(data), 2);
        expect(PlaybackEpisodeCatalog.episodesOf(data).last.title, 'ep2');
        data['videoList'] = [' ', 7];
        data['videos'] = 'ep3\$c';
        expect(PlaybackEpisodeCatalog.episodesOf(data).single.title, 'ep3');
        data['videoList'] = <PlaybackEpisode>[];
        expect(PlaybackEpisodeCatalog.episodesOf(data), isEmpty);
      },
    );

    test('playback keep-alive follows the active media lifecycle', () async {
      final sources = _PlaybackSources(runtime);
      addTearDown(sources.dispose);
      final service = PlaybackContent(
        sources: sources,
        collections: runtime.collections,
        history: runtime.history,
        danmaku: runtime.danmaku,
        request: PlaybackRequest(
          source: 'custom_fixture',
          episodes: const [
            PlaybackEpisode(title: 'Episode', lines: ['good']),
          ],
        ),
      );
      addTearDown(service.dispose);
      final adapter = sources.adapter;
      final first = await service.prepareMedia();
      final second = await service.prepareMedia();

      expect(adapter.starts, 2);
      expect(adapter.stops, 1);
      expect(adapter.lastMediaUrl, second.castUrl);

      service.stopKeepAlive(first.keepAlive!);
      expect(
        adapter.stops,
        1,
        reason: 'stale playback must not stop the new one',
      );

      service.stopKeepAlive(second.keepAlive!);
      expect(adapter.stops, 2);

      final started = Completer<void>();
      final release = Completer<void>();
      adapter.onStart = () {
        started.complete();
        return release.future;
      };
      final operation = SourceOperation();
      addTearDown(operation.close);
      final pending = operation.run(service.prepareMedia);
      await started.future;
      operation.cancel();
      await expectLater(pending, throwsA(isA<RequestCancelledException>()));
      expect(adapter.stops, 3);
      adapter.onStart = null;
      await service.prepareMedia();
      release.complete();
      await pumpEventQueue();
      expect(
        adapter.stops,
        3,
        reason: 'a cancelled open cannot stop its successor',
      );
    });
  });
}
