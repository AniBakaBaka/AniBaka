import 'dart:async';

import 'package:baka/instance.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/domain/danmaku_item.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/integrations/media_session.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/player_view.dart';
import 'package:baka/playback/presentation/controls/bottom_control.dart';
import 'package:baka/playback/presentation/controls/player_info_hud.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DanmakuSyncCounter implements DanmakuListener {
  int syncCount = 0;
  final injected = <DanmakuItem>[];
  Duration lastPosition = Duration.zero;

  @override
  void onDanmakuTimeSync(Duration position, {bool reposition = false}) {
    syncCount++;
    lastPosition = position;
  }

  @override
  void onDanmakuInject(DanmakuItem item) => injected.add(item);
  @override
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous) {}
}

class _StatsPlayback extends PlaybackController {
  int reads = 0;

  @override
  Future<Map<String, String>> loadTechnicalInfo() async {
    reads++;
    return const {};
  }
}

class _SelectionPlayback extends PlaybackController {
  int pauses = 0;
  Completer<void>? pauseGate;
  final seeks = <Duration>[];

  @override
  Future<void> pause({bool remote = false}) async {
    pauses++;
    await pauseGate?.future;
    await super.pause(remote: remote);
  }

  @override
  Future<void> seek(Duration target, {bool remote = false}) {
    seeks.add(target);
    return super.seek(target, remote: remote);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('切到后台只暂停一次，短暂失焦和关闭开关时继续播放', () async {
    final controller = _SelectionPlayback();
    addTearDown(controller.dispose);
    controller.core.value = controller.core.value.copyWith(playing: true);
    controller.handleAppLifecycleState(AppLifecycleState.inactive);
    expect(controller.pauses, 0);
    controller.handleAppLifecycleState(AppLifecycleState.hidden);
    controller.handleAppLifecycleState(AppLifecycleState.paused);
    expect(controller.pauses, 1);
    controller.handleAppLifecycleState(AppLifecycleState.resumed);
    await controller.updatePreferences(
      controller.preferences.value.copyWith(pauseInBackground: false),
      persist: false,
    );
    controller.handleAppLifecycleState(AppLifecycleState.paused);
    expect(controller.pauses, 1);
  });

  test(
    'OP/ED seek broadcasts and undo restores the exact prior position',
    () async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      final controller = PlaybackController();
      controller.timeline.value = controller.timeline.value.copyWith(
        position: const Duration(milliseconds: 12456),
        duration: const Duration(minutes: 24),
      );
      const segment = SkipSegment(
        id: 'op',
        type: 'op',
        startMs: 10000,
        endMs: 100000,
        durationMs: 1440000,
        origin: 'community',
        automatic: true,
      );
      final nextSeek = controller.seekEvents.first;
      controller.skipSegment(segment);
      expect(await nextSeek, const Duration(milliseconds: 100000));
      controller.timeline.value = controller.timeline.value.copyWith(
        position: const Duration(seconds: 102),
      );
      final undo = controller.seekEvents.first;
      controller.cancelSkipOpEd();
      expect(await undo, const Duration(milliseconds: 12456));
      await controller.configureWatchParty(connected: true, canControl: false);
      controller.skipSegment(segment);
      expect(
        controller.timeline.value.position,
        const Duration(milliseconds: 12456),
      );
      await controller.dispose();
    },
  );

  group('OP/ED selection position', () {
    Future<_SelectionPlayback> createController(Duration duration) async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      final controller = _SelectionPlayback();
      controller.setSkipContext(
        const SkipContext(sourceKey: 'video', episodeNumber: 2),
      );
      controller.timeline.value = (
        position: Duration.zero,
        buffered: Duration.zero,
        duration: duration,
      );
      return controller;
    }

    test(
      'ending starts near the tail and switching restores each draft',
      () async {
        final controller = await createController(const Duration(minutes: 24));
        final events = <Duration>[];
        final subscription = controller.seekEvents.listen(events.add);

        expect(controller.beginSkipSelection('ed'), isTrue);
        await pumpEventQueue();
        expect(
          controller.timeline.value.position,
          const Duration(minutes: 22, seconds: 30),
        );
        expect(controller.skipSelection.value!.range, (
          startMs: 1350000,
          endMs: 1440000,
        ));
        controller.beginSkipSelection('op');
        await pumpEventQueue();
        expect(controller.timeline.value.position, Duration.zero);
        controller.updateSkipSelection(12000, 102000);
        controller.beginSkipSelection('ed');
        await pumpEventQueue();
        expect(controller.timeline.value.position.inMilliseconds, 1350000);
        controller.updateSkipSelection(1330000, 1420000);
        controller.beginSkipSelection('op');
        await pumpEventQueue();
        expect(controller.timeline.value.position.inMilliseconds, 12000);
        controller.beginSkipSelection('ed');
        await pumpEventQueue();
        expect(controller.timeline.value.position.inMilliseconds, 1330000);
        expect(controller.skipSelection.value!.range.endMs, 1420000);
        expect(events, isEmpty);
        controller.cancelSkipSelection();
        expect(
          controller.skipService
              .mergeLocal(controller.skipContext!, 1440000, [], message: 'test')
              .segments,
          isEmpty,
        );
        await subscription.cancel();
        await controller.dispose();
      },
    );

    test(
      'saved ending takes priority and short clips stay within bounds',
      () async {
        final controller = await createController(const Duration(minutes: 24));
        const ending = SkipSegment(
          id: 'ed',
          type: 'ed',
          startMs: 1310000,
          endMs: 1400000,
          durationMs: 1440000,
          origin: 'local',
          automatic: true,
        );
        await controller.skipService.saveLocal(controller.skipContext!, [
          ending,
        ]);
        controller.beginSkipSelection('ed');
        await pumpEventQueue();
        expect(
          controller.timeline.value.position.inMilliseconds,
          ending.startMs,
        );
        expect(controller.skipSelection.value!.range.endMs, ending.endMs);
        controller.cancelSkipSelection();
        controller.timeline.value = const (
          position: Duration.zero,
          buffered: Duration.zero,
          duration: Duration(seconds: 30),
        );
        controller.beginSkipSelection('ed');
        await pumpEventQueue();
        expect(controller.skipSelection.value!.range, (
          startMs: 0,
          endMs: 30000,
        ));
        expect(controller.timeline.value.position, Duration.zero);
        await controller.dispose();
      },
    );

    test('a pending ending jump cannot seek a newly selected video', () async {
      final controller = await createController(const Duration(minutes: 24));
      final gate = Completer<void>();
      controller.pauseGate = gate;
      controller.beginSkipSelection('ed');
      controller.setSkipContext(
        const SkipContext(sourceKey: 'next-video', episodeNumber: 3),
      );
      gate.complete();
      await pumpEventQueue();
      expect(controller.seeks, isEmpty);
      expect(controller.skipSelection.value, isNull);
      expect(controller.timeline.value.position, Duration.zero);
      await controller.dispose();
    });
  });

  group('controls', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });

    tearDown(() {
      Instances.isTV = false;
    });

    testWidgets(
      'fullscreen danmaku and enhancement actions stay aligned at both sizes',
      (tester) async {
        final danmaku = DanmakuController();
        final controller = PlaybackController()
          ..attachDanmaku(danmaku)
          ..setControlsVisible(true);
        controller.mediaInfo.value = const (
          title: '',
          episode: '第 1 集',
          imageUrl: '',
          logoUrl: '',
          episodeNumber: null,
          totalEpisodes: 0,
        );
        for (final width in [800.0, 360.0]) {
          final wide = width == 800;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    height: 400,
                    child: BakaPlayer(
                      controller: controller,
                      full: true,
                      danmakuEnabled: true,
                      onPickEpisode: () {},
                    ),
                  ),
                ),
              ),
            ),
          );
          final send = find.widgetWithText(OutlinedButton, '发弹幕');
          final settings = find.widgetWithIcon(
            OutlinedButton,
            Icons.tune_rounded,
          );
          final anime4k = find.widgetWithText(OutlinedButton, 'Anime4K');
          Rect surface(Finder button) => tester.getRect(
            find.descendant(of: button, matching: find.byType(Material)),
          );
          final entry = surface(send);
          final effects = surface(anime4k);
          expect(entry.height, wide ? 42 : 34);
          expect(effects.height, entry.height);
          final settingsSurface = surface(settings);
          expect(settingsSurface.height, entry.height);
          expect(settingsSurface.topLeft, entry.topRight);
          expect(effects.top, entry.top);
          expect(effects.left - tester.getRect(settings).right, 8);
          final lastAction = find
              .descendant(
                of: find.byType(BottomControl),
                matching: find.byType(OutlinedButton),
              )
              .last;
          final controls = tester.getRect(find.byType(BottomControl));
          expect(controls.right - surface(lastAction).right, wide ? 48 : 18);
        }
        await tester.tap(find.byTooltip('弹幕设置'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('弹幕设置'), findsOneWidget);
        expect(controller.overlay.value.showDanmakuInput, isFalse);
        await tester.tap(find.byTooltip('关闭设置'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await tester.tap(find.byTooltip('关闭弹幕'));
        await tester.pump();
        expect(find.text('发弹幕'), findsNothing);
        expect(
          find.widgetWithIcon(OutlinedButton, Icons.tune_rounded),
          findsNothing,
        );
        expect(find.widgetWithText(OutlinedButton, 'Anime4K'), findsOneWidget);
        await tester.tap(find.byTooltip('开启弹幕'));
        await tester.pump();
        await tester.tap(find.text('发弹幕'));
        await tester.pump();
        expect(find.byType(TextField), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.dispose();
        danmaku.dispose();
      },
    );

    testWidgets('全屏面板选择的倍速和画面比例回显在控制栏', (tester) async {
      final controller = PlaybackController()..setControlsVisible(true);
      Future<void> finishPanelTransition() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 280));
        await tester.pump();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BakaPlayer(controller: controller, full: true)),
        ),
      );
      await tester.tap(find.text('1.0x'));
      await finishPanelTransition();
      final speed = find.text('3.0x');
      await tester.scrollUntilVisible(
        speed,
        150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('4.0x'), findsNothing);
      await tester.tap(speed);
      await tester.pump();
      expect(controller.core.value.playbackRate, 3.0);
      await tester.tap(find.byTooltip('关闭设置'));
      await finishPanelTransition();
      expect(find.widgetWithText(TextButton, '3.0x'), findsOneWidget);
      await tester.tap(find.text('画面'));
      await finishPanelTransition();
      await tester.tap(find.text('覆盖'));
      await tester.pump();
      expect(controller.preferences.value.videoFit, BoxFit.cover);
      await tester.tap(find.byTooltip('关闭设置'));
      await finishPanelTransition();
      expect(find.widgetWithText(TextButton, '覆盖'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
    });

    testWidgets('open statistics stay idle while the playhead is paused', (
      tester,
    ) async {
      final controller = _StatsPlayback();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerInfoHud(controller: controller, onClose: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(controller.reads, 1);
      controller.timeline.value = controller.timeline.value.copyWith(
        buffered: const Duration(seconds: 10),
      );
      await tester.pump();
      expect(controller.reads, 1);
      controller.timeline.value = controller.timeline.value.copyWith(
        position: const Duration(seconds: 1),
      );
      await tester.pump();
      expect(controller.reads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
    });

    testWidgets('tap gestures follow the double-tap preference immediately', (
      tester,
    ) async {
      const brightness = MethodChannel(
        'github.com/aaassseee/screen_brightness',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        brightness,
        (call) async =>
            call.method == 'getApplicationScreenBrightness' ? 0.5 : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(brightness, null));
      final controller = PlaybackController();
      controller.preferences.value = controller.preferences.value.copyWith(
        doubleTapAction: 'seek',
      );
      controller.timeline.value = const (
        buffered: Duration.zero,
        position: Duration(seconds: 30),
        duration: Duration(minutes: 2),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 240,
                child: BakaPlayer(controller: controller),
              ),
            ),
          ),
        ),
      );
      final right =
          tester.getCenter(find.byType(BakaPlayer)) + const Offset(125, 0);
      await tester.tapAt(right);
      await tester.pump(kDoubleTapMinTime);
      final tap = await tester.startGesture(right);
      expect(controller.timeline.value.position.inSeconds, 30);
      await tap.up();
      expect(controller.timeline.value.position.inSeconds, 40);
      expect(controller.core.value.playing, isFalse);
      await tester.pump();
      final feedback = find
          .ancestor(of: find.text('快进 10 秒'), matching: find.byType(Container))
          .first;
      final player = tester.getRect(find.byType(BakaPlayer));
      final badge = tester.getRect(feedback);
      expect(badge.height, 36);
      expect(badge.center, player.center + Offset(player.width / 4, 0));
      controller.preferences.value = controller.preferences.value.copyWith(
        enableDoubleTap: false,
      );
      await tester.pump();
      final visible = controller.overlay.value.controlsVisible;
      await tester.tapAt(right);
      expect(controller.overlay.value.controlsVisible, !visible);
      await tester.pump(kDoubleTapMinTime);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
    });

    testWidgets('replacing a player releases its held speed key', (
      tester,
    ) async {
      final first = PlaybackController();
      final second = PlaybackController();
      first.timeline.value = const (
        position: Duration.zero,
        buffered: Duration.zero,
        duration: Duration(minutes: 2),
      );
      Widget player(PlaybackController controller) => MaterialApp(
        home: Scaffold(body: BakaPlayer(controller: controller)),
      );
      await tester.pumpWidget(player(first));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(kLongPressTimeout);
      expect(first.overlay.value.doubleSpeed, isTrue);
      first.previewSeek(const Duration(seconds: 15));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final panel = tester.getRect(find.byType(BakaPlayer));
      Rect toast(String text) => tester.getRect(
        find
            .ancestor(of: find.text(text), matching: find.byType(Container))
            .first,
      );
      final speed = toast('快进 2x');
      final preview = toast('00:15');
      expect(speed.size, const Size(112, 36));
      expect(preview.size, speed.size);
      expect(preview.left - speed.right, 8);
      expect((preview.right + speed.left) / 2, panel.center.dx);
      await tester.pumpWidget(player(second));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      expect(first.overlay.value.doubleSpeed, isFalse);
      expect(second.overlay.value.doubleSpeed, isFalse);
      expect(second.timeline.value.position, Duration.zero);
      await tester.pumpWidget(const SizedBox.shrink());
      await first.dispose();
      await second.dispose();
    });

    testWidgets('pausing before automatic fullscreen keeps the inline route', (
      tester,
    ) async {
      final controller = PlaybackController();
      controller.preferences.value = controller.preferences.value.copyWith(
        autoFullscreen: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BakaPlayer(controller: controller)),
        ),
      );
      controller.core.value = controller.core.value.copyWith(playing: true);
      controller.core.value = controller.core.value.copyWith(playing: false);
      await tester.pump();
      expect(tester.widget<BakaPlayer>(find.byType(BakaPlayer)).full, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
    });

    testWidgets('danmaku input takes focus and sends once while paused', (
      tester,
    ) async {
      final controller = PlaybackController();
      final events = _DanmakuSyncCounter();
      final danmaku = DanmakuController()..attach(events);
      controller.attachDanmaku(danmaku);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: BakaPlayer(controller: controller)),
        ),
      );
      controller.setDanmakuInputVisible(true);
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(danmaku.running, isFalse);
      await tester.enterText(find.byType(TextField), '草稿');
      final submit = tester
          .widget<TextField>(find.byType(TextField))
          .onSubmitted!;
      await tester.tap(find.byTooltip('发送弹幕'));
      submit('草稿');
      expect(events.injected.single.text, '草稿');
      expect(controller.overlay.value.showDanmakuInput, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
      danmaku.dispose();
    });

    testWidgets(
      'drag preview never publishes watch progress and can be cancelled',
      (tester) async {
        final controller = PlaybackController();
        controller.timeline.value = const (
          position: Duration.zero,
          buffered: Duration.zero,
          duration: Duration(minutes: 2),
        );
        var notifications = 0;
        controller.timeline.addListener(() => notifications++);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: BottomControl(
                  controller: controller,
                  isWideLayout: false,
                  updatesEnabled: true,
                ),
              ),
            ),
          ),
        );
        final bar = tester.getRect(find.byType(Slider));
        final drag = await tester.startGesture(bar.center);
        await drag.moveBy(Offset(bar.width / 4, 0));
        expect(
          controller.seekPreview.value,
          greaterThan(const Duration(minutes: 1)),
        );
        await drag.cancel();
        expect(controller.seekPreview.value, isNull);
        expect(controller.timeline.value.position, Duration.zero);
        expect(notifications, 0);
        final nextDrag = await tester.startGesture(bar.center);
        await nextDrag.moveBy(Offset(bar.width / 4, 0));
        final target = controller.seekPreview.value!;
        await nextDrag.up();
        expect(controller.timeline.value.position, target);
        expect(controller.seekPreview.value, isNull);
        expect(notifications, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.dispose();
      },
    );

    testWidgets(
      'rewind waits for a media position and joining as a viewer ends the gesture',
      (tester) async {
        final controller = PlaybackController();
        controller.timeline.value = const (
          buffered: Duration.zero,
          position: Duration(minutes: 1),
          duration: Duration(minutes: 2),
        );
        controller.previewSeek(const Duration(seconds: 20));
        controller.setDoubleSpeed(true);
        controller.updateDoubleSpeedOffset(-256);
        await tester.pump(const Duration(milliseconds: 150));
        final position = controller.timeline.value.position;
        expect(controller.overlay.value.longPressRate, isNegative);
        expect(position, const Duration(minutes: 1));
        await controller.configureWatchParty(
          connected: true,
          canControl: false,
        );
        expect(controller.overlay.value.doubleSpeed, isFalse);
        expect(controller.seekPreview.value, isNull);
        await tester.pump(const Duration(seconds: 1));
        expect(controller.timeline.value.position, position);
        await controller.dispose();
      },
    );

    test('controls visibility and lock state transitions', () {
      final controller = PlaybackController();
      expect(controller.overlay.value.controlsVisible, isFalse);

      controller.setControlsVisible(true);
      expect(controller.overlay.value.controlsVisible, isTrue);

      controller.toggleControls();
      expect(controller.overlay.value.controlsVisible, isFalse);

      controller.setControlsLocked(true);
      expect(controller.overlay.value.controlsLocked, isTrue);
      expect(controller.overlay.value.controlsVisible, isFalse);

      // When locked, toggleControls does not show controls
      controller.toggleControls();
      expect(controller.overlay.value.controlsVisible, isFalse);

      controller.setControlsLocked(false);
      expect(controller.overlay.value.controlsLocked, isFalse);
      expect(controller.overlay.value.controlsVisible, isTrue);

      controller.dispose();
    });

    test('danmaku attachment synchronizes time and rate', () {
      final controller = PlaybackController();
      final danmaku = DanmakuController();
      final counter = _DanmakuSyncCounter();
      danmaku.attach(counter);

      controller.timeline.value = controller.timeline.value.copyWith(
        duration: const Duration(minutes: 20),
        position: const Duration(minutes: 5),
      );
      controller.core.value = controller.core.value.copyWith(playbackRate: 1.5);

      controller.attachDanmaku(danmaku);
      expect(danmaku.playbackRate, 1.5);
      expect(counter.lastPosition, const Duration(minutes: 5));

      controller.detachDanmaku();
      danmaku.detach(counter);
      controller.dispose();
    });

    test('double speed long press gestures update rate and overlay', () {
      final controller = PlaybackController();
      controller.preferences.value = controller.preferences.value.copyWith(
        longPressSpeed: 3.0,
      );

      controller.setDoubleSpeed(true);
      expect(controller.overlay.value.doubleSpeed, isTrue);
      expect(controller.overlay.value.longPressRate, 3.0);

      controller.updateDoubleSpeedOffset(64.0);
      expect(controller.overlay.value.longPressRate, greaterThan(3.0));

      controller.setDoubleSpeed(false);
      expect(controller.overlay.value.doubleSpeed, isFalse);

      controller.dispose();
    });

    test('watch party locks user controls when connected as viewer', () async {
      final controller = PlaybackController();
      controller.timeline.value = controller.timeline.value.copyWith(
        duration: const Duration(minutes: 10),
      );

      await controller.configureWatchParty(connected: true, canControl: false);

      await controller.play();
      await controller.pause();
      await controller.seek(const Duration(seconds: 30));
      await controller.setRate(2.0);

      expect(controller.core.value.playing, isFalse);
      expect(controller.core.value.playbackRate, 1.0);
      expect(controller.timeline.value.position, Duration.zero);

      // Remote operations succeed
      await controller.seek(const Duration(seconds: 30), remote: true);
      expect(controller.timeline.value.position, const Duration(seconds: 30));

      await controller.setRate(1.05, roomCorrection: true);
      expect(controller.core.value.playbackRate, 1.05);

      await controller.dispose();
    });

    test(
      'sanitizePlaybackError removes sensitive filesystem and network traces',
      () {
        expect(
          sanitizePlaybackError(
            Exception('Failed to open C:\\Users\\secret\\video.mp4'),
          ),
          contains('Failed to open'),
        );
        expect(
          sanitizePlaybackError('Failed to open C:\\Users\\secret\\video.mp4'),
          isNot(contains('secret')),
        );
        expect(
          sanitizePlaybackError(
            'Network connection refused (http://user:pass@127.0.0.1:8080/stream)',
          ),
          isNot(contains('pass')),
        );
      },
    );
  });

  group('media session', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });

    test(
      'media handler forwards commands and mirrors controller metadata',
      () async {
        final controller = PlaybackController();
        final handler = PlaybackAudioHandler();
        var nextCalls = 0;
        var previousCalls = 0;

        controller.mediaInfo.value = const (
          logoUrl: '',
          title: '作品',
          episode: '第 2 集',
          imageUrl: 'https://example.test/cover.jpg',
          episodeNumber: 2,
          totalEpisodes: 12,
        );
        handler.attach(
          controller,
          onNextEpisode: () => nextCalls++,
          onPreviousEpisode: () => previousCalls++,
        );

        await handler.play();
        await handler.pause();
        await handler.setSpeed(1.5);
        controller.timeline.value = controller.timeline.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        await handler.seek(const Duration(minutes: 3));
        await handler.skipToNext();
        await handler.skipToPrevious();

        expect(controller.core.value.playbackRate, 1.5);
        expect(controller.timeline.value.position, const Duration(minutes: 3));
        expect(nextCalls, 1);
        expect(previousCalls, 1);
        expect(handler.mediaItem.value?.title, '作品 - 第 2 集');
        expect(handler.mediaItem.value?.duration, const Duration(minutes: 24));

        handler.detach();
        await controller.dispose();
      },
    );
  });

  group('ad filter preference', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });

    test('去广告开关在持久化后通知当前媒体重新处理，其他设置不触发', () async {
      final controller = PlaybackController();
      final changes = <bool>[];
      controller.onHlsAdFilterChanged = (enabled) async {
        expect(Instances.sp.getBool('player_filterHlsAds'), enabled);
        changes.add(enabled);
      };
      await controller.updatePreferences(
        controller.preferences.value.copyWith(filterHlsAds: true),
      );
      await controller.updatePreferences(
        controller.preferences.value.copyWith(showSystemTime: true),
      );
      await controller.updatePreferences(controller.preferences.value);
      await controller.updatePreferences(
        controller.preferences.value.copyWith(filterHlsAds: false),
      );
      expect(changes, [true, false]);
      await controller.dispose();
    });

    test('拖动时只应用、松手时持久化同一值', () async {
      final controller = PlaybackController();
      final next = controller.preferences.value.copyWith(longPressSpeed: 3.5);
      await controller.updatePreferences(next, persist: false);
      expect(Instances.sp.getDouble('player_longPressSpeed'), isNull);
      await controller.updatePreferences(next);
      expect(Instances.sp.getDouble('player_longPressSpeed'), 3.5);
      await controller.dispose();
    });
  });
}
