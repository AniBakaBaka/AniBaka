import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/thread/thread_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'refresh supersedes pagination and only page one enters the cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      final cache = await Hive.openBox<Map>(
        AppStorage.threadCommentsBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      final pages = <int>[];
      http.Response response(Iterable<int> ids) => http.Response(
        jsonEncode({
          'code': 0,
          'data': [
            for (final id in ids) {'id': id},
          ],
        }),
        200,
      );
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        version: 'test',
        client: MockClient((request) async {
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          if (pages.length == 2) {
            started.complete();
            return pending.future;
          }
          if (page == 2) return response([20, 21]);
          return response(
            List.generate(20, (i) => i + (pages.length == 1 ? 0 : 1)),
          );
        }),
      );
      addTearDown(apiTransport.close);
      final tab = ThreadController(6);
      addTearDown(tab.dispose);
      await tab.load();
      final stale = tab.load();
      expect(tab.load(), same(stale));
      await started.future;
      await tab.load(refresh: true);
      pending.complete(response([99]));
      await stale;
      await tab.load();
      expect(pages, [1, 2, 1, 2]);
      expect(tab.comments.map((c) => c['id']), List.generate(21, (i) => i + 1));
      expect(cache.get('raw_comments_6')!['data'], hasLength(20));
      expect(tab.hasMore, isFalse);
    },
  );
}
