import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/page.dart';
import 'package:baka/pages/library/library_page.dart';
import 'package:baka/widgets/anime_detail/anime_detail_placeholder.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/playback/history_repository.dart';
import 'package:baka/widgets/platform/windows/windows_continue_watching.dart';
import 'package:baka/widgets/platform/tv/tv_my_page.dart';
import 'package:baka/widgets/platform/tv/tv_favorites_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' show Get, Inst;
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CollectionsApi extends BangumiApi {
  int pageDownloads = 0;
  @override
  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) async {
    pageDownloads++;
    return {
      for (var i = 1; i <= 100; i++)
        i: AnimeCollection(bgmId: i, status: 3, bgmTitle: 'Show $i'),
    };
  }
}

class _OfflinePutApi extends BangumiApi {
  _OfflinePutApi(this.remote);

  final AnimeCollection remote;
  final owners = <String>[];
  var detailReads = 0;

  @override
  Future<BangumiAccount> getMe(
    String token, {
    Future<void>? abortTrigger,
  }) async => BangumiAccount(username: token, nickname: token);

  @override
  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) async {
    owners.add(username);
    return {remote.bgmId!: remote};
  }

  @override
  Future<AnimeCollection?> getCollection(String token, int subjectId) async {
    detailReads++;
    return remote;
  }

  @override
  Future<void> putCollection(
    String token,
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    throw StateError('bangumi offline');
  }
}

class _LoadingCollections extends CollectionRepository {
  _LoadingCollections(super.session, super.bangumi);

  final response = Completer<PageData<AnimeCollection>>();
  int listRequests = 0;

  @override
  Future<PageData<AnimeCollection>> getList({
    int page = 1,
    int pageSize = 20,
    int? status,
  }) {
    listRequests++;
    return response.future;
  }
}

class _SampleHistory extends HistoryRepository {
  _SampleHistory(super.session, super.bangumi, this.records);
  final List<HistoryRecord> records;
  @override
  List<HistoryRecord> getHistoryList() {
    reads++;
    return records;
  }

  int reads = 0;
}

class _EmptyCollectionsApi extends BangumiApi {
  _EmptyCollectionsApi({this.unreachable = false});
  final bool unreachable;

  @override
  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) async => const {};

  @override
  Future<AnimeCollection?> getCollection(String token, int subjectId) async {
    if (unreachable) throw const BangumiSyncException('offline');
    return null;
  }

  @override
  Future<void> putCollection(
    String token,
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {}
}

class _SlowCollectionsApi extends _EmptyCollectionsApi {
  final requested = Completer<void>();
  final response = Completer<Map<int, AnimeCollection>>();

  @override
  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) {
    if (!requested.isCompleted) requested.complete();
    return response.future;
  }
}

class _FlakyApi extends _EmptyCollectionsApi {
  bool offline = true;
  final rejected = <int>{};
  final pushed = <int>[];

  @override
  Future<void> putCollection(
    String token,
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    final bgmId = collection.bgmId!;
    if (offline) throw StateError('bangumi offline');
    if (rejected.contains(bgmId)) {
      throw const BangumiSyncException('not found', statusCode: 404);
    }
    pushed.add(bgmId);
  }
}

Future<void> _navigateAwayAndBack(WidgetTester tester) async {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  final route = MaterialPageRoute<void>(
    builder: (_) => const Scaffold(body: Text('Next')),
  );
  unawaited(navigator.push(route));
  await tester.pump();
  await tester.pump(route.transitionDuration);
  expect(tester.takeException(), isNull);
  navigator.pop();
  await tester.pump();
  await tester.pump(route.reverseTransitionDuration);
  expect(tester.takeException(), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('收藏标签经过本地存储和 Bangumi 同步后保留顺序与内嵌逗号', () async {
    final tags = ['原创', 'TV', '科幻,冒险'];
    final collection = AnimeCollection.fromBangumi({
      'subject_id': 42,
      'type': 3,
      'rate': 8,
      'ep_status': 2,
      'tags': tags,
      'private': false,
    });
    final stored = collection.toJson(includeLocalFields: true);
    final restored = AnimeCollection.fromJson(
      jsonDecode(jsonEncode(stored)) as Map<String, dynamic>,
    );
    expect(restored.tags, tags);
    expect(restored.syncFingerprint(), collection.syncFingerprint());
    const oneTag = AnimeCollection(status: 3, tags: ['a,b']);
    const twoTags = AnimeCollection(status: 3, tags: ['a', 'b']);
    expect(oneTag.syncFingerprint(), isNot(twoTags.syncFingerprint()));
    expect(
      twoTags.syncFingerprint(),
      const AnimeCollection(status: 3, tags: ['b', 'a']).syncFingerprint(),
    );
    expect(collection.toJson()['tags'], '原创,TV,科幻,冒险');

    final client = MockClient((request) async {
      expect(jsonDecode(request.body)['tags'], tags);
      return http.Response('', 204);
    });
    addTearDown(client.close);
    await BangumiApi(client: client).putCollection('token', restored);
  });

  test('只改状态时 Bangumi 只收到 type', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/v0/users/-/collections/42');
      expect(jsonDecode(request.body), {'type': 2});
      return http.Response('', 204);
    });
    addTearDown(client.close);
    await BangumiApi(client: client).putCollection(
      'token',
      const AnimeCollection(
        bgmId: 42,
        status: 2,
        rating: 9,
        tags: ['原创'],
        isPrivate: true,
      ),
      statusOnly: true,
    );
  });

  test('pagination accepts Go nil slices and rejects malformed entries', () {
    final empty = parsePage({
      'list': null,
      'total': 0,
      'page': 1,
      'page_size': 20,
    }, AnimeCollection.fromJson);
    expect(empty.list, isEmpty);
    expect(
      () => parseList([42], AnimeCollection.fromJson),
      throwsA(isA<TypeError>()),
    );
  });

  late CollectionRepository repo;
  late BangumiSession bangumi;
  late SharedPreferences prefs;
  setUp(() async {
    final box = await Hive.openBox<Map>(
      AppStorage.collectionsBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(box.close);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final session = AccountSession(prefs, refreshTokens: (_) async => null);
    bangumi = BangumiSession(session, CollectionsApi());
    repo = CollectionRepository(session, bangumi);
    addTearDown(bangumi.api.close);
  });

  test(
    'same post with different Bangumi identities is not incorrectly merged',
    () async {
      await repo.storeAll([
        const AnimeCollection(postId: 1, bgmId: 2, status: 1),
        const AnimeCollection(postId: 1, bgmId: 3, status: 1),
      ]);
      expect((await repo.getAll()).length, 2);
      expect(await repo.find(bgmId: 99, postId: 1), isNull);
      expect((await repo.find(bgmId: 3, postId: 1))?.bgmId, 3);
      expect((await repo.find(bgmId: 3))?.bgmId, 3);
      await repo.addOrUpdate(const AnimeCollection(bgmId: 3, status: 2));
      expect((await repo.find(bgmId: 3))?.postId, 1);
      expect((await repo.find(postId: 1))?.bgmId, 2);
      await repo.delete((await repo.find(bgmId: 2))!);
      expect((await repo.find(postId: 1))?.bgmId, 3);
    },
  );

  test(
    'sync imports the complete batch and publishes snapshots after storage',
    () async {
      await prefs.setString('bangumi_access_token', 'token');
      await prefs.setString(
        'bangumi_account',
        '{"username":"test","nickname":"Test"}',
      );
      await repo.storeAll([
        const AnimeCollection(
          bgmId: 1,
          postId: 71,
          postTitle: '本机标题',
          status: 1,
        ),
      ]);
      final reports = await Future.wait([
        repo.syncWithBangumi(),
        repo.syncWithBangumi(),
      ]);
      expect(reports.map((report) => report.imported), [100, 100]);
      expect((bangumi.api as CollectionsApi).pageDownloads, 1);
      expect((await repo.getAll(refreshBangumi: false)).length, 100);
      final merged = await repo.find(postId: 71);
      expect(merged?.status, 3);
      expect(merged?.postTitle, '本机标题');
      expect(
        (jsonDecode(prefs.getString(bangumi.snapshotKey)!) as Map).length,
        100,
      );
    },
  );
  test(
    'Bangumi pagination reuses the first download until refreshed',
    () async {
      await prefs.setString('bangumi_access_token', 'token');
      await prefs.setString(
        'bangumi_account',
        '{"username":"test","nickname":"Test"}',
      );
      final api = bangumi.api as CollectionsApi;
      final first = await repo.getList(status: 3);
      expect(first.total, 100);
      expect((await repo.getList(status: 3, page: 2)).list.first.bgmId, 21);
      expect((await repo.getList(page: 8)).list, isEmpty);
      expect(api.pageDownloads, 1);
      await repo.storeAll([const AnimeCollection(bgmId: 25, status: 2)]);
      expect((await repo.getList(status: 3, page: 2)).total, 99);
      await repo.getList(status: 3);
      expect(api.pageDownloads, 1);
      await repo.refreshFromBangumi();
      expect(api.pageDownloads, 2);
    },
  );

  test('追加分页只需筛选新条目', () {
    final previous = contentFilter.value;
    contentFilter.value = true;
    final inspected = <int>{};
    final pages = FilteredPages<int>((item) {
      inspected.add(item);
      return item.isOdd;
    });
    addTearDown(() {
      pages.dispose();
      contentFilter.value = previous;
    });
    pages.addPage([1, 2]);
    expect(pages.value, [2]);
    inspected.clear();
    pages.addPage([3, 4]);
    expect(pages.value, [2, 4]);
    expect(inspected.intersection({1, 2}), isEmpty);
  });

  test('筛选索引跨页沿用原顺序，改标题和移动状态后读取当前记录', () async {
    await repo.storeAll([
      for (var i = 1; i <= 6; i++)
        AnimeCollection(bgmId: i, status: i.isOdd ? 1 : 3),
      const AnimeCollection(postId: 7, status: 1),
    ]);
    expect((await repo.getStats()).wish, 4);
    final postOnly = await repo.find(bgmId: 99, postId: 7);
    expect(postOnly?.postId, 7);
    final first = await repo.getList(pageSize: 2, status: 3);
    expect(first.list.map((x) => x.bgmId), [2, 4]);
    expect((await repo.getList(pageSize: 2, page: 2, status: 1)).total, 4);
    await repo.storeAll([
      const AnimeCollection(bgmId: 4, status: 3, bgmTitle: '新名'),
    ]);
    expect(
      (await repo.getList(pageSize: 2, status: 3)).list.last.displayTitle,
      '新名',
    );
    expect(first.list.last.displayTitle, isEmpty);
    await repo.storeAll([const AnimeCollection(bgmId: 1, status: 3)]);
    await repo.delete(first.list.first);
    expect(await repo.delete(postOnly!), isTrue);
    expect(await repo.find(postId: 7), isNull);
    expect(
      (await repo.getList(pageSize: 2, status: 3)).list.map((x) => x.bgmId),
      [1, 4],
    );
    expect(
      (await repo.getList(pageSize: 2, page: 2, status: 3)).list.single.bgmId,
      6,
    );
    final stats = await repo.getStats();
    expect((stats.doing, stats.wish, stats.total), (3, 2, 5));
  });

  test('收藏详情保留封面，数字相同的贴文和 Bangumi 条目仍能分辨', () {
    final post = const AnimeCollection(
      postId: 7,
      status: 1,
      postCover: 'post.jpg',
    ).toDetailData();
    final bgm = const AnimeCollection(
      bgmId: 7,
      status: 3,
      bgmImage: 'bgm.jpg',
      nsfw: true,
    ).toDetailData();
    expect(AnimeCollection.postIdFrom(post), 7);
    expect(AnimeCollection.postIdFrom(bgm), isNull);
    expect(post['image'], 'post.jpg');
    expect(PlaybackRequest.fromMap(bgm).source, 'bgm');
    expect(bgm['image'], 'bgm.jpg');
    expect(bgm['nsfw'], isTrue);
  });

  test('只改状态保留原有进度和评分，完整编辑可以清空', () async {
    await repo.addOrUpdate(
      const AnimeCollection(
        bgmId: 101,
        status: 3,
        epWatched: 8,
        rating: 9,
        tags: ['TV'],
        isPrivate: true,
      ),
    );
    final saved = await repo.addOrUpdate(
      const AnimeCollection(bgmId: 101, status: 2, epWatched: 12),
      statusOnly: true,
    );
    expect(saved.status, 2);
    expect(saved.epWatched, 8);
    expect(saved.rating, 9);
    expect(saved.tags, ['TV']);
    expect(saved.isPrivate, isTrue);
    final cleared = await repo.addOrUpdate(
      const AnimeCollection(bgmId: 101, status: 2, epWatched: 0),
    );
    expect(cleared.epWatched, 0);
    expect(cleared.rating, 0);
    expect(cleared.tags, isEmpty);
    expect(cleared.isPrivate, isFalse);
  });

  test('进列表一次算好已看集数，标记后只重算那一部', () async {
    final dir = Directory.systemTemp.createTempSync('anibaka_watched');
    Hive.init(dir.path);
    await Hive.openBox<Map>(AppStorage.videoProgressBoxName);
    await Hive.openBox<List>(AppStorage.playHistoryBoxName);
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    final progress = AppStorage.videoProgressBox;
    // 番剧 1 有两条线路：第 1 集看完，第 2 集没看完，第 3 集手动取消，第 4 集手动标记。
    await progress.put('a_0_1', {'positionMs': 950, 'durationMs': 1000});
    await progress.put('a_1_1', {'positionMs': 100, 'durationMs': 1000});
    await progress.put('b_0_1', {'positionMs': 950, 'durationMs': 1000});
    await progress.put('b_2_1', {'positionMs': 990, 'durationMs': 1000});
    await progress.put('b_2_watched', {'watched': false});
    await progress.put('a_3_watched', {'watched': true});
    // 番剧 2 的记录自带 bgmId。
    await progress.put('c_0_1', {
      'positionMs': 990,
      'durationMs': 1000,
      'bgmId': 2,
    });
    await progress.put('c_1_1', {'positionMs': 35000, 'bgmId': 2});
    await AppStorage.playHistoryBox.put('resume', [
      {'id': 'a', 'bgmId': 1},
      {'id': 'b', 'bgmId': 1},
    ]);

    final history = HistoryRepository(repo.session, bangumi);
    history.prefetchWatchedCounts([1, 2]);
    expect(history.watchedCountForBgm(1), 2);
    expect(history.watchedCountForBgm(2), 1);
    expect(history.isEpisodeWatched('c', 1, bgmId: 2), isFalse);
    await history.saveProgress(
      'c_1_1',
      const Duration(seconds: 35),
      duration: const Duration(seconds: 36),
      bgmId: 2,
      episodeNumber: 2,
    );
    expect(history.watchedCountForBgm(2), 2);
    await history.saveProgress(
      'c_1_1',
      Duration.zero,
      duration: const Duration(seconds: 36),
      bgmId: 2,
      episodeNumber: 2,
    );
    expect(history.watchedCountForBgm(2), 1);
    await history.setEpisodeWatched(
      'descending',
      0,
      true,
      bgmId: 1,
      episodeNumber: 6,
    );
    expect(
      history.isEpisodeWatched('ascending', 5, bgmId: 1, episodeNumber: 6),
      isTrue,
    );
    expect(
      history.isEpisodeWatched('ascending', 0, bgmId: 1, episodeNumber: 1),
      isFalse,
    );
    expect(HistoryRepository(repo.session, bangumi).watchedCountForBgm(1), 3);
    await history.setEpisodeWatched(
      'ascending',
      5,
      false,
      bgmId: 1,
      episodeNumber: 6,
    );
    expect(
      history.isEpisodeWatched('descending', 0, bgmId: 1, episodeNumber: 6),
      isFalse,
    );
    expect(history.watchedCountForBgm(1), 2);
    expect(history.watchedCountForBgm(2), 1);
  });

  Future<CollectionRepository> connectedRepository(
    BangumiApi api, {
    String owner = 'test',
  }) async {
    await prefs.setString('bangumi_access_token', 'token');
    await prefs.setString(
      'bangumi_account',
      jsonEncode({'username': owner, 'nickname': owner}),
    );
    final session = AccountSession(prefs, refreshTokens: (_) async => null);
    addTearDown(api.close);
    return CollectionRepository(session, BangumiSession(session, api));
  }

  test('换 Token 时读取旧账号不影响绑定，断开只移除该账号的同步记录', () async {
    final repo = await connectedRepository(
      _OfflinePutApi(const AnimeCollection(bgmId: 1, status: 3)),
    );
    final session = repo.bangumi;
    final connecting = session.connect('second');
    expect(session.account?.username, 'test');
    await connecting;
    expect(session.account?.username, 'second');
    final keys = [
      session.snapshotKey,
      session.pendingPushKey,
      session.lastSyncKey,
      'bangumi_sync_snapshot:second:site:12',
    ];
    for (final key in keys) {
      await prefs.setString(key, 'saved');
    }
    await prefs.setString('bangumi_local_sync_snapshot:second2', 'other');
    await session.disconnect();
    expect(session.account, isNull);
    expect(session.isConnected, isFalse);
    expect(keys.where(prefs.containsKey), isEmpty);
    expect(prefs.getString('bangumi_local_sync_snapshot:second2'), 'other');
  });

  test('Bangumi 返回空页或重复条目时保留收藏，完整重试后才应用删除', () async {
    var ids = [71];
    final offsets = <int>[];
    final api = BangumiApi(
      client: MockClient((request) async {
        final offset = int.parse(request.url.queryParameters['offset']!);
        offsets.add(offset);
        return http.Response(
          jsonEncode({
            'total': 2,
            'data': [
              if (offset < ids.length)
                {
                  'subject_id': ids[offset],
                  'type': 2,
                  'rate': 0,
                  'ep_status': 0,
                  'tags': [],
                  'private': false,
                },
            ],
          }),
          200,
        );
      }),
    );
    final local = await connectedRepository(api);
    await local.storeAll([
      const AnimeCollection(bgmId: 72, status: 3, bgmSyncOwner: 'test'),
    ]);
    await local.refreshFromBangumi();
    expect(offsets, [0, 1]);
    expect((await local.getAll(refreshBangumi: false)).single.bgmId, 72);
    expect(local.revision.value, 0);

    ids = [71, 71];
    await local.refreshFromBangumi(force: false);
    expect((await local.getAll(refreshBangumi: false)).single.bgmId, 72);
    ids = [71, 73];
    await local.refreshFromBangumi(force: false);
    expect(
      (await local.getAll(refreshBangumi: false)).map((item) => item.bgmId),
      [71, 73],
    );
    expect(local.revision.value, 1);
  });

  test('两端都删掉后再次收藏同一条目可以重新上传', () async {
    final api = _FlakyApi()..offline = false;
    final local = await connectedRepository(api);
    const item = AnimeCollection(bgmId: 501, status: 3);
    // 旧版指纹仍能识别单端删除。两端都消失后应移除基线。
    await prefs.setString(local.bangumi.snapshotKey, '{"501":"3|0||0||0"}');
    await local.storeAll([item]);
    expect((await local.syncWithBangumi()).skippedDeletions, 1);
    expect(api.pushed, isEmpty);
    await local.storeAll([item.copyWith(bgmSyncOwner: 'test')]);
    await local.refreshFromBangumi();
    await local.syncWithBangumi();
    expect(jsonDecode(prefs.getString(local.bangumi.snapshotKey)!), isEmpty);
    await local.storeAll([item]);
    expect((await local.syncWithBangumi()).exported, 1);
    expect(api.pushed, [501]);
  });

  test('手动同步读取期间的本机编辑保留到下次同步', () async {
    final api = _SlowCollectionsApi();
    final local = await connectedRepository(api);
    final sync = local.syncWithBangumi();
    await api.requested.future;
    await local.addOrUpdate(const AnimeCollection(bgmId: 501, status: 2));
    await local.syncPending();
    api.response.complete(const {501: AnimeCollection(bgmId: 501, status: 1)});
    await expectLater(sync, throwsA(isA<BangumiSyncException>()));
    expect((await local.getAll(refreshBangumi: false)).single.status, 2);
    expect(prefs.getString(local.bangumi.snapshotKey), isNull);
  });

  test('Bangumi 上没有或连不上时，按本机记录显示追番', () async {
    await prefs.setString(
      'local_anime_collections_v1',
      jsonEncode([
        {'bgm_id': 501, 'status': 3},
      ]),
    );
    for (final unreachable in [false, true]) {
      final local = await connectedRepository(
        _EmptyCollectionsApi(unreachable: unreachable),
      );
      final shown = await local.find(bgmId: 501);
      expect(
        shown?.status,
        3,
        reason: unreachable ? '连不上 Bangumi' : 'Bangumi 上没有这一条',
      );
    }
  });

  test('Bangumi 上删掉的收藏不会在本机复活', () async {
    await prefs.setString(
      'local_anime_collections_v1',
      jsonEncode([
        {'bgm_id': 501, 'status': 3, 'bgm_sync_owner': 'test'},
        {'bgm_id': 503, 'status': 3, 'bgm_sync_owner': 'other'},
        {'bgm_id': 502, 'status': 3, 'bgm_synced': true},
      ]),
    );
    final local = await connectedRepository(_EmptyCollectionsApi());
    await local.refreshFromBangumi();
    final list = await local.getList();
    expect(list.list.map((item) => item.bgmId), unorderedEquals([502, 503]));
    expect((await local.find(bgmId: 503))?.status, 3);
    expect(await local.find(bgmId: 501), isNull);
    expect((await local.find(bgmId: 502))?.status, 3);
  });

  test('本机已有收藏时，统计和列表不等 Bangumi', () async {
    await prefs.setString(
      'local_anime_collections_v1',
      jsonEncode([
        {'bgm_id': 501, 'status': 3},
      ]),
    );
    final api = _SlowCollectionsApi();
    final local = await connectedRepository(api);
    final stats = await local.getStats();
    expect(stats.doing, 1);
    final page = await local.getList();
    expect(page.total, 1);
    api.response.complete({});
    await local.refreshFromBangumi();
  });

  test('补传：网络断了先停，Bangumi 拒收的那条不堵住后面的', () async {
    final api = _FlakyApi();
    final local = await connectedRepository(api);
    await local.addOrUpdate(const AnimeCollection(bgmId: 501, status: 3));
    await local.addOrUpdate(const AnimeCollection(bgmId: 502, status: 2));

    await local.syncPending();
    expect(api.pushed, isEmpty, reason: '断网时一条都不该划掉');
    expect(local.hasPendingSync(501), isTrue);
    expect(local.hasPendingSync(502), isTrue);

    api.offline = false;
    api.rejected.add(501);
    await local.syncPending();
    expect(api.pushed, [502]);
    expect(local.hasPendingSync(501), isFalse, reason: '拒收的划掉');
    expect(local.hasPendingSync(502), isFalse);
  });

  test('云端补传跳过已从 AniBaka 删除的收藏', () async {
    Instances.sp = prefs;
    await prefs.setString('usertoken', 'site-token');
    final api = _FlakyApi();
    final cloud = await connectedRepository(api);
    apiTransport = ApiTransport(
      session: cloud.session,
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      client: MockClient((request) async {
        if (request.method == 'POST') {
          return http.Response(
            '{"code":200,"data":{"bgm_id":501,"status":3}}',
            200,
          );
        }
        if (api.offline) throw TimeoutException('offline');
        return http.Response('{"code":404}', 404);
      }),
    );
    addTearDown(apiTransport.close);
    await cloud.addOrUpdate(const AnimeCollection(bgmId: 501, status: 3));
    await cloud.syncPending();
    expect(cloud.hasPendingSync(501), isTrue);
    api.offline = false;
    await cloud.syncPending();
    expect(api.pushed, isEmpty);
    expect(cloud.hasPendingSync(501), isFalse);
  });

  test('换 Bangumi 账号不覆盖上一个账号的待补传', () async {
    final alice = await connectedRepository(_FlakyApi(), owner: 'alice');
    await alice.addOrUpdate(const AnimeCollection(bgmId: 501, status: 3));
    final bob = await connectedRepository(_FlakyApi(), owner: 'bob');
    await bob.addOrUpdate(const AnimeCollection(bgmId: 601, status: 2));
    final back = await connectedRepository(_FlakyApi(), owner: 'alice');
    expect(back.hasPendingSync(501), isTrue);
    expect(back.hasPendingSync(601), isFalse);
  });

  test('旧版本存的待补传清单按账号搬过来', () async {
    await prefs.setString(
      'bangumi_pending_collection_sync_v1',
      jsonEncode({
        'owner': 'test',
        'ids': [5],
      }),
    );
    final local = await connectedRepository(_FlakyApi());
    expect(local.hasPendingSync(5), isTrue);
  });

  test('后台刷新不覆盖还没同步到 Bangumi 的状态', () async {
    final api = _OfflinePutApi(
      const AnimeCollection(bgmId: 501, status: 1, epWatched: 2),
    );
    final repo = await connectedRepository(api);

    await repo.addOrUpdate(
      const AnimeCollection(bgmId: 501, status: 3, epWatched: 8),
    );
    expect(repo.hasPendingSync(501), isTrue);
    await repo.refreshFromBangumi();
    final local = await repo.find(bgmId: 501);
    expect(local?.status, 3);
    expect(local?.epWatched, 8);
    expect(api.detailReads, 0);
  });

  test('刷新在途时改的状态，不会被这次刷新的旧数据盖掉', () async {
    await prefs.setString(
      'local_anime_collections_v1',
      jsonEncode([
        {'bgm_id': 501, 'status': 1, 'bgm_sync_owner': 'test'},
      ]),
    );
    final api = _SlowCollectionsApi();
    final repo = await connectedRepository(api);

    final refresh = repo.refreshFromBangumi();
    await api.requested.future;

    await repo.addOrUpdate(
      const AnimeCollection(bgmId: 501, status: 3),
      statusOnly: true,
    );
    await repo.syncPending();
    expect(repo.hasPendingSync(501), isFalse);

    api.response.complete(const {501: AnimeCollection(bgmId: 501, status: 1)});
    await refresh;

    final list = await repo.getAll(refreshBangumi: false);
    expect(list.single.status, 3);
  });

  test('后台刷新改变统计时通知页面', () async {
    final api = _OfflinePutApi(const AnimeCollection(bgmId: 601, status: 1));
    final repo = await connectedRepository(api);
    var notified = 0;
    repo.revision.addListener(() => notified++);

    final stats = await repo.getStats();
    expect(stats.wish, 1);
    expect(notified, greaterThan(0));
    await repo.getList();
    expect(api.owners, ['test']);
    await repo.bangumi.connect('second');
    final refreshed = Completer<void>();
    repo.revision.addListener(refreshed.complete);
    await repo.getList();
    await refreshed.future;
    repo.revision.removeListener(refreshed.complete);
    expect(api.owners, ['test', 'second']);
  });

  group('library navigation', () {
    setUp(() {
      Instances.sp = prefs;
      collections = repo;
      historyRepository = HistoryRepository(repo.session, bangumi);
    });

    testWidgets('详情页只有明确取消才会删除已有收藏', (tester) async {
      const id = 90901;
      await tester.binding.setSurfaceSize(const Size(850, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await repo.storeAll([
        const AnimeCollection(bgmId: id, status: 3, rating: 8),
      ]);
      apiTransport = ApiTransport(
        session: repo.session,
        client: MockClient(
          (_) async => http.Response('{"code":200,"data":null}', 200),
        ),
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
      addTearDown(apiTransport.close);
      await tester.pumpWidget(
        const MaterialApp(
          home: AnimeDetailPlaceholder(
            data: {
              'title': '收藏条目',
              'bgmDetailData': <String, dynamic>{
                'id': id,
                'rating': {
                  'score': 8.0,
                  'total': 120,
                  'rank': 17,
                  'count': {'8': 120},
                },
              },
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final revision = repo.revision.value;
      await tester.tap(find.text('在看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('正在追番中'));
      await tester.pumpAndSettle();
      expect(repo.revision.value, revision);
      expect((await repo.find(bgmId: id))?.rating, 8);

      await tester.tap(find.text('在看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('想看'));
      await tester.pumpAndSettle();
      expect((await repo.find(bgmId: id))?.status, CollectionStatus.wish.value);
      await tester.tap(find.text('想看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消收藏'));
      await tester.pumpAndSettle();
      expect(await repo.find(bgmId: id), isNull);
    });

    testWidgets(
      'one poster per subject retains old and cross-source episode records',
      (tester) async {
        final records = <HistoryRecord>[
          {
            'id': 'a',
            'source': 'one',
            'title': 'Show',
            'index': 2,
            'position': 31000,
          },
          {
            'id': 'b',
            'source': 'two',
            'bgmId': 42,
            'title': 'Show',
            'index': 0,
            'episodeNumber': 7,
          },
          {
            'id': 'a',
            'source': 'two',
            'bgmId': 84,
            'title': 'Other',
            'index': 0,
          },
        ];
        historyRepository = _SampleHistory(repo.session, bangumi, records);
        await tester.pumpWidget(const MaterialApp(home: LibraryPage()));
        await tester.pumpAndSettle();
        expect(find.text('Show'), findsOneWidget);
        expect(find.text('Other'), findsOneWidget);
        expect(find.text('看到第3集'), findsOneWidget);
        await tester.tap(find.text('看到第3集'));
        await tester.pumpAndSettle();
        expect(find.text('第7集'), findsOneWidget);
        expect(find.text('第3集'), findsOneWidget);
        expect(records.first['position'], 31000);
      },
    );

    test('matching titles with distinct Bangumi subjects stay separate', () {
      final groups = groupAnimeHistory([
        {'id': 1, 'bgmId': 1, 'title': 'Shared'},
        {'id': 2, 'bgmId': 2, 'title': 'Shared'},
        {'id': 1, 'title': '旧译名'},
      ]);
      expect(groups.map((g) => g.records.length), [2, 1]);
    });

    testWidgets('无 Bangumi 编号的换源、换集记录合并，勾选删除只影响所选作品', (tester) async {
      final box = await Hive.openBox<List>(
        AppStorage.playHistoryBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(box.close);
      final rows = <HistoryRecord>[
        {
          'source': 'a',
          'id': 8,
          'title': 'Show',
          'index': 2,
          'episodeNumber': 3,
        },
        {'source': 'b', 'id': 7, 'title': 'show', 'index': 1},
        {
          'source': 'c',
          'id': 9,
          'title': 'Show',
          'index': 0,
          'episodeNumber': 3,
        },
        {'source': 'b', 'id': 7, 'title': '旧译', 'index': 0},
        {'source': 'a', 'id': 7, 'title': 'Other', 'index': 0},
      ];
      await box.putAll({
        'history': rows,
        'resume': [rows[1], rows.last],
      });
      await tester.pumpWidget(const MaterialApp(home: LibraryPage()));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('分集记录 · 3')), findsOneWidget);
      await tester.tap(find.byTooltip('选择删除历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Show'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(historyRepository.getHistoryList(), hasLength(rows.length));
      await tester.tap(find.byTooltip('选择删除历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Show'));
      await tester.pump();
      await tester.tap(find.text('删除所选（1 部）'));
      await tester.pumpAndSettle();
      expect(box.get('history'), [rows.last]);
      expect(box.get('resume'), [rows.last]);
      expect(find.text('Show'), findsNothing);
      expect(find.text('Other'), findsOneWidget);
      await tester.longPress(find.text('Other'));
      await tester.pumpAndSettle();
      expect(find.text('删除《Other》的所有分集记录？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(box.get('history'), [rows.last]);
      await tester.longPress(find.text('Other'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(box.get('history'), isEmpty);
      expect(box.get('resume'), isEmpty);
    });

    test('同一旧来源改过译名时，归组与观看顺序无关', () {
      final records = <HistoryRecord>[
        {'source': 'a', 'id': 7, 'title': '旧译'},
        {'source': 'a', 'id': 7, 'title': '新译'},
        {'source': 'b', 'id': 8, 'title': '新译', 'bgmId': 42},
      ];
      for (final ordered in [records, records.reversed.toList()]) {
        final group = groupAnimeHistory(ordered).single;
        expect(group.bgmId, 42);
        expect(group.records, ordered);
        final latest = groupAnimeHistory(ordered, latestLimit: 1).single;
        expect(latest.bgmId, 42);
        expect(latest.records.single, same(ordered.first));
      }
    });

    testWidgets('TV 历史独立刷新，较晚返回的旧收藏统计不会覆盖新值', (tester) async {
      await prefs.setString('usertoken', 'token');
      await prefs.setString('userinfo', '{"id":1,"name":"Test","level":1}');
      final session = Get.put(
        AccountSession(prefs, refreshTokens: (_) async => null),
      );
      collections = CollectionRepository(session, bangumi);
      addTearDown(() => Get.delete<AccountSession>(force: true));
      final records = <HistoryRecord>[];
      final history = _SampleHistory(session, bangumi, records);
      historyRepository = history;
      final requests = <Completer<http.Response>>[];
      apiTransport = ApiTransport(
        session: session,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        client: MockClient((request) {
          expectSync(request.url.path, '/api/v1/collection/stats');
          final pending = Completer<http.Response>();
          requests.add(pending);
          return pending.future;
        }),
      );
      addTearDown(apiTransport.close);
      http.Response stats(int total) => http.Response(
        jsonEncode({
          'code': 200,
          'data': {
            'total': total,
            'wish': 0,
            'collect': 0,
            'do': 0,
            'on_hold': 0,
            'dropped': 0,
          },
        }),
        200,
      );
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TvMyPage())),
      );
      await tester.pump();
      expect(requests, hasLength(1));
      final initialReads = history.reads;
      Focus.of(tester.element(find.text('退出登录'))).requestFocus();
      await tester.pump();
      expect(history.reads, initialReads);
      expect(requests, hasLength(1));
      records.addAll([
        {'bgmId': 42, 'title': '曾用名'},
        {'title': '曾用名'},
      ]);
      historyRepository.revision.value++;
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      expect(requests, hasLength(1));
      collections.notifyChanged();
      await tester.pump();
      expect(requests, hasLength(2));
      requests.last.complete(stats(8));
      await tester.pump();
      requests.first.complete(stats(3));
      await tester.pump();
      expect(find.text('8'), findsOneWidget);
      expect(find.text('3'), findsNothing);
      expect(history.reads, initialReads + 1);
    });

    testWidgets('继续观看区分不同源的同编号作品，并沿用旧记录所属条目', (tester) async {
      final history = [
        {'source': 'a', 'id': 7, 'title': 'One', 'watchTime': 3},
        {'source': 'b', 'id': 7, 'title': 'Two', 'watchTime': 2},
        {'source': 'c', 'id': 8, 'title': 'Two', 'watchTime': 1, 'bgmId': 42},
      ];
      historyRepository = _SampleHistory(repo.session, bangumi, [
        for (final record in history)
          {
            ...record,
            'index': 0,
            'position': record['title'] == 'One' ? 8000 : 30000,
            'duration': record['title'] == 'One' ? 8000 : 60000,
            'isFinished': record['title'] == 'One',
          },
      ]);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                WindowsContinueWatching(gutter: 12, todaySubjects: {42}),
              ],
            ),
          ),
        ),
      );
      expect(find.text('2 部待续'), findsOneWidget);
      expect(find.text('今日更新'), findsOneWidget);
      expect(find.text('上集已看完'), findsOneWidget);
      expect(
        tester.getCenter(find.text('Two')).dx,
        lessThan(tester.getCenter(find.text('One')).dx),
      );
    });

    test(
      'legacy history preserves a numeric string episode and line for playback',
      () {
        final request = PlaybackRequest.fromHistory({
          'id': 'old',
          'index': '2',
          'url': '3',
        });
        expect(request.episodeIndex, 2);
        expect(request.lineIndex, 3);
      },
    );

    testWidgets('history defers collection requests until its tab opens', (
      tester,
    ) async {
      final loading = _LoadingCollections(repo.session, bangumi);
      collections = loading;
      await tester.pumpWidget(const MaterialApp(home: LibraryPage()));
      expect(loading.listRequests, 0);
      await tester.tap(find.text('我的追番'));
      await tester.pump();
      expect(loading.listRequests, 1);
      loading.response.complete((
        list: <AnimeCollection>[],
        total: 0,
        page: 1,
        pageSize: 20,
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('我的追番'));
      await tester.pumpAndSettle();
      expect(loading.listRequests, 1);
    });

    testWidgets('电视追番只取选中状态，首屏全被过滤时仍可翻页', (tester) async {
      await prefs.setString('usertoken', 'test-token');
      final session = AccountSession(prefs, refreshTokens: (_) async => null);
      collections = CollectionRepository(session, bangumi);
      final requests = <(int, int)>[];
      final onHold = Completer<void>();
      final oldFilter = contentFilter.value;
      contentFilter.value = true;
      addTearDown(() => contentFilter.value = oldFilter);
      apiTransport = ApiTransport(
        session: session,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        client: MockClient((request) async {
          final query = request.url.queryParameters;
          final page = int.parse(query['page']!);
          final status = int.parse(query['status']!);
          final size = int.parse(query['page_size']!);
          requests.add((status, page));
          if (status == 4) await onHold.future;
          final hidden = status == 3 && page == 1;
          final data = {
            'list': [
              for (var i = 0; i < (hidden ? size : 1); i++)
                {
                  'bgm_id': status * 1000 + page * size + i,
                  'bgm_title': 'Show $status-$page',
                  'nsfw': hidden,
                  'status': status,
                },
            ],
            'page': page,
            'page_size': size,
            'total': status == 3 ? size + 1 : 1,
          };
          return http.Response(jsonEncode({'code': 200, 'data': data}), 200);
        }),
      );
      addTearDown(apiTransport.close);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TvFavoritesPage())),
      );
      await tester.pumpAndSettle();
      expect(requests, [(3, 1)]);
      expect(find.text('Show 3-1'), findsNothing);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(find.text('Show 3-2'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
      await tester.tap(find.text('搁置'));
      await tester.pump();
      await tester.tap(find.text('抛弃'));
      await tester.pumpAndSettle();
      onHold.complete();
      await tester.pumpAndSettle();
      expect(find.text('Show 5-1'), findsOneWidget);
      expect(find.text('Show 4-1'), findsNothing);
      expect(requests, [(3, 1), (3, 2), (4, 1), (5, 1)]);
    });

    testWidgets('云端读不到时用本地快照并提示离线', (tester) async {
      addTearDown(() async {
        await prefs.remove('usertoken');
        await prefs.remove('anibaka_collections_cache_v1:42');
        await prefs.remove('userinfo');
      });
      await prefs.setString('usertoken', 'test-token');
      await prefs.setString(
        'userinfo',
        jsonEncode({'id': 42, 'name': 'Test', 'level': 1}),
      );
      final session = AccountSession(prefs, refreshTokens: (_) async => null);
      collections = CollectionRepository(session, bangumi);
      historyRepository = HistoryRepository(session, bangumi);
      var fail = false;
      apiTransport = ApiTransport(
        session: session,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        client: MockClient((request) async {
          if (fail) throw TimeoutException('GET ${request.url}');
          final data = switch (request.url.path) {
            '/api/v1/collection' => {
              'list': [
                {'bgm_id': 42, 'bgm_title': 'Cached show', 'status': 3},
              ],
              'total': 1,
              'page': 1,
              'page_size': 20,
            },
            '/api/v1/collection/stats' => {
              'total': 1,
              'do': 1,
              'wish': 0,
              'collect': 0,
              'on_hold': 0,
              'dropped': 0,
            },
            '/api/v1/play-history' => {'list': []},
            _ => throw StateError('Unexpected request: ${request.url}'),
          };
          return http.Response(jsonEncode({'code': 200, 'data': data}), 200);
        }),
      );
      addTearDown(apiTransport.close);

      await tester.pumpWidget(
        const MaterialApp(home: LibraryPage(initialIndex: 1)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Cached show'), findsOneWidget);
      expect(find.textContaining('本地缓存'), findsNothing);

      // 换一台没有内存缓存的仓库，等于重启后服务器已经挂掉。
      fail = true;
      collections = CollectionRepository(session, bangumi);
      historyRepository = HistoryRepository(session, bangumi);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        const MaterialApp(home: LibraryPage(initialIndex: 1)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cached show'), findsOneWidget);
      expect(find.textContaining('本地缓存'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('全量同步在服务器离线时不会使用分页快照', () async {
      await prefs.setString('usertoken', 'test-token');
      final session = AccountSession(prefs, refreshTokens: (_) async => null);
      final cloud = CollectionRepository(session, bangumi);
      var online = true;
      apiTransport = ApiTransport(
        session: session,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        client: MockClient((_) async {
          if (!online) throw TimeoutException('offline');
          return http.Response(
            jsonEncode({
              'code': 200,
              'data': {
                'list': [
                  {'bgm_id': 42, 'status': 3},
                ],
                'total': 2,
                'page': 1,
                'page_size': 1,
              },
            }),
            200,
          );
        }),
      );
      addTearDown(apiTransport.close);
      await cloud.getList(pageSize: 1);
      online = false;
      expect((await cloud.getList(pageSize: 1)).list.single.bgmId, 42);
      await expectLater(cloud.getAll(refreshBangumi: false), throwsA(anything));
    });

    for (final failedResource in ['stats', 'list']) {
      testWidgets('initial $failedResource timeout is handled and retryable', (
        tester,
      ) async {
        await prefs.setString('usertoken', 'test-token');
        final session = AccountSession(prefs, refreshTokens: (_) async => null);
        collections = CollectionRepository(session, bangumi);
        historyRepository = HistoryRepository(session, bangumi);
        var fail = true;
        apiTransport = ApiTransport(
          session: session,
          version: 'test',
          credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
          client: MockClient((request) async {
            final path = request.url.path;
            if (fail &&
                path ==
                    (failedResource == 'stats'
                        ? '/api/v1/collection/stats'
                        : '/api/v1/collection')) {
              throw TimeoutException('GET ${request.url}');
            }
            final data = switch (path) {
              '/api/v1/collection/stats' => {
                'total': 1,
                'do': 1,
                'wish': 0,
                'collect': 0,
                'on_hold': 0,
                'dropped': 0,
              },
              '/api/v1/collection' => {
                'list': [
                  {'bgm_id': 42, 'bgm_title': 'Available show', 'status': 3},
                ],
                'total': 1,
                'page': 1,
                'page_size': 20,
              },
              '/api/v1/play-history' => {'list': []},
              _ => throw StateError('Unexpected request: ${request.url}'),
            };
            return http.Response(jsonEncode({'code': 200, 'data': data}), 200);
          }),
        );
        addTearDown(apiTransport.close);

        await tester.pumpWidget(
          const MaterialApp(home: LibraryPage(initialIndex: 1)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (failedResource == 'stats') {
          expect(find.text('Available show'), findsOneWidget);
        } else {
          expect(find.widgetWithText(ChoiceChip, '在看 1'), findsOneWidget);
        }

        fail = false;
        await tester.tap(find.byIcon(Icons.refresh_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Available show'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, '在看 1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    for (final entry in ['initial load', 'refresh', 'status filter']) {
      testWidgets('cloud collections paginate after $entry', (tester) async {
        await prefs.setString('usertoken', 'test-token');
        final session = AccountSession(prefs, refreshTokens: (_) async => null);
        collections = CollectionRepository(session, bangumi);
        historyRepository = HistoryRepository(session, bangumi);
        final requests = <(int?, int)>[];
        final items = [
          for (var id = 1; id <= 45; id++)
            {'bgm_id': id, 'bgm_title': 'Show $id', 'status': id <= 25 ? 3 : 1},
        ];
        apiTransport = ApiTransport(
          session: session,
          version: 'test',
          credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
          client: MockClient((request) async {
            final Map<String, dynamic> data;
            switch (request.url.path) {
              case '/api/v1/collection':
                final query = request.url.queryParameters;
                final page = int.parse(query['page']!);
                final pageSize = int.parse(query['page_size']!);
                final status = int.tryParse(query['status'] ?? '');
                requests.add((status, page));
                final filtered = items
                    .where((item) => status == null || item['status'] == status)
                    .toList();
                data = {
                  'list': filtered
                      .skip((page - 1) * pageSize)
                      .take(pageSize)
                      .toList(),
                  'total': filtered.length,
                  'page': page,
                  'page_size': pageSize,
                };
              case '/api/v1/collection/stats':
                data = {
                  'total': 45,
                  'do': 25,
                  'wish': 20,
                  'collect': 0,
                  'on_hold': 0,
                  'dropped': 0,
                };
              case '/api/v1/play-history':
                data = {'list': []};
              default:
                throw StateError('Unexpected request: ${request.url}');
            }
            return http.Response(jsonEncode({'code': 200, 'data': data}), 200);
          }),
        );
        addTearDown(apiTransport.close);

        await tester.pumpWidget(
          const MaterialApp(home: LibraryPage(initialIndex: 1)),
        );
        await tester.pumpAndSettle();
        if (entry == 'refresh') {
          await tester.tap(find.byIcon(Icons.refresh_rounded));
          await tester.pumpAndSettle();
        } else if (entry == 'status filter') {
          await tester.tap(find.widgetWithText(ChoiceChip, '在看 25'));
          await tester.pumpAndSettle();
        }

        int itemCount() => tester
            .widget<SliverMasonryGrid>(find.byType(SliverMasonryGrid))
            .delegate
            .estimatedChildCount!;

        final status = entry == 'status filter' ? 3 : null;
        expect(itemCount(), 20);
        expect(requests.last, (status, 1));
        requests.clear();
        final scroll = tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .controller!;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(itemCount(), status == null ? 40 : 25);
        expect(requests, [(status, 2)]);

        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(itemCount(), status == null ? 45 : 25);
        final expectedRequests = [(status, 2), if (status == null) (status, 3)];
        expect(requests, expectedRequests);

        // The final entry is reachable, and reaching the end stops pagination.
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(
          find.text(status == null ? 'Show 45' : 'Show 25'),
          findsOneWidget,
        );
        expect(requests, expectedRequests);
        if (entry == 'refresh') {
          scroll.jumpTo(0);
          final removed = items.sublist(20);
          items.removeRange(20, items.length);
          collections.notifyChanged();
          await tester.pump();
          await tester.pumpAndSettle();
          expect(itemCount(), 20);

          requests.clear();
          items.addAll(removed);
          collections.notifyChanged();
          await tester.pump();
          await tester.pumpAndSettle();
          expect(requests, [(null, 1)]);
          scroll.jumpTo(scroll.position.maxScrollExtent);
          await tester.pumpAndSettle();
          expect(requests.last, (null, 2));
          expect(itemCount(), 40);
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('collections with shared or missing ids allow push and pop', (
      tester,
    ) async {
      await prefs.setString(
        'local_anime_collections_v1',
        jsonEncode([
          {
            'post_id': 0,
            'bgm_id': 101,
            'status': 3,
            'ep_total': 12,
            'ep_watched': 2,
            'bgm_rating': 8.5,
          },
          {
            'post_id': 0,
            'bgm_id': 102,
            'status': 2,
            'ep_total': 12,
            'ep_watched': 15,
          },
          {'post_id': 7, 'bgm_id': 103, 'status': 3},
          {'post_id': 7, 'bgm_id': 104, 'status': 3},
          {'bgm_id': 7, 'status': 3},
          {'status': 3},
        ]),
      );
      await tester.pumpWidget(
        const MaterialApp(home: LibraryPage(initialIndex: 1)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Hero), findsNWidgets(6));
      expect(find.bySemanticsLabel(RegExp('剩余 10 集，共 12 集')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('剩余 0 集，共 12 集')), findsOneWidget);
      expect(
        tester
            .widgetList<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .map((ring) => ring.value),
        unorderedEquals([10 / 12, 0.0]),
      );
      expect(find.text('★ 8.5'), findsNothing);
      final tags = tester
          .widgetList<Hero>(find.byType(Hero))
          .map((h) => h.tag)
          .toList();

      await _navigateAwayAndBack(tester);
      expect(
        tester.widgetList<Hero>(find.byType(Hero)).map((h) => h.tag),
        tags,
      );
    });

    testWidgets('loading placeholders allow push and pop before data arrives', (
      tester,
    ) async {
      final loading = _LoadingCollections(repo.session, bangumi);
      collections = loading;
      await tester.pumpWidget(
        const MaterialApp(home: LibraryPage(initialIndex: 1)),
      );
      expect(find.byType(SliverMasonryGrid), findsOneWidget);
      expect(find.byType(Hero), findsNothing);

      await _navigateAwayAndBack(tester);
      loading.response.complete((
        list: <AnimeCollection>[],
        total: 0,
        page: 1,
        pageSize: 20,
      ));
      await tester.pumpAndSettle();
      expect(find.text('暂无追番记录'), findsOneWidget);
    });

    testWidgets('coexisting library pages have independent cover heroes', (
      tester,
    ) async {
      await repo.storeAll([const AnimeCollection(postId: 1, status: 3)]);
      await tester.pumpWidget(
        const MaterialApp(
          home: IndexedStack(
            children: [
              LibraryPage(initialIndex: 1),
              LibraryPage(initialIndex: 1),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Hero, skipOffstage: false), findsNWidgets(2));

      await _navigateAwayAndBack(tester);
    });
  });
}
