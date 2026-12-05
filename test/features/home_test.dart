import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_filter.dart';
import 'package:baka/pages/home/home_controller.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/widgets/common/refresh.dart';
import 'package:baka/widgets/home/rank_section.dart';
import 'package:baka/widgets/home/swiper_banner.dart';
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
      var first = Completer<http.Response>();
      final second = Completer<http.Response>();
      final secondStarted = Completer<void>();
      final offsets = <String>[];
      final latestOffsets = <String>[];
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        client: MockClient((request) async {
          if (request.method == 'POST') {
            latestOffsets.add(request.url.queryParameters['offset']!);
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
        http.Response(
          '{"data":[{"subject":{"id":1,"name":"First",'
          '"images":{"large":"cover","common":"thumbnail"}}}]}',
          200,
        ),
      );
      await Future.wait([initial, duplicate, secondStarted.future]);
      expect(home.feed.value.single['bgmId'], 1);
      expect(home.feed.value.single['bgmImageUrl'], 'cover');
      expect(home.feed.value.single['bgmThumbnailUrl'], 'thumbnail');
      await home.selectFilter(AnimeFilter.presets[1]);
      second.complete(
        http.Response('{"data":[{"subject":{"id":2,"name":"Stale"}}]}', 200),
      );
      expect(await more, isTrue);
      expect(home.feed.value.single['bgmId'], 3);
      expect(offsets, ['0', '21']);

      await home.selectFilter(AnimeFilter.presets.first);
      first = Completer<http.Response>();
      final refreshing = home.loadFeed(force: true);
      final queuedScroll = home.loadMore();
      await home.selectFilter(AnimeFilter.presets[1]);
      first.complete(http.Response('{"data":[]}', 200));
      await refreshing;
      await queuedScroll;
      expect(latestOffsets, ['0']);
      expect(home.feed.value.single['bgmId'], 3);
    },
  );

  testWidgets('desktop banner stays idle between slide changes', (
    tester,
  ) async {
    final requested = <String>[];
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient((request) async {
        requested.add(request.url.queryParameters['bgm_id']!);
        return http.Response('{"code":0,"data":{}}', 200);
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: WindowsHeroBanner(
            items: [
              {'title': 'First', 'bgmId': 101},
              {'title': 'Second', 'bgmId': 102},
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
    expect(requested, ['101']);
    expect(find.text('First'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Second'), findsOneWidget);
    expect(requested, ['101', '102']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('feed card reads the episode field from Bangumi metadata', () {
    String tag(String info) =>
        resolvePostCardMeta({'source': 'bgm', 'info': info}).tagText;
    expect(tag('TV / 12话 / 2026'), '12话');
    expect(tag('TV / 2026'), isEmpty);
  });

  testWidgets(
    'scrolling a new filter can paginate while the old request is still pending',
    (tester) async {
      final filter = ValueNotifier(0);
      final pages = <Completer<bool>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RefreshWrapper(
              showInitialIndicator: false,
              loadMoreResetListenable: filter,
              onRefresh: () async {},
              onLoadMore: () {
                final request = Completer<bool>();
                pages.add(request);
                return request.future;
              },
              child: ListView.builder(
                itemExtent: 100,
                itemCount: 12,
                itemBuilder: (_, i) => Text('Row $i'),
              ),
            ),
          ),
        ),
      );
      final list = find.byType(ListView);
      await tester.drag(list, const Offset(0, -150));
      expect(pages, hasLength(1));
      filter.value++;
      await tester.drag(list, const Offset(0, -100));
      expect(pages, hasLength(2));
      pages.first.complete(false);
      await tester.pump();
      await tester.drag(list, const Offset(0, -50));
      expect(pages, hasLength(2));
      pages.last.complete(true);
      await tester.pump();
      await tester.drag(list, const Offset(0, -50));
      expect(pages, hasLength(3));
      pages.last.complete(false);
      await tester.pumpWidget(const SizedBox.shrink());
      filter.dispose();
    },
  );

  testWidgets(
    'banner keeps a horizontal drag across an equal-length data refresh',
    (tester) async {
      final items = [
        for (var i = 0; i < 6; i++) {'title': 'Slide $i'},
      ];
      Widget banner(List<Map> data) => MaterialApp(
        home: Scaffold(
          body: SizedBox(height: 220, child: SwiperBanner(swiperData: data)),
        ),
      );
      await tester.pumpWidget(banner(items));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(CarouselView)),
      );
      await gesture.moveBy(const Offset(-250, 0));
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      final pixels = position.pixels;
      await tester.pumpWidget(banner(List.of(items)));
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position,
        same(position),
      );
      expect(position.pixels, pixels);
      await gesture.moveBy(const Offset(-400, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Slide 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rank rail can jump across a thousand posters without building intervening titles',
    (tester) async {
      final items = _TrackedList([
        for (var i = 0; i < 1000; i++) {'title': 'Rank $i'},
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RankSection(
              items: items,
              selectedIndex: 0,
              onTypeChanged: (_) {},
            ),
          ),
        ),
      );
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Rank 999'), findsOneWidget);
      expect(find.text('Rank 0', skipOffstage: false), findsNothing);
      expect(items.visited.length, lessThan(25));
    },
  );
}

class _TrackedList<T> extends UnmodifiableListView<T> {
  _TrackedList(super.source);
  final visited = <int>{};

  @override
  T operator [](int index) {
    visited.add(index);
    return super[index];
  }
}
