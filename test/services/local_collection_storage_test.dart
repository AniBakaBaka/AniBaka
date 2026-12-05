import 'dart:convert';
import 'dart:io';

import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late BangumiSession bangumi;
  late CollectionRepository repo;

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'baka_collection_storage',
    );
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    final account = AccountSession(prefs, refreshTokens: (_) async => null);
    bangumi = BangumiSession(account, BangumiApi());
    addTearDown(bangumi.api.close);
    repo = CollectionRepository(account, bangumi);
  });

  test('迁移可重入，修改和删除只写目标行，重开后保持顺序', () async {
    const legacyKey = 'local_anime_collections_v1';
    final legacy = jsonEncode([
      {
        'post_id': 7,
        'status': 3,
        'tags': ' TV,原创，TV  ',
        'ep_watched': 4,
        'bgm_sync_owner': 'test',
      },
      {'bgm_id': 7, 'status': 1},
      {'status': 4, 'post_title': '无编号'},
    ]);
    await prefs.setString(legacyKey, legacy);
    await AppStorage.open(AppStorage.collectionsBoxName);
    final box = AppStorage.collectionsBox;
    // 模拟旧版列表只写入了第一条就退出。
    await box.put(0, {'post_id': 7, 'status': 3});
    final other = CollectionRepository(repo.session, bangumi);
    await Future.wait([repo.getAll(), other.getAll()]);
    expect(prefs.containsKey(legacyKey), isFalse);
    expect(box.keys.whereType<int>(), [0, 1, 2]);
    final first = (await repo.getAll()).first;
    expect(first.tags, ['TV', '原创']);
    expect(first.epWatched, 4);
    expect(first.bgmSyncOwner, 'test');

    final events = <BoxEvent>[];
    final subscription = box.watch().listen(events.add);
    await repo.addOrUpdate(
      const AnimeCollection(postId: 7, bgmId: 81, status: 2),
      statusOnly: true,
    );
    await other.delete((await other.find(bgmId: 7))!);
    await other.addOrUpdate(const AnimeCollection(bgmId: 82, status: 3));
    await subscription.cancel();
    expect(events.map((event) => (event.key, event.deleted)), [
      (0, false),
      (1, true),
      (3, false),
    ]);
    await box.close();
    // Hive 已落盘、旧键尚在时重启也不能复活已删除的条目。
    await prefs.setString(legacyKey, legacy);
    final restored = await repo.getAll();
    expect(restored.map((item) => item.bgmId), [81, null, 82]);
    expect(restored[0].status, 2);
    expect(restored[0].epWatched, 4);
    expect(restored[1].postTitle, '无编号');
    expect(prefs.containsKey(legacyKey), isFalse);
  });

  test('旧记录解析失败后保留原文，可在同一个仓库重试迁移', () async {
    const key = 'local_anime_collections_v1';
    const broken = '[{"bgm_id":1,"status":1},{}]';
    await prefs.setString(key, broken);
    await expectLater(repo.getAll(), throwsA(isA<TypeError>()));
    expect(prefs.getString(key), broken);
    expect(AppStorage.collectionsBox.isEmpty, isTrue);
    await prefs.setString(key, '[{"bgm_id":1,"status":1}]');
    expect((await repo.getAll()).single.bgmId, 1);
  });

  test('一千条收藏中并发编辑两条，Hive 只收到两次写入', () async {
    await repo.storeAll(
      Iterable.generate(1000, (i) => AnimeCollection(bgmId: i + 1, status: 1)),
    );
    final box = AppStorage.collectionsBox;
    final events = <BoxEvent>[];
    final sub = box.watch().listen(events.add);
    final other = CollectionRepository(repo.session, bangumi);
    await Future.wait([
      repo.storeAll([
        const AnimeCollection(bgmId: 501, status: 2),
        const AnimeCollection(bgmId: 501, status: 3),
      ]),
      other.addOrUpdate(const AnimeCollection(bgmId: 801, status: 4)),
    ]);
    await repo.storeAll([const AnimeCollection(bgmId: 501, status: 3)]);
    await sub.cancel();
    expect(events.map((event) => event.key), unorderedEquals([500, 800]));
    expect(box.get(500)!['status'], 3);
    expect(box.get(800)!['status'], 4);
    expect(box.length, 1000);
  });

  test('Bangumi 刷新只写入变更和新增项，只删除已移除项', () async {
    await prefs.setString('bangumi_access_token', 'token');
    await prefs.setString(
      'bangumi_account',
      '{"username":"test","nickname":"Test"}',
    );
    var statuses = {1: 3, 2: 1, 3: 2};
    final api = BangumiApi(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'total': 3,
            'data': [
              for (final row in statuses.entries)
                {
                  'subject_id': row.key,
                  'type': row.value,
                  'rate': 0,
                  'ep_status': 0,
                  'private': false,
                  'tags': [],
                },
            ],
          }),
          200,
        ),
      ),
    );
    addTearDown(api.close);
    final synced = CollectionRepository(
      repo.session,
      BangumiSession(repo.session, api),
    );
    await synced.refreshFromBangumi();
    statuses = {1: 3, 2: 3, 4: 3};
    final box = AppStorage.collectionsBox;
    final events = <BoxEvent>[];
    final sub = box.watch().listen(events.add);
    await synced.refreshFromBangumi();
    await synced.refreshFromBangumi();
    await sub.cancel();
    expect(
      events.map((event) => (event.key, event.deleted)),
      unorderedEquals([(1, false), (2, true), (3, false)]),
    );
    await box.close();
    expect(
      (await synced.getAll(refreshBangumi: false)).map((item) => item.bgmId),
      [1, 2, 4],
    );
  });
}
