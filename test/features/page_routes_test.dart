import 'package:baka/app/app_routes.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/presentation/player_page.dart';
import 'package:baka/widgets/navigation/bottom_navigation.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('从嵌套导航替换播放页时保留播放请求和选集参数', (tester) async {
    final root = GlobalKey<NavigatorState>();
    final request = PlaybackRequest(source: '_local');
    late PlayerPage player;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        onGenerateRoute: (settings) {
          // Inspect the real route's page without starting the native player.
          final route = buildAppRoute(settings) as MaterialPageRoute<void>;
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (context) {
              player = route.builder(context) as PlayerPage;
              return const Text('播放中');
            },
          );
        },
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (context) => TextButton(
              onPressed: () => NavigationService.toPlayback(
                context,
                request,
                posIndex: 3,
                autoMatch: false,
                popFirst: true,
              ),
              child: const Text('播放'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('播放'));
    await tester.pumpAndSettle();

    expect(find.text('播放中'), findsOneWidget);
    expect(root.currentState!.canPop(), isFalse);
    expect(player.request, same(request));
    expect(player.posIndex, 3);
    expect(player.autoMatch, isFalse);
  });

  testWidgets('导航栏隐藏时丢弃进行中的拖动，恢复后仍可点击', (tester) async {
    final selected = <int>[];
    Widget shell(bool visible) => MaterialApp(
      home: Scaffold(
        bottomNavigationBar: AppBottomNavigation(
          currentIndex: 0,
          visible: visible,
          onTap: selected.add,
          items: const [
            AppNavItem(iconPath: '', iconData: Icons.home, label: '首页'),
            AppNavItem(iconPath: '', iconData: Icons.person, label: '我的'),
          ],
        ),
      ),
    );
    await tester.pumpWidget(shell(true));
    final drag = await tester.startGesture(tester.getCenter(find.text('首页')));
    await drag.moveTo(tester.getCenter(find.text('我的')));
    await tester.pump();
    await tester.pumpWidget(shell(false));
    await drag.up();
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    await tester.pumpWidget(shell(true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    expect(selected, [1]);
  });

  testWidgets('输入弹窗仅在提交时返回本次输入', (tester) async {
    late Future<String?> result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  result = showAppInputDialog(context, title: '名称'),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    for (final action in ['取消', '确定', '键盘']) {
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), action);
      if (action == '键盘') {
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else {
        await tester.tap(find.text(action).last);
      }
      await tester.pumpAndSettle();
      expect(await result, action == '取消' ? null : action);
    }
  });

  testWidgets(
    'card motion stays continuous through interrupted and gesture pops',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      final tile = GlobalKey();
      final detail = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: ThemeData(
            platform: TargetPlatform.android,
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: ContainerPageTransitionsBuilder(),
              },
            ),
          ),
          home: Center(
            child: SizedBox(
              key: tile,
              width: 100,
              height: 150,
              child: const TransitionOriginClip(
                borderRadius: BorderRadius.all(Radius.circular(12)),
                child: ColoredBox(color: Colors.blue),
              ),
            ),
          ),
        ),
      );
      void open() {
        MobileRouteBinding.useClip(tile.currentContext!);
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => SizedBox.expand(key: detail)),
        );
      }

      open();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final partial = tester.getTopLeft(find.byKey(detail));
      expect(partial.dy, greaterThan(0));
      navigator.currentState!.pop();
      await tester.pump();
      expect(tester.getTopLeft(find.byKey(detail)), partial);
      await tester.pumpAndSettle();
      expect(detail.currentContext, isNull);

      open();
      await tester.pumpAndSettle();
      final pageContext = detail.currentContext;
      Future<void> gesture(String method, [double? progress]) async {
        final message = MethodCall(
          method,
          progress == null
              ? null
              : {
                  'touchOffset': [5.0, 300.0],
                  'swipeEdge': 0,
                  'progress': progress,
                },
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(message),
          (_) {},
        );
        await tester.pump();
      }

      for (final commit in [false, true]) {
        await gesture('startBackGesture', 0);
        await gesture('updateBackGestureProgress', 0.4);
        final releasedAt = tester.getTopLeft(find.byKey(detail));
        expect(releasedAt.dy, greaterThan(0));
        await gesture(commit ? 'commitBackGesture' : 'cancelBackGesture');
        expect(tester.getTopLeft(find.byKey(detail)), releasedAt);
        await tester.pumpAndSettle();
        expect(detail.currentContext, commit ? isNull : same(pageContext));
      }
    },
  );
}
