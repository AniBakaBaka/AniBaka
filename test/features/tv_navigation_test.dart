import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/playback/presentation/layouts/tv_player_layout.dart';
import 'package:baka/playback/presentation/panels/tv_settings_panel.dart';
import 'package:baka/playback/presentation/player_view.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/widgets/platform/tv/tv_anime_detail.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';

import '../support/app_dependencies.dart';

class _OpenedSession extends PlaybackSession {
  _OpenedSession({
    required super.content,
    required super.controller,
    required super.party,
  }) : super(onNotice: (message, {isError = false}) => fail(message));

  @override
  bool get hasOpenedMedia => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    configurePlaybackServices();
  });

  testWidgets('详情按需读取 Bangumi 目录，系统返回保留详情和收藏状态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1600, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final box = await Hive.openBox<Map>(
      AppStorage.collectionsBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(box.close);
    var episodeLoads = 0;
    apiTransport = ApiTransport(
      session: collections.session,
      client: MockClient((request) async {
        if (request.url.path == '/v0/episodes') {
          episodeLoads++;
          return http.Response(
            '{"total":1,"data":[{"sort":7.0,"name_cn":"","name":"Seven"}]}',
            200,
          );
        }
        return http.Response('{"code":0,"data":null}', 200);
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    await tester.pumpWidget(
      const MaterialApp(
        home: TvAnimeDetailPlaceholder(
          data: {
            'source': 'bgm',
            'title': 'Test',
            'bgmDetailData': <String, dynamic>{'id': 7301},
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(episodeLoads, 0);
    await tester.tap(find.text('未收藏'));
    await tester.pumpAndSettle();
    expect((await collections.find(bgmId: 7301))?.status, 3);
    await tester.tap(find.byIcon(Icons.grid_view_rounded));
    await tester.pumpAndSettle();
    expect(episodeLoads, 1);
    expect(find.text('EP 7'), findsOneWidget);
    expect(find.text('线路'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TvEpisodeSelector), findsNothing);
    expect(find.text('在看'), findsWidgets);
    await tester.tap(find.byIcon(Icons.star_rounded).first);
    await tester.pumpAndSettle();
    expect(await collections.find(bgmId: 7301), isNull);
  });

  testWidgets('剧照按真实集号合并请求，倒序和线路选择保留片源下标', (tester) async {
    final fetched = <String>[];
    apiTransport = ApiTransport(
      session: apiTransport.session,
      client: MockClient((request) async {
        final ep = request.url.queryParameters['ep']!;
        fetched.add(ep);
        return http.Response('{"code":0,"data":{"name":"Still $ep"}}', 200);
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    final request = PlaybackRequest(
      source: 'test',
      episodes: const [
        PlaybackEpisode(title: 'EP7', lines: ['a', '', 'c']),
        PlaybackEpisode(title: 'SP', lines: []),
        PlaybackEpisode(title: 'EP3', lines: ['b']),
      ],
      sourceNames: ['A', 'B', 'C'],
    );
    int? selected;
    int? line;
    Widget picker({ValueChanged<int>? onLine}) => MaterialApp(
      home: Scaffold(
        body: TvEpisodeSelector(
          request: request,
          tmdbId: 887,
          onEpisodeSelected: (index) => selected = index,
          onUrlChanged: onLine,
          onClose: () {},
        ),
      ),
    );
    await tester.pumpWidget(picker());
    await tester.pumpAndSettle();
    expect(fetched, unorderedEquals(['3', '7']));
    expect(find.text('线路'), findsNothing);
    expect(find.text('Still 7'), findsNWidgets(2));
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('EP 7')).dx,
      lessThan(tester.getCenter(find.text('EP 3')).dx),
    );
    await tester.tap(find.text('EP 3'));
    expect(selected, 2);
    await tester.pumpWidget(picker(onLine: (index) => line = index));
    await tester.tap(find.text('线路'));
    await tester.pumpAndSettle();
    expect(find.text('B'), findsNothing);
    await tester.tap(find.text('C'));
    expect(line, 3);
    expect(fetched, hasLength(2));

    final season = PlaybackRequest(
      source: 'test',
      episodeIndex: 750,
      episodes: List.generate(
        1000,
        (i) => PlaybackEpisode(title: 'EP ${i + 1}', lines: const []),
      ),
    );
    fetched.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TvEpisodeSelector(
            request: season,
            tmdbId: 888,
            onEpisodeSelected: (index) => selected = index,
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('EP 751').hitTestable(), findsOneWidget);
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('EP 751'));
    expect(selected, 750);
    expect(fetched.where((ep) => ep == '751'), hasLength(1));
    expect(fetched.length, lessThan(20));
  });

  testWidgets('弹幕设置跟随控制器，长按连续调节在边界停止且关闭时保存', (tester) async {
    final danmaku = DanmakuController();
    final controller = PlaybackController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TvSettingsPanel(
            controller: controller,
            danmakuController: danmaku,
            onClose: () => fail('调节设置时不应关闭面板'),
          ),
        ),
      ),
    );
    await tester.pump();
    final visibility = tester.widget(find.text('显示弹幕'));
    danmaku.updateOption(danmaku.option.copyWith(fontSize: 32));
    await tester.pump();
    expect(find.text('32'), findsOneWidget);
    expect(tester.widget(find.text('显示弹幕')), same(visibility));
    Focus.of(tester.element(find.text('弹幕字号'))).requestFocus();
    await tester.pump();
    var changes = 0;
    danmaku.options.addListener(() => changes++);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(danmaku.option.fontSize, 36);
    expect(changes, 2);
    expect(Instances.sp.getString('danmaku_settings'), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    final restored = DanmakuController()..loadSettings();
    expect(restored.option.fontSize, 36);
    restored.dispose();
    await controller.dispose();
    danmaku.dispose();
  });

  testWidgets('遥控器从播放器焦点快进，返回逐层关闭选集和控制栏', (tester) async {
    Instances.isTV = true;
    addTearDown(() => Instances.isTV = false);
    final controller = PlaybackController();
    final content = PlaybackContent(
      request: PlaybackRequest(
        source: '_local',
        episodes: const [
          PlaybackEpisode(title: 'EP1', lines: ['video']),
        ],
      ),
      sources: sourceRepository,
      collections: collections,
      history: historyRepository,
    );
    final party = WatchPartyService(session: historyRepository.session);
    final session = _OpenedSession(
      content: content,
      controller: controller,
      party: party,
    );
    controller.attachDanmaku(session.danmaku);
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(minutes: 1),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TvPlayerLayout(session: session, onWatchPartyPressed: () {}),
      ),
    );
    final gesture = find.byWidgetPredicate(
      (w) => w is GestureDetector && w.onHorizontalDragStart != null,
    );
    Focus.of(tester.element(gesture.first)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    expect(controller.timeline.value.position.inSeconds, 10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.text('快进10s'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(find.byType(TvEpisodeSelector), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(TvEpisodeSelector), findsNothing);
    expect(find.text('快进10s'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('快进10s'), findsNothing);
    expect(find.byType(BakaPlayer), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await session.dispose();
    await party.dispose();
  });
}
