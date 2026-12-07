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
import 'package:baka/widgets/common/skeletonizer.dart';
import 'package:baka/widgets/home/rank_section.dart';
import 'package:baka/widgets/home/swiper_banner.dart';
import 'package:baka/widgets/platform/windows/windows_home_page.dart';
import 'package:baka/widgets/platform/windows/windows_home_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_dependencies.dart';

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

  test('分页失败可重试，空页结束后滚动不再发请求', () async {
    await Hive.openBox<Map>(AppStorage.homeCacheBoxName, bytes: Uint8List(0));
    addTearDown(Hive.close);
    final offsets = <String>[];
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient((request) async {
        final offset = request.url.queryParameters['offset']!;
        offsets.add(offset);
        if (offset == '0') {
          return http.Response(
            '{"data":[{"subject":{"id":1,"name":"A"}}]}',
            200,
          );
        }
        if (offsets.length == 2) return http.Response('rate limited', 429);
        return http.Response('{"data":[]}', 200);
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    final home = HomeController();
    addTearDown(home.dispose);
    await home.loadFeed(force: true);
    expect(await home.loadMore(), isTrue);
    expect(await home.loadMore(), isFalse);
    expect(await home.loadMore(), isFalse);
    expect(offsets, ['0', '21', '21']);
    await home.loadFeed(force: true);
    expect(home.hasMore, isTrue);
  });

  testWidgets('desktop banner stays idle between slide changes', (
    tester,
  ) async {
    final requested = <String>[];
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient((request) async {
        requested.add(request.url.queryParameters['bgm_id']!);
        return http.Response('{"code":0,"data":null}', 200);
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
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsHeroBanner(
            items: [
              for (final id in [101, 102]) {'title': '刷新 $id', 'bgmId': id},
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('刷新 102'), findsOneWidget);
    expect(requested, ['101', '102']);
    // The refresh arrived 170 ms into the second slide.
    await tester.pump(const Duration(milliseconds: 6900));
    expect(find.text('刷新 101'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('feed card reads the episode field from Bangumi metadata', () {
    String tag(String info) =>
        resolvePostCardMeta({'source': 'bgm', 'info': info}).tagText;
    expect(tag('TV / 12话 / 2026'), '12话');
    expect(tag('TV / 2026'), isEmpty);
  });

  testWidgets('桌面窗口缩放重排发现网格，换榜从首项开始', (tester) async {
    configurePlaybackServices();
    final cache = await Hive.openBox<Map>(
      AppStorage.homeCacheBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(cache.close);
    final home = HomeController();
    addTearDown(home.dispose);
    final ranks = [
      for (var i = 0; i < 20; i++) {'title': '排名 $i'},
    ];
    home.ranks.value = [ranks, ranks, null, null];
    home.feed.addPage([
      {'title': '发现 A'},
      {'title': '发现 B'},
    ]);
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: WindowsHomePage(svc: home, onRefresh: () async {}),
      ),
    );
    final first = find.text('发现 A');
    final second = find.text('发现 B');
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    final rail = find.descendant(
      of: find.byType(WindowsShelf),
      matching: find.byType(ListView),
    );
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find.descendant(of: rail, matching: find.byType(Scrollable)),
        )
        .position;
    position().jumpTo(600);
    await tester.pumpAndSettle();
    await tester.tap(find.text('季榜'));
    await tester.pumpAndSettle();
    expect(position().pixels, 0);
    await tester.binding.setSurfaceSize(const Size(360, 1200));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(first).dx, tester.getTopLeft(second).dx);
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));
  });

  testWidgets(
    'pull to refresh waits for pagination and reopens an exhausted list',
    (tester) async {
      final page = Completer<bool>();
      var pages = 0;
      var refreshes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RefreshWrapper(
              showInitialIndicator: false,
              onRefresh: () async {
                refreshes++;
              },
              onLoadMore: () {
                pages++;
                return page.future;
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
      expect(pages, 1);
      final refresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      expect(refreshes, 0);
      page.complete(false);
      await refresh;
      expect(refreshes, 1);
      await tester.drag(list, const Offset(0, -50));
      expect(pages, 2);
    },
  );

  testWidgets('skeletons share one frame callback and stop when hidden', (
    tester,
  ) async {
    Widget skeletons(bool active) => MediaQuery(
      data: const MediaQueryData(),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: TickerMode(
          enabled: active,
          child: const Column(
            children: [
              AppSkeletonizer(child: SizedBox.square(dimension: 30)),
              AppSkeletonizer(child: SizedBox.square(dimension: 30)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(skeletons(true));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(skeletons(false));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(skeletons(true));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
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

  testWidgets('排行榜在大字号下容纳两行标题和分档按钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 320,
                child: RankSection(
                  items: const [
                    {'title': '一个需要折行的标题'},
                  ],
                  selectedIndex: 0,
                  onTypeChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('日榜'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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
