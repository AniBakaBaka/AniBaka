import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:baka/app/app_routes.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/app_state.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/home/home_page.dart';
import 'package:baka/pages/library/library_page.dart';
import 'package:baka/pages/mine/mine_page.dart';
import 'package:baka/pages/download/download_page.dart';
import 'package:baka/pages/schedule/update_schedule_page.dart';
import 'package:baka/pages/thread/thread_page.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/navigation/bottom_navigation.dart';
import 'package:baka/widgets/platform/macos/macos_title_bar.dart';
import 'package:baka/widgets/platform/windows/windows_sidebar.dart';
import 'package:baka/widgets/platform/windows/windows_title_bar.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:fluttertoast/fluttertoast.dart';

class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  static final Set<PointerDeviceKind> _dragDevices =
      Set<PointerDeviceKind>.unmodifiable({
        ...const MaterialScrollBehavior().dragDevices,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      });

  @override
  Set<PointerDeviceKind> get dragDevices => _dragDevices;
}

class BakaApp extends StatelessWidget {
  const BakaApp({super.key});

  @override
  Widget build(BuildContext context) {
    final appState = AppScope.of(context).appState;
    return ListenableBuilder(
      listenable: appState.themeListenable,
      builder: (context, _) {
        final mode = Instances.isTV
            ? ThemeMode.dark
            : appState.currentThemeMode;
        final brightness = switch (mode) {
          ThemeMode.system => MediaQuery.platformBrightnessOf(context),
          ThemeMode.light => Brightness.light,
          ThemeMode.dark => Brightness.dark,
        };
        Widget buildApp(ColorScheme? light, ColorScheme? dark) {
          return MaterialApp(
            // Preserve the active navigator when switching dynamic color on/off.
            key: GlobalObjectKey(appState),
            debugShowCheckedModeBanner: false,
            scrollBehavior: const AppScrollBehavior(),
            navigatorKey: Instances.navigatorKey,
            onGenerateRoute: buildAppRoute,
            scaffoldMessengerKey: scaffoldMessengerKey,
            themeMode: mode,
            theme: AppTheme.resolve(
              fontFamily: appState.fontFamily,
              fontWeight: appState.fontWeight,
              brightness: brightness,
              dynamicColorScheme: brightness == Brightness.dark ? dark : light,
            ),
            home: const MyHomePage(),
            title: 'Baka',
            builder: (context, child) => ListenableBuilder(
              listenable: appState.displayListenable,
              builder: (context, _) {
                final mediaQuery = MediaQuery.of(context);
                return MediaQuery(
                  data: mediaQuery.copyWith(
                    textScaler: TextScaler.linear(appState.fontScale),
                    disableAnimations:
                        mediaQuery.disableAnimations ||
                        appState.reduceVisualEffects,
                  ),
                  child: child!,
                );
              },
            ),
          );
        }

        return appState.dynamicColor && !Instances.isTV
            ? DynamicColorBuilder(builder: buildApp)
            : buildApp(null, null);
      },
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key});

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> with WidgetsBindingObserver {
  static const List<AppNavItem> _navItems = [
    AppNavItem(iconPath: 'assets/compass', label: '番组'),
    AppNavItem(iconPath: '', label: '更新', iconData: Icons.timeline),
    AppNavItem(iconPath: 'assets/message-circle', label: 'BAKA'),
    AppNavItem(iconPath: 'assets/smiling-face', label: '我的'),
  ];

  late final AppState _appState = AppScope.of(context).appState;

  /// Keep visited tabs mounted during normal navigation.
  final _pages = List<Widget?>.filled(
    Instances.isDesktopPlatform ? 6 : 4,
    null,
  );

  int _lastBackPressTime = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    final current = _appState.currentPageIndex.value;
    setState(() {
      for (var i = 0; i < _pages.length; i++) {
        if (i != current) _pages[i] = null;
      }
    });
  }

  void _onPopInvoked(bool didPop, Object? result) {
    if (didPop) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastBackPressTime > 1000) {
      showSnackBar('再按一次退出应用', gravity: ToastGravity.CENTER);
      _lastBackPressTime = now;
    } else {
      AppScope.of(context).close().whenComplete(SystemNavigator.pop);
    }
  }

  /// Hides the navigation bar while content scrolls down. User scroll
  /// notifications only arrive when the drag direction changes.
  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.metrics.axis == Axis.vertical &&
        notification.direction != ScrollDirection.idle) {
      _appState.showBottomNav(
        notification.direction == ScrollDirection.forward,
      );
    }
    return false;
  }

  Widget _pageAt(int index) {
    final cached = _pages[index];
    if (cached != null) return cached;
    final page = Instances.isDesktopPlatform
        ? switch (index) {
            0 => const HomePage(),
            1 => const ThreadPage(),
            2 => MinePage(
              onOpenLibrary: (index) =>
                  _appState.changePage(index == 1 ? 3 : 4),
              onOpenDownloads: () => _appState.changePage(5),
            ),
            3 => const LibraryPage(initialIndex: 1, embedded: true),
            4 => const LibraryPage(embedded: true),
            _ => const DownloadManagerPage(embedded: true),
          }
        : switch (index) {
            0 => const HomePage(),
            1 => const UpdateSchedulePage(),
            2 => const ThreadPage(),
            _ => const MinePage(),
          };
    final content = RepaintBoundary(child: page);
    // 片库与下载重新进入时读取最新数据，离开后释放页面监听与列表状态。
    if (Instances.isDesktopPlatform && index >= 3) return content;
    return _pages[index] = content;
  }

  @override
  Widget build(BuildContext context) {
    if (Instances.isTV) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: _onPopInvoked,
        child: const Scaffold(
          backgroundColor: Color(0xFF0D0D0D),
          body: HomePage(),
        ),
      );
    }

    final desktop = Instances.isDesktopPlatform;
    final pages = ValueListenableBuilder<int>(
      valueListenable: _appState.currentPageIndex,
      builder: (context, current, _) => IndexedStack(
        index: current,
        children: [
          for (var i = 0; i < _pages.length; i++)
            TickerMode(
              enabled: i == current,
              child: i == current
                  ? _pageAt(i)
                  : _pages[i] ?? const SizedBox.shrink(),
            ),
        ],
      ),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _onPopInvoked,
      child: Scaffold(
        extendBody: !desktop,
        body: desktop
            ? Column(
                children: [
                  if (Platform.isWindows) const WindowsTitleBar(),
                  if (Platform.isMacOS) const MacOSTitleBar(title: 'Baka'),
                  Expanded(
                    child: Row(
                      children: [
                        ValueListenableBuilder<int>(
                          valueListenable: _appState.currentPageIndex,
                          builder: (_, current, _) => WindowsSidebar(
                            currentPageIndex: current,
                            onPageChange: _appState.changePage,
                          ),
                        ),
                        Expanded(child: pages),
                      ],
                    ),
                  ),
                ],
              )
            : NotificationListener<UserScrollNotification>(
                onNotification: _onUserScroll,
                child: pages,
              ),
        bottomNavigationBar: desktop
            ? null
            : ListenableBuilder(
                listenable: Listenable.merge([
                  _appState.isBottomNavVisible,
                  _appState.currentPageIndex,
                ]),
                builder: (_, _) => AppBottomNavigation(
                  visible: _appState.isBottomNavVisible.value,
                  currentIndex: _appState.currentPageIndex.value,
                  onTap: _appState.changePage,
                  items: _navItems,
                ),
              ),
      ),
    );
  }
}
