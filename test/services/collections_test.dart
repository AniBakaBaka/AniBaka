import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../support/app_dependencies.dart';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/app/app_runtime.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/pages/library/library_page.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/models/anime_history_group.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyCollectionsApi extends BangumiApi {
  @override
  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) async => const {};

  @override
  Future<AnimeCollection?> getCollection(String token, int subjectId) async =>
      null;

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

class _OfflinePutApi extends _EmptyCollectionsApi {
  @override
  Future<BangumiAccount> getMe(
    String token, {
    Future<void>? abortTrigger,
  }) async => BangumiAccount(username: token, nickname: token);

  @override
  Future<void> putCollection(
    String token,
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    throw StateError('bangumi offline');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    bangumi = BangumiSession(session, _EmptyCollectionsApi());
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
    final repo = await connectedRepository(_OfflinePutApi());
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

  test('换 Bangumi 账号不覆盖上一个账号的待补传', () async {
    final alice = await connectedRepository(_OfflinePutApi(), owner: 'alice');
    await alice.addOrUpdate(const AnimeCollection(bgmId: 501, status: 3));
    final bob = await connectedRepository(_OfflinePutApi(), owner: 'bob');
    await bob.addOrUpdate(const AnimeCollection(bgmId: 601, status: 2));
    final back = await connectedRepository(_OfflinePutApi(), owner: 'alice');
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
    final local = await connectedRepository(_OfflinePutApi());
    expect(local.hasPendingSync(5), isTrue);
  });

  group('library navigation', () {
    late AppRuntime runtime;
    late HistoryRepository history;
    setUp(() {
      Instances.sp = prefs;
      history = HistoryRepository(repo.session, bangumi);
      runtime = createTestRuntime(
        account: repo.session,
        bangumi: bangumi,
        collections: repo,
        history: history,
      );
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
      await tester.pumpWidget(
        AppScope(
          runtime: runtime,
          child: const MaterialApp(home: LibraryPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('分集记录 · 3')), findsOneWidget);
      await tester.tap(find.byTooltip('选择删除历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Show'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(history.getHistoryList(), hasLength(rows.length));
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
  });
}
