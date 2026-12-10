import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dlna_dart/dlna.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/download_task.dart';
import 'package:baka/models/token_response.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_progress.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/data/danmaku_repository.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/integrations/dlna_cast_controller.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/widgets/episode/episode_list_dialog.dart';
import 'package:baka/widgets/episode/episode_widgets.dart';
import 'package:baka/widgets/platform/windows/windows_episode_list.dart';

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

class _Renderer extends Fake implements DLNADevice {
  final urls = <String>[];
  var transport = 'PLAYING';
  String? positionReport;
  String? lastSeek;

  @override
  Future<String> setUrl(String url, {String title = '', Object? type}) async {
    urls.add(url);
    return '';
  }

  @override
  Future<String> play() async => transport = 'PLAYING';

  @override
  Future<String> position() async =>
      positionReport ?? (throw UnsupportedError('GetPositionInfo'));

  @override
  Future<String> seek(String target) async => lastSeek = target;

  @override
  Future<String> getTransportInfo() async =>
      '<CurrentTransportState>$transport</CurrentTransportState>';
}

class _PendingLocalPlayback extends PlaybackContent {
  _PendingLocalPlayback()
    : super(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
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
  Future<bool> prepareInitialPlayback() {
    preparation = SourceOperation.current!;
    return ready.future;
  }
}

class _PendingProgressHistory extends HistoryRepository {
  _PendingProgressHistory()
    : super(historyRepository.session, historyRepository.bangumi);

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> saveProgress(
    String key,
    Duration position, {
    required Duration duration,
    int? bgmId,
    int? episodeNumber,
  }) {
    started.complete();
    return release.future;
  }
}

class _DelayedOpenController extends PlaybackController {
  final firstStarted = Completer<void>();
  final finishFirst = Completer<void>();
  final opened = <({String url, Map<String, String>? headers})>[];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> open(
    String uri, {
    bool autoplay = true,
    Map<String, String>? httpHeaders,
    Duration? start,
  }) async {
    opened.add((url: uri, headers: httpHeaders));
    if (opened.length == 1) {
      firstStarted.complete();
      await finishFirst.future;
    }
  }
}

class _DownloadQueue extends DownloadService {
  final batch = <DownloadTask>[];
  @override
  Future<void> init() async {}
  @override
  int addTasks(Iterable<DownloadTask> newTasks) {
    final previous = batch.length;
    batch.addAll(newTasks);
    return batch.length - previous;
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
  }

  @override
  void stopPlaybackKeepAlive() {
    stops++;
  }
}

class _PendingDanmakuClient extends http.BaseClient {
  final started = Completer<void>();
  int requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request.url.path, '/danmu/list');
    requests++;
    if (!started.isCompleted) started.complete();
    await (request as http.AbortableRequest).abortTrigger;
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'skip matching requires one main episode and preserves decimal numbers',
    () {
      final episodes = <Map<String, dynamic>>[
        {'id': 1, 'type': 1, 'sort': 2.5},
        {'id': 2, 'type': 0, 'sort': 2.5},
        {'id': 3, 'type': 0, 'sort': 3},
      ];
      expect(matchSkipEpisode('EP 2.5', episodes), 2);
      expect(matchSkipEpisode('第3话', episodes), 3);
      expect(matchSkipEpisode('第三话', episodes), isNull);
      episodes.add({'id': 4, 'type': 0, 'sort': 2.5});
      expect(matchSkipEpisode('2.5', episodes), isNull);
    },
  );

  testWidgets('选集保留半集和副标题中的数字与汉字', (tester) async {
    for (final title in ['第9集 回到2049', '9.5', '倒数第3回']) {
      await tester.pumpWidget(
        MaterialApp(home: EpisodeItem(number: 9, rawTitle: title)),
      );
      expect(find.text(title), findsOneWidget);
      expect(find.text('09'), findsOneWidget);
    }
    await tester.pumpWidget(
      const MaterialApp(home: EpisodeItem(number: 9, rawTitle: '第09话')),
    );
    expect(find.text('第09话'), findsNothing);
    expect(find.text('09'), findsOneWidget);
  });

  group('content', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      configurePlaybackServices();
    });
    test(
      'closing the session cancels a pending initial open and ignores its result',
      () async {
        final content = _PendingLocalPlayback();
        final controller = PlaybackController();
        final party = WatchPartyService(session: historyRepository.session);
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
        final closing = session.dispose();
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

    test(
      'switching during a WebDAV open keeps headers and ignores the old completion',
      () async {
        const headers = {'Authorization': 'fixture'};
        final content = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest(
            source: '_local',
            httpHeaders: headers,
            episodes: const [
              PlaybackEpisode(title: 'EP1', lines: ['https://dav.test/1.mp4']),
              PlaybackEpisode(title: 'EP2', lines: ['https://dav.test/2.mp4']),
            ],
          ),
        );
        final controller = _DelayedOpenController();
        final party = WatchPartyService(session: historyRepository.session);
        addTearDown(party.dispose);
        final session = PlaybackSession(
          content: content,
          controller: controller,
          party: party,
          onNotice: (message, {isError = false}) => fail(message),
        );
        addTearDown(session.dispose);
        session.start(autoMatch: false);
        await controller.firstStarted.future;
        await session.switchEpisode(1);
        controller.finishFirst.complete();
        await pumpEventQueue();
        expect(controller.opened.map((media) => media.url), [
          'https://dav.test/1.mp4',
          'https://dav.test/2.mp4',
        ]);
        expect(controller.opened.map((media) => media.headers), [
          headers,
          headers,
        ]);
        expect(
          controller.mediaInfo.value.episode,
          content.currentMediaInfo.episode,
        );
        expect(content.currPlayIndex, 1);
        expect(session.hasOpenedMedia, isTrue);
        expect(session.hasNextEpisode, isFalse);
        expect(session.castUrl, isEmpty);
        expect(session.failure, isNull);
      },
    );

    test(
      'closing during an episode change drains the previous progress write',
      () async {
        final history = _PendingProgressHistory();
        final controller = _DelayedOpenController()..finishFirst.complete();
        final party = WatchPartyService(session: history.session);
        addTearDown(party.dispose);
        final session = PlaybackSession(
          content: PlaybackContent(
            sources: sourceRepository,
            collections: collections,
            history: history,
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
          position: Duration(minutes: 2),
          duration: Duration(minutes: 20),
          buffered: Duration.zero,
        );
        final switching = session.switchEpisode(1);
        await history.started.future;
        var closed = false;
        final closing = session.dispose().then((_) => closed = true);
        await pumpEventQueue();
        expect(closed, isFalse);
        history.release.complete();
        await switching;
        await closing;
        expect(controller.opened, hasLength(1));
      },
    );

    test(
      'clearing history discards an older read and orders the next sync after deletion',
      () async {
        await Hive.openBox<List>(
          AppStorage.playHistoryBoxName,
          bytes: Uint8List(0),
        );
        addTearDown(Hive.close);
        await historyRepository.session.login(
          const TokenResponse('access'),
          const AppUser(id: 1, name: 'user', qq: '', sign: '', level: 0),
        );
        final old = Completer<http.Response>();
        final deletion = Completer<http.Response>();
        final reading = Completer<void>();
        final deleting = Completer<void>();
        final paths = _recordRequestPaths((request) {
          if (request.method == 'DELETE') {
            deleting.complete();
            return deletion.future;
          }
          if (!reading.isCompleted) {
            reading.complete();
            return old.future;
          }
          return _jsonResponse({
            'code': 0,
            'data': {'list': []},
          });
        });
        final stale = historyRepository.syncRemoteToLocal();
        await reading.future;
        final clear = historyRepository.clearHistory();
        await deleting.future;
        final next = historyRepository.syncRemoteToLocal();
        old.complete(
          _jsonResponse({
            'code': 0,
            'data': {
              'list': [
                {
                  'video_id': 1,
                  'video_title': 'Old',
                  'play_progress': 30,
                  'video_duration': 60,
                },
              ],
            },
          }),
        );
        await stale;
        expect(historyRepository.getHistoryList(), isEmpty);
        expect(paths, hasLength(2));
        deletion.complete(_jsonResponse({'code': 0}));
        await Future.wait([clear, next]);
        expect(paths, [
          '/api/v1/play-history',
          '/api/v1/play-history-clear',
          '/api/v1/play-history',
        ]);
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
        await historyRepository.saveHistory(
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
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
        );
        addTearDown(content.dispose);
        Duration resumePosition() => historyRepository.getResumePosition(
          videoKey: content.videoKey,
          request: content.request,
          bgmId: 42,
          episodeNumber: content.currentBgmEpisodeSort,
        );
        expect(content.currPlayIndex, 1);
        expect(resumePosition(), const Duration(minutes: 1));
        content.applySelection((episodeIndex: 0, lineIndex: 1));
        expect(resumePosition(), Duration.zero);
        await historyRepository.saveHistory(
          request: reordered,
          positionMs: 30000,
          durationMs: 1200000,
          bgmEpisodeSort: 7,
        );
        expect(
          historyRepository.getHistoryList().map((r) => r['episodeNumber']),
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
      await historyRepository.session.login(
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
        historyRepository.clearHistory(),
        throwsA(isA<ApiException>()),
      );
      deletion.complete(_jsonResponse({'code': 500}));
      await failed;
      expect(box.get('history'), [old]);
      expect(box.get('resume'), [old]);

      deletion = Completer<http.Response>();
      final clearing = historyRepository.clearHistory();
      final request = PlaybackRequest(
        source: 'adapter',
        metadata: {'id': 'new'},
      );
      await historyRepository.rememberEpisode(request: request);
      await historyRepository.saveHistory(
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

    test('选择删除仅提交所选作品的云端记录 ID，失败可重试', () async {
      final box = await Hive.openBox<List>(
        AppStorage.playHistoryBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(box.close);
      await historyRepository.session.login(
        const TokenResponse('access'),
        const AppUser(id: 1, name: 'user', qq: '', sign: '', level: 0),
      );
      final selected = {
        'id': 'adapter-id',
        'source': 'a',
        'title': 'Show',
        'index': 1,
      };
      final other = {'id': 'other', 'bgmId': 84, 'title': 'Show', 'index': 0};
      final known = {...selected, 'bgmId': 42, 'index': 0};
      await box.putAll({
        'history': [selected, known, other],
        'resume': [known, other],
      });
      final rows = [
        for (final (id, bgm, ep) in [(111, 42, 1), (222, 42, 2), (333, 84, 1)])
          {
            'id': id,
            'bgm_id': bgm,
            'video_id': bgm,
            'video_title': 'Show',
            'episode_id': ep,
            'play_progress': 30,
            'video_duration': 60,
          },
      ];
      var fail = true;
      _recordRequestPaths((request) {
        if (request.method == 'GET') {
          return _jsonResponse({
            'code': 0,
            'data': {'list': rows},
          });
        }
        expect(request.url.path, '/api/v1/play-history/batch-delete');
        expect(jsonDecode(request.body)['ids'], unorderedEquals([111, 222]));
        return _jsonResponse(
          fail
              ? {'code': 500}
              : {
                  'code': 0,
                  'data': {'count': 2},
                },
        );
      });
      final selection = historyRepository.getHistoryList().take(2).toList();
      await expectLater(
        historyRepository.deleteHistory(selection),
        throwsA(isA<ApiException>()),
      );
      expect(box.get('history'), hasLength(3));
      fail = false;
      await historyRepository.deleteHistory(selection);
      expect(box.get('history'), [other]);
      expect(box.get('resume'), [other]);
    });

    test(
      'finished history advances in episode order and stops at the finale',
      () {
        for (final (last, expected) in [(7, 'nine'), (10, 'ten')]) {
          final content = PlaybackContent(
            request: PlaybackRequest.fromHistory({
              'source': 'bgm',
              'bgmId': 42,
              'index': 6,
              'episodeNumber': last,
            }).copyWith(metadataUpdates: {'resumeNextEpisode': true}),
            sources: sourceRepository,
            collections: collections,
            history: historyRepository,
          );
          addTearDown(content.dispose);
          content.adoptPlaybackRequest(
            PlaybackRequest(
              source: 'test',
              episodeIndex: 1,
              episodes: const [
                PlaybackEpisode(title: 'EP10', lines: ['ten']),
                PlaybackEpisode(title: 'EP7', lines: ['seven']),
                PlaybackEpisode(title: 'EP9', lines: ['nine']),
              ],
            ),
          );
          expect(content.currentEpisodeId, expected);
        }
      },
    );

    test('短片确实播完也记历史，续播起点前只接受明确的跳转', () async {
      await Hive.openBox<List>(
        AppStorage.playHistoryBoxName,
        bytes: Uint8List(0),
      );
      await Hive.openBox<Map>(
        AppStorage.videoProgressBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final request = PlaybackRequest(
        source: 'internal',
        metadata: const {'id': 5},
      );
      final progress = PlaybackProgress(
        history: historyRepository,
        request: request,
        videoKey: '5_0_1',
        nsfw: false,
        start: const Duration(seconds: 8),
      );
      const timeline = (
        position: Duration.zero,
        buffered: Duration.zero,
        duration: Duration(seconds: 8),
      );
      await progress.save(
        timeline.copyWith(position: const Duration(milliseconds: 7500)),
        rememberPosition: true,
      );
      expect(AppStorage.videoProgressBox.get('5_0_1'), isNull);
      await progress.save(
        timeline.copyWith(position: timeline.duration),
        rememberPosition: true,
      );
      expect(historyRepository.getHistoryList().single['isFinished'], isTrue);
      await progress.save(timeline, rememberPosition: true, seeked: true);
      expect(historyRepository.getHistoryList().single['position'], 0);
    });

    test('不同源未绑定的同名同编号作品分别保留续播选集', () async {
      await Hive.openBox<List>(
        AppStorage.playHistoryBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final a = PlaybackRequest(
        source: 'a',
        episodeIndex: 3,
        lineIndex: 2,
        metadata: {'id': 1, 'title': 'Show'},
      );
      final b = PlaybackRequest(source: 'b', metadata: a.metadata);
      await historyRepository.rememberEpisode(request: a, episodeNumber: 4);
      expect(historyRepository.getResumeSelection(b), isNull);
      await historyRepository.rememberEpisode(request: b);
      expect(historyRepository.getResumeSelection(a)?.lineIndex, 2);
      expect(historyRepository.getResumeSelection(b)?.episodeIndex, 0);
      await AppStorage.playHistoryBox.delete('resume');
      expect(historyRepository.getResumeSelection(a), isNull);
    });

    test('leaving playback cancels danmaku without a network notice', () async {
      danmakuRepository.clearCache();
      final client = _PendingDanmakuClient();
      addTearDown(client.close);
      var notices = 0;
      apiTransport = ApiTransport(
        session: apiTransport.session,
        client: client,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        onError: (_) => notices++,
      );
      final content = PlaybackContent(
        request: PlaybackRequest.fromMap({
          'source': 'bgm',
          'bgmId': 42,
          'title': 'Pending episode',
          'episodeNumber': 1,
        }),
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
      );
      addTearDown(content.dispose);
      final assertion = expectLater(
        content.fetchDanmakuData(),
        throwsA(isA<http.RequestAbortedException>()),
      );
      await client.started.future;
      await content.dispose();
      await assertion;
      expect(notices, 0);
      expect(client.requests, 1);
      expect(danmakuRepository.cacheSize.items, 0);
    });

    test(
      'session owns selection and metadata without mutating the handoff',
      () async {
        final legacy = <String, dynamic>{
          'source': '_local',
          'title': 'One',
          'videoList': ['First\$first.mp4', 'Second\$second.mp4'],
          'currPlayIndex': 0,
          'currUrl': 1,
        };
        final handoff = PlaybackRequest.fromMap(legacy);
        final content = PlaybackContent(
          request: handoff,
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
        );
        addTearDown(content.dispose);
        content.applySelection((episodeIndex: 1, lineIndex: 1));
        expect(content.currPlayIndex, 1);
        expect(handoff.episodeIndex, 0);
        expect(legacy['currPlayIndex'], 0);
        expect(
          () => content.data['title'] = 'mutation',
          throwsUnsupportedError,
        );
        final projection = content.detailData;
        expect(projection.containsKey('videoList'), isFalse);
        expect(projection['title'], 'One');
        // Rebuilds see the same read-only item until its inputs change.
        expect(identical(content.detailData, projection), isTrue);
        expect(() => projection['title'] = 'view', throwsUnsupportedError);
        expect(identical(content.request.episodes, handoff.episodes), isTrue);
        expect(identical(content.data, handoff.metadata), isTrue);
        expect(content.title, 'One');
        content.adoptPlaybackRequest(
          PlaybackRequest(
            source: '_local',
            metadata: const {'title': 'Two'},
            episodes: const [
              PlaybackEpisode(title: 'New', lines: ['new.mp4']),
            ],
          ),
        );
        expect(content.localFilePath, 'new.mp4');
        expect(content.title, 'Two');
        expect(content.request.prefetched, isNull);
      },
    );
    testWidgets('投屏按集号续播，缺集时跳到下一部可播剧集', (tester) async {
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: '_local',
          episodeIndex: 1,
          episodes: const [
            PlaybackEpisode(title: 'EP3', lines: ['three']),
            PlaybackEpisode(title: 'EP1', lines: ['one']),
          ],
        ),
      );
      final changed = <int>[];
      final cast = DlnaCastController(content, onEpisodeChanged: changed.add);
      cast.addListener(() {}); // 投屏面板打开时也会读取可选的播放进度。
      final renderer = _Renderer();
      await cast.select(renderer, 'one');
      await tester.pump();
      renderer.transport = 'STOPPED';
      await tester.pump(const Duration(seconds: 2));
      expect(renderer.urls, ['one', 'three']);
      expect(changed, [0]);
      renderer.transport = 'STOPPED';
      await tester.pump(const Duration(seconds: 2));
      expect(cast.state, DlnaCastState.finished);
      cast.dispose();
      await content.dispose();
    });

    testWidgets('投屏保留小数秒，进度缺报或损坏时仍能更新传输状态', (tester) async {
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: '_local',
          episodes: const [
            PlaybackEpisode(title: 'EP1', lines: ['one']),
          ],
        ),
      );
      final cast = DlnaCastController(content, onEpisodeChanged: (_) {});
      addTearDown(content.dispose);
      cast.addListener(() {});
      final renderer = _Renderer()
        ..positionReport =
            '<u:GetPositionInfoResponse xmlns:u="urn:upnp">'
            '<u:RelTime>0:00:03.125</u:RelTime><TrackDuration>1:02:03</TrackDuration>'
            '</u:GetPositionInfoResponse>';
      await cast.select(renderer, 'one');
      await tester.pump();
      const progress = (
        Duration(milliseconds: 3125),
        Duration(hours: 1, minutes: 2, seconds: 3),
      );
      expect(cast.progress.value, progress);
      for (final report in ['<RelTime>NOT_IMPLEMENTED</RelTime>', '<broken>']) {
        renderer.positionReport = report;
        renderer.transport = 'PAUSED_PLAYBACK';
        await tester.pump(const Duration(seconds: 2));
        expect(cast.progress.value, progress);
        expect(cast.state, DlnaCastState.paused);
      }
      await cast.seek(const Duration(hours: 100, minutes: 2, seconds: 3));
      expect(renderer.lastSeek, '100:02:03');
      cast.dispose();
    });

    testWidgets('侧栏保留空剧照结果，切换稀疏线路时使用原始编号', (tester) async {
      final requested = _recordRequestPaths(
        (_) => _jsonResponse(const {'code': 200, 'data': null}),
      );
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: 'internal',
          metadata: const {'id': 17, 'bgmId': 14299},
          sourceNames: const ['首选', '空', '  '],
          episodes: const [
            PlaybackEpisode(title: 'EP7', lines: ['a', '', 'b']),
          ],
        ),
      );
      final follow = ValueNotifier<CollectionStatus?>(null);
      final danmaku = DanmakuController();
      addTearDown(content.dispose);
      addTearDown(follow.dispose);
      addTearDown(danmaku.dispose);
      final selected = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WindowsEpisodeList(
              content: content,
              onEpisodeSelected: (_) {},
              onUrlChanged: selected.add,
              followNotifier: follow,
              danmakuController: danmaku,
              onDetailTap: () {},
              onDownloadPressed: () {},
              onFollowPressed: () {},
              onSourceTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      content.history.revision.value++;
      await tester.pumpAndSettle();
      expect(requested, ['/api/v1/anime/episode/stills']);
      expect(find.text('空'), findsNothing);
      await tester.tap(find.text('首选'));
      await tester.tap(find.text('线路 3'));
      expect(selected, [3]);
    });

    testWidgets('手机倒序选集与展开面板按真实集号共用剧照，点击仍选择片源下标', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final requested = <String>[];
      _recordRequestPaths((request) {
        final episode = request.url.queryParameters['ep']!;
        requested.add(episode);
        return _jsonResponse({
          'code': 200,
          'data': episode == '7'
              ? {'still_thumb': 'https://example.test/seven.jpg'}
              : null,
        });
      });
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: 'internal',
          metadata: const {'bgmId': 891237},
          episodes: const [
            PlaybackEpisode(title: 'EP9', lines: ['nine']),
            PlaybackEpisode(title: 'EP7', lines: ['seven']),
            PlaybackEpisode(title: 'SP', lines: ['extra']),
          ],
        ),
      );
      addTearDown(content.dispose);
      int? selected, marked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => CustomScrollView(
                slivers: [
                  buildEpisodeList(
                    content: content,
                    wide: false,
                    ascending: false,
                    onEpisodeChanged: (i) => selected = i,
                    onMark: (i) => marked = i,
                  ),
                  SliverToBoxAdapter(
                    child: TextButton(
                      onPressed: () async {
                        selected = await showEpisodeListDialog(
                          context: context,
                          content: content,
                        );
                      },
                      child: const Text('展开选集'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requested, unorderedEquals(['7', '9']));
      final seven = find.widgetWithText(EpisodeStillCard, 'EP7');
      final image = find.descendant(
        of: seven,
        matching: find.byType(CachedNetworkImage),
      );
      expect(
        tester.widget<CachedNetworkImage>(image.first).imageUrl,
        'https://example.test/seven.jpg',
      );
      await tester.longPress(seven);
      await tester.tap(seven);
      expect(marked, 1);
      expect(selected, 1);
      await tester.tap(find.text('展开选集'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('EP9'),
        ),
      );
      await tester.pumpAndSettle();
      expect(selected, 0);
      // A missing still can become available later; only hits are cached.
      expect(requested, unorderedEquals(['7', '9', '9']));
    });

    testWidgets('缓存面板关闭、播放页换源退出后仍按提交时的线路入队', (tester) async {
      final queue = _DownloadQueue();
      downloads = queue;
      addTearDown(queue.dispose);
      final gate = Completer<void>();
      _recordRequestPaths((r) async {
        await gate.future;
        return _jsonResponse({
          'code': 200,
          'data': {
            'url': 'https://cdn.test/${r.url.queryParameters['url']}.mp4',
          },
        });
      });
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: 'internal',
          lineIndex: 2,
          metadata: const {'bgmId': 42, 'id': 17, 'title': '原番剧'},
          episodes: const [
            PlaybackEpisode(title: 'EP9', lines: ['a', 'b']),
            PlaybackEpisode(title: 'EP7', lines: ['c', 'd']),
            PlaybackEpisode(title: 'EP8', lines: ['e', 'f']),
          ],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEpisodeListDialog(
                  context: context,
                  content: content,
                  startInDownloadMode: true,
                ),
                child: const Text('打开缓存'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('开始缓存 (3)'), findsOneWidget);
      await tester.tap(find.text('EP8'));
      await tester.pump();
      await tester.tap(find.text('开始缓存 (2)'));
      await tester.pumpAndSettle();
      expect(find.text('取消全选'), findsNothing);
      content.applySelection((episodeIndex: 0, lineIndex: 1));
      content.adoptPlaybackRequest(PlaybackRequest(source: '_local'));
      await content.dispose();
      gate.complete();
      await tester.pumpAndSettle();
      expect(queue.batch.map((t) => (t.id, t.url, t.episodeNumber)), [
        ('internal_17_1', 'https://cdn.test/b.mp4', 9),
        ('internal_17_2', 'https://cdn.test/d.mp4', 7),
      ]);
    });

    test('Bangumi subject ids are never queried as post ids', () async {
      final requested = _recordRequestPaths(
        (_) => _jsonResponse(const {'code': 200, 'data': null}),
      );
      final service = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest.fromMap(<String, dynamic>{
          'source': 'bgm',
          'id': 1773,
          'bgmId': 1773,
          'title': '示例番剧',
        }),
      );
      addTearDown(service.dispose);

      await service.prepareInitialPlayback();

      expect(requested, isEmpty, reason: 'BGM 条目 id 不是贴文 id');
      expect(service.validPostId, isNull);
      expect(service.videoList, isEmpty);
    });

    test('site posts still load their catalog from the post detail', () async {
      final requested = _recordRequestPaths((request) {
        final data = request.url.path == '/post/42'
            ? <String, dynamic>{
                'id': 42,
                'title': '站点贴文',
                'videos': r'01. 正片$line-a',
              }
            : null;
        return _jsonResponse({'code': 200, 'data': data});
      });
      final service = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest.fromMap(<String, dynamic>{
          'id': 42,
          'title': '加载中...',
        }),
      );
      addTearDown(service.dispose);

      await service.prepareInitialPlayback();

      expect(requested, contains('/post/42'));
      expect(service.validPostId, 42);
      expect(service.title, '站点贴文');
      expect(service.videoList, hasLength(1));
      expect(service.videoList.single.lines, ['line-a']);
    });

    test('可播放目录直接打开，倒序目录与弹幕请求使用同一个集号', () async {
      danmakuRepository.clearCache();
      final paths = _recordRequestPaths((request) {
        expect(request.url.queryParameters['gv'], '42');
        expect(request.url.queryParameters['p'], '9');
        return _jsonResponse({'data': []});
      });
      final content = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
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
      expect(await content.prepareInitialPlayback(), isTrue);
      expect(paths, isEmpty);
      content.bgmEpisodes = [
        {'id': 107, 'sort': 7, 'name': 'Seven'},
        {'id': 109, 'sort': 9, 'name_cn': '第九话'},
      ];
      expect(content.currentEpisodeInfo, (bgmEpisodeId: 109, title: '第九话'));
      expect(content.currentMediaInfo.episodeNumber, 9);
      await content.fetchDanmakuData();
      expect(paths, ['/danmu/list']);
      content.applySelection(content.normalizeSelection(2));
      expect(content.currentEpisodeInfo, (bgmEpisodeId: null, title: 'EP1.5'));
      expect(content.currentMediaInfo.episodeNumber, isNull);
      expect(await content.fetchDanmakuData(), isEmpty);
      expect(paths, ['/danmu/list']);
    });

    test(
      'local serialized catalog keeps every episode after loading',
      () async {
        final content = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap({
            'source': '_local',
            'localFilePath': 'first.mp4',
            'videoList': ['First\$first.mp4', 'Second\$second.mp4'],
            'currPlayIndex': 1,
          }),
        );
        addTearDown(content.dispose);
        await content.prepareInitialPlayback();
        expect(content.videoList, hasLength(2));
        expect(content.localFilePath, 'second.mp4');
      },
    );
    test(
      'local danmaku uses explicit file then sidecar, including remote media',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'player-danmaku-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final video = '${directory.path}${Platform.pathSeparator}episode.mp4';
        final explicit = File(
          '${directory.path}${Platform.pathSeparator}explicit.json',
        );
        final sidecar = File('${video}_danmaku.json');
        await explicit.writeAsString('[{"p":"1,1,16777215","m":"explicit"}]');
        await sidecar.writeAsString('[{"p":"2,1,16777215","m":"sidecar"}]');
        final data = <String, dynamic>{
          'source': '_local',
          'localFilePath': video,
          'danmakuPath': explicit.path,
        };
        final content = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap(data),
        );
        addTearDown(content.dispose);
        expect((await content.fetchDanmakuData()).single.text, 'explicit');
        content.adoptPlaybackRequest(
          PlaybackRequest.fromMap({
            ...data,
            'localFilePath': 'https://example.test/episode.mp4',
          }),
        );
        expect((await content.fetchDanmakuData()).single.text, 'explicit');
        await explicit.delete();
        expect(await content.fetchDanmakuData(), isEmpty);
        content.adoptPlaybackRequest(PlaybackRequest.fromMap(data));
        expect((await content.fetchDanmakuData()).single.text, 'sidecar');
        await sidecar.delete();
        expect(await content.fetchDanmakuData(), isEmpty);
      },
    );
    test(
      'prefetched media is reused and invalidated by selection and source',
      () async {
        const episodes = [
          PlaybackEpisode(title: 'Episode', lines: ['first', 'second']),
        ];
        final request = PlaybackRequest(
          source: 'fixture',
          episodes: episodes,
          metadata: {'title': 'Example'},
        );
        request.storePrefetched(
          episodeIndex: 0,
          lineIndex: 1,
          episodeId: 'first',
          media: (
            url: 'https://fixture.test/prefetched.mp4',
            httpHeaders: const {'Referer': 'https://fixture.test'},
          ),
        );
        final service = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: request,
        );
        final adapter = _KeepAliveAdapter();
        final media = await service.resolveAdapterPlaybackMedia(adapter);
        expect(media.url, 'https://fixture.test/prefetched.mp4');
        expect(media.httpHeaders['Referer'], 'https://fixture.test');
        service.applySelection((episodeIndex: 0, lineIndex: 2));
        expect(service.request.prefetched, isNull);
        request.storePrefetched(
          episodeIndex: 0,
          lineIndex: 2,
          episodeId: 'second',
          media: (
            url: 'https://fixture.test/prefetched.mp4',
            httpHeaders: const {},
          ),
        );
        service.adoptPlaybackRequest(
          PlaybackRequest(source: 'another', episodes: episodes),
        );
        expect(service.request.prefetched, isNull);
      },
    );

    test(
      'player service keeps typed episodes and clamps line selection',
      () async {
        final data = <String, Object>{
          'source': 'internal',
          'videos': '01. 正片\$line-a\n1 正片\$line-b\n02. 正片\$line-c',
        };
        final service = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap(data),
        );
        await service.prepareInitialPlayback();
        final episodes = service.videoList;

        expect(episodes, hasLength(2));
        expect(episodes.first.title, '01. 正片');
        expect(episodes.first.lines, ['line-a', 'line-b']);
        expect(episodes.last.lines, ['line-c']);
        expect(PlaybackEpisodeCatalog.countFrom(data), episodes.length);
        service.applySelection(service.normalizeSelection(99, 9));
        expect(service.currPlayIndex, 1);
        expect(service.currUrl, 1);
        expect(service.currentVideoItem, isA<PlaybackEpisode>());
      },
    );

    test('line switch changes typed selection without reparsing data', () {
      final service = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest(
          source: 'internal',
          episodes: const [
            PlaybackEpisode(title: '第一集', lines: ['a', 'b']),
            PlaybackEpisode(title: '第二集', lines: ['c']),
          ],
        ),
      );

      service.applySelection(service.normalizeSelection(0, 2));
      expect(service.currentEpisodeId, 'b');
      // 同集同线路的归一化结果与当前状态相同，调用方据此判等即可跳过切换
      final repeated = service.normalizeSelection(0, 2);
      expect(repeated.episodeIndex, service.currPlayIndex);
      expect(repeated.lineIndex, service.currUrl);
      service.applySelection(service.normalizeSelection(1, 2));
      expect(service.currUrl, 1);
      expect(service.currentEpisodeId, 'c');
    });

    test('legacy catalog parses line selection and skips blank entries', () {
      final data = <String, dynamic>{
        'videos': 'ep1\$a1\$a2\nep2\$first\$second\$third\n\nep3\$c1',
      };

      expect(PlaybackEpisodeCatalog.countFrom(data), 3);

      final episodes = PlaybackEpisodeCatalog.episodesOf(data);
      expect(episodes, hasLength(3));
      final episode = episodes[1];
      expect(episode.title, 'ep2');
      expect(episode.lines, ['first', 'second', 'third']);
      expect(episode.lineAt(1), 'first');
      expect(episode.lineAt(2), 'second');
      expect(episode.lineAt(3), 'third');
      expect(episode.lineAt(4), isNull);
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

    test('混合目录保留半集、空线路和原始的只读线路列表', () {
      const first = PlaybackEpisode(title: '01. 正片', lines: ['a']);
      final data = {
        'videoList': [first, r'1 正片$$b$', r'1.5 正片$c', r'2 正片$d'],
      };
      final episodes = PlaybackEpisodeCatalog.episodesOf(data);
      expect(episodes.map((ep) => ep.lines), [
        ['a', '', 'b', ''],
        ['c'],
        ['d'],
      ]);
      expect(PlaybackEpisodeCatalog.countFrom(data), 3);
      expect(first.lines, ['a']);
      expect(
        PlaybackEpisodeCatalog.episodesOf({'videoList': episodes}),
        same(episodes),
      );
    });

    test('playback keep-alive follows the active media lifecycle', () async {
      final service = PlaybackContent(
        sources: sourceRepository,
        collections: collections,
        history: historyRepository,
        request: PlaybackRequest.fromMap(<String, Object>{
          'source': 'internal',
        }),
      );
      final adapter = _KeepAliveAdapter();

      final first = await service.startAdapterPlaybackKeepAlive(
        adapter,
        'https://example.com/first.m3u8',
      );
      final second = await service.startAdapterPlaybackKeepAlive(
        adapter,
        'https://example.com/second.m3u8',
      );

      expect(adapter.starts, 2);
      expect(adapter.stops, 1);
      expect(adapter.lastMediaUrl, 'https://example.com/second.m3u8');

      service.stopAdapterPlaybackKeepAlive(first);
      expect(
        adapter.stops,
        1,
        reason: 'stale playback must not stop the new one',
      );

      service.stopAdapterPlaybackKeepAlive(second);
      expect(adapter.stops, 2);
      service.dispose();
    });

    test(
      'resolving a failed line preserves the selection for recovery',
      () async {
        final service = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest(
            source: 'internal',
            episodes: const [
              PlaybackEpisode(title: 'Episode', lines: ['blocked', 'good']),
            ],
          ),
        );

        final media = await service.resolveAdapterPlaybackMedia(
          _KeepAliveAdapter(),
        );

        expect(media.url, isEmpty);
        expect(service.currUrl, 1);
        service.applySelection(service.normalizeSelection(0, 2));
        final next = await service.resolveAdapterPlaybackMedia(
          _KeepAliveAdapter(),
        );
        expect(next.url, 'https://example.com/good.mp4');
        service.dispose();
      },
    );

    test(
      'local source preserves multi-episode videoList and updates selection',
      () async {
        final episodes = [
          const PlaybackEpisode(
            title: '第 01 话',
            lines: ['https://dav.test/ep01.mp4'],
          ),
          const PlaybackEpisode(
            title: '第 02 话',
            lines: ['https://dav.test/ep02.mp4'],
          ),
          const PlaybackEpisode(
            title: '第 03 话',
            lines: ['https://dav.test/ep03.mp4'],
          ),
        ];

        final service = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap(<String, Object>{
            'source': '_local',
            'title': '测试番剧',
            'videoList': episodes,
            'currPlayIndex': 1,
          }),
        );

        await service.prepareInitialPlayback();

        expect(service.isLocalSource, isTrue);
        expect(service.videoList, hasLength(3));
        expect(service.currPlayIndex, 1);
        expect(service.currentEpisodeTitle, '第 02 话');
        expect(service.localFilePath, 'https://dav.test/ep02.mp4');
        expect(await service.resolveEpisodeUrl(2), 'https://dav.test/ep03.mp4');

        service.applySelection(service.normalizeSelection(2, 1));
        expect(service.currPlayIndex, 2);
        expect(service.currentEpisodeTitle, '第 03 话');
        expect(service.localFilePath, 'https://dav.test/ep03.mp4');
      },
    );
  });
}
