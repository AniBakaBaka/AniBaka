import 'dart:async';
import 'dart:typed_data';

import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_filter.dart';
import 'package:baka/pages/home/home_controller.dart';
import 'package:baka/widgets/platform/windows/windows_home_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
  });

  test(
    'pagination waits for the first page and discards a superseded page',
    () async {
      await Hive.openBox<Map>(AppStorage.homeCacheBoxName, bytes: Uint8List(0));
      addTearDown(Hive.close);
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      final secondStarted = Completer<void>();
      final offsets = <String>[];
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        client: MockClient((request) async {
          if (request.method == 'POST') {
            return http.Response('{"data":[{"id":3,"name":"Latest"}]}', 200);
          }
          final offset = request.url.queryParameters['offset']!;
          offsets.add(offset);
          if (offset == '0') return first.future;
          secondStarted.complete();
          return second.future;
        }),
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
      addTearDown(apiTransport.close);
      final home = HomeController();
      addTearDown(home.dispose);
      final initial = home.loadFeed();
      final duplicate = home.loadFeed();
      final more = home.loadMore();
      first.complete(
        http.Response('{"data":[{"subject":{"id":1,"name":"First"}}]}', 200),
      );
      await Future.wait([initial, duplicate, secondStarted.future]);
      expect(home.feed.value.single['bgmId'], 1);
      await home.selectFilter(AnimeFilter.presets[1]);
      second.complete(
        http.Response('{"data":[{"subject":{"id":2,"name":"Stale"}}]}', 200),
      );
      expect(await more, isTrue);
      expect(home.feed.value.single['bgmId'], 3);
      expect(offsets, ['0', '21']);
    },
  );

  testWidgets('desktop banner stays idle between slide changes', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: WindowsHeroBanner(
            items: [
              {'title': 'First'},
              {'title': 'Second'},
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    var scheduled = 0;
    for (var frame = 0; frame < 120; frame++) {
      if (tester.binding.hasScheduledFrame) scheduled++;
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scheduled, 0);
    expect(find.text('First'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Second'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
