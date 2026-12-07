import 'dart:async';

import 'package:baka/instance.dart';
import 'package:baka/models/playback_state.dart';
import 'package:baka/models/skip_segment.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/services/playback/media_session.dart';
import 'package:baka/widgets/baka_player/controller.dart';
import 'package:baka/widgets/baka_player/view.dart';
import 'package:baka/widgets/baka_player/widgets/bottom_control.dart';
import 'package:baka/widgets/baka_player/widgets/player_info_hud.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DanmakuSyncCounter implements DanmakuListener {
  int syncCount = 0;
  Duration lastPosition = Duration.zero;

  @override
  void onDanmakuTimeSync(Duration position) {
    syncCount++;
    lastPosition = position;
  }

  @override
  void onDanmakuInject(DanmakuItem item) {}
  @override
  void onDanmakuItemsChanged() {}
  @override
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous) {}
  @override
  void onDanmakuPause() {}
  @override
  void onDanmakuPlaybackRateChanged(double rate) {}
  @override
  void onDanmakuReset() {}
  @override
  void onDanmakuResume() {}
}

class _StatsPlayback extends PlaybackController {
  int reads = 0;

  @override
  Future<PlaybackTechnicalInfo> loadTechnicalInfo() async {
    reads++;
    return const PlaybackTechnicalInfo();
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
      controller.timeline.value = PlaybackTimelineState(duration: duration);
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
        controller.timeline.value = const PlaybackTimelineState(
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
      'fullscreen danmaku entry stays next to the trailing controls',
      (tester) async {
        final controller = PlaybackController();
        const send = ValueKey('send');
        const effects = ValueKey('effects');
        for (final width in [800.0, 360.0]) {
          final wide = width == 800;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: BottomControl(
                      controller: controller,
                      triggerFullScreen: () {},
                      isFullScreen: true,
                      isWideLayout: wide,
                      updatesEnabled: false,
                      episodeTitle: const SizedBox(width: 150, height: 24),
                      danmakuBar: const SizedBox(
                        key: send,
                        width: 112,
                        height: 34,
                      ),
                      extraButtons: const SizedBox(
                        key: effects,
                        width: 96,
                        height: 34,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final entry = tester.getRect(find.byKey(send));
          final buttons = tester.getRect(find.byKey(effects));
          final controls = tester.getRect(find.byType(BottomControl));
          expect(entry.center.dy, buttons.center.dy);
          expect(buttons.left - entry.right, 8);
          expect(controls.right - buttons.right, wide ? 48 : 18);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.dispose();
      },
    );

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

    testWidgets('double tap seeks on release inside a narrow player', (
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
      controller.timeline.value = const PlaybackTimelineState(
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
      await tester.pump(kDoubleTapMinTime);
      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
    });

    testWidgets(
      'drag preview never publishes watch progress and can be cancelled',
      (tester) async {
        final controller = PlaybackController();
        controller.timeline.value = const PlaybackTimelineState(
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
                  triggerFullScreen: () {},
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
      'joining as a viewer stops reverse seeks and clears the active drag',
      (tester) async {
        final controller = PlaybackController();
        controller.timeline.value = const PlaybackTimelineState(
          position: Duration(minutes: 1),
          duration: Duration(minutes: 2),
        );
        controller.previewSeek(const Duration(seconds: 20));
        controller.setDoubleSpeed(true);
        controller.updateDoubleSpeedOffset(-256);
        await tester.pump(const Duration(milliseconds: 150));
        final position = controller.timeline.value.position;
        expect(position, lessThan(const Duration(minutes: 1)));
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
        final service = MediaSessionService(audioHandler: handler);
        var nextCalls = 0;
        var previousCalls = 0;

        controller.setMediaInfo(
          const PlaybackMediaInfo(
            title: '作品',
            episode: '第 2 集',
            imageUrl: 'https://example.test/cover.jpg',
            episodeNumber: 2,
            totalEpisodes: 12,
          ),
        );
        service.attach(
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

        service.detach();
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
