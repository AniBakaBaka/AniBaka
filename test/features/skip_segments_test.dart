import 'dart:async';
import 'dart:convert';

import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/data/skip_segments.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/controls/skip_selection_controls.dart';
import 'package:baka/playback/presentation/controls/skip_segment_track.dart';
import 'package:baka/playback/presentation/panels/skip_segments_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_dependencies.dart';

const current = SkipContext(
  sourceKey: 'episode-two',
  seriesKey: 'series-line-a',
  subjectId: 1,
  episodeId: 20,
  episodeNumber: 2,
);
const next = SkipContext(
  sourceKey: 'episode-three',
  seriesKey: 'series-line-a',
  subjectId: 1,
  episodeId: 30,
  episodeNumber: 3,
);
const opening = SkipSegment(
  id: 'local:op',
  type: 'op',
  startMs: 10000,
  endMs: 100000,
  durationMs: 1440000,
  origin: 'local',
  automatic: true,
);
const ending = SkipSegment(
  id: 'local:ed',
  type: 'ed',
  startMs: 1300000,
  endMs: 1390000,
  durationMs: 1440000,
  origin: 'local',
  automatic: true,
);

final seriesOpening = SkipSegment.fromJson({
  ...opening.toJson(),
  'scope': 'series',
});
final seriesEnding = SkipSegment.fromJson({
  ...ending.toJson(),
  'scope': 'series',
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SkipSegmentsService service;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    configurePlaybackServices();
    service = SkipSegmentsService();
  });

  SkipData local(SkipContext context, {int duration = 1440000}) =>
      service.mergeLocal(context, duration, const [], message: 'test');

  test(
    'local reads follow edits and clearing from outside the current player',
    () async {
      await service.saveLocal(current, [opening]);
      final data = local(current);
      expect(data.editableSegments, same(data.segments));
      final other = SkipSegmentsService();
      await other.disable(current, 'op', true);
      expect(local(current).segments, isEmpty);
      expect(local(current).editableSegments.single.id, opening.id);
      await Instances.sp.clear();
      expect(local(current).editableSegments, isEmpty);
      expect(data.segments.single.id, opening.id);
    },
  );

  test(
    'OP and ED can be applied independently across episodes and durations',
    () async {
      await service.saveLocal(current, [seriesOpening]);
      await service.saveLocal(current, [ending]);
      expect(local(current).segments.map((s) => s.type), ['op', 'ed']);
      final data = local(next, duration: 1500000);
      expect(data.segments.single.type, 'op');
      expect(data.segments.single.allEpisodes, isTrue);
      expect(data.segments.single.fits(1500000), isTrue);
      await service.saveLocal(current, [seriesEnding]);
      expect(local(next).segments.map((s) => s.type), ['op', 'ed']);
    },
  );

  test(
    'episode correction overrides template; applying again replaces only current correction',
    () async {
      await service.saveLocal(current, [seriesOpening]);
      final correction = SkipSegment.fromJson({
        ...opening.toJson(),
        'start_ms': 12000,
      });
      await service.saveLocal(next, [correction]);
      await service.saveLocal(current, [correction]);
      await service.saveLocal(current, [seriesOpening]);
      expect(local(current).segments.single.startMs, 10000);
      expect(local(next).segments.single.startMs, 12000);
      expect(local(next).segments.single.allEpisodes, isFalse);
    },
  );

  test(
    'templates never cross series, line or timeline and never exceed video bounds',
    () async {
      await service.saveLocal(current, [seriesOpening]);
      for (final context in const [
        SkipContext(
          sourceKey: 'another-series',
          seriesKey: 'other-series-line-a',
        ),
        SkipContext(sourceKey: 'other-line', seriesKey: 'series-line-b'),
        SkipContext(
          sourceKey: 'other-cut',
          seriesKey: 'series-line-a',
          timelineKey: 'hls:other',
        ),
        SkipContext(sourceKey: 'unidentified'),
      ]) {
        expect(local(context).segments, isEmpty);
      }
      expect(local(next, duration: 99000).segments, isEmpty);
    },
  );

  test(
    'episode disable is respected without disabling the template for other episodes',
    () async {
      await service.saveLocal(current, [seriesOpening]);
      await service.disable(next, 'op', true);
      expect(local(next).segments, isEmpty);
      expect(local(next).editableSegments.single.type, 'op');
      expect(local(current).segments.single.type, 'op');
      await service.disable(next, 'op', false);
      expect(local(next).segments.single.type, 'op');
    },
  );

  test('legacy episode segments retain strict duration matching', () {
    final legacy = opening.toJson()..remove('scope');
    final segment = SkipSegment.fromJson(legacy);
    expect(segment.allEpisodes, isFalse);
    expect(segment.fits(1500000), isFalse);
    expect(segment.fits(1441000), isTrue);
  });

  void transport(Future<http.Response> Function(http.Request) respond) {
    final client = MockClient(respond);
    addTearDown(client.close);
    apiTransport = ApiTransport(
      session: apiTransport.session,
      client: client,
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
  }

  test(
    'upload explicitly distinguishes series identity from episode identity',
    () async {
      final bodies = <Map<String, dynamic>>[];
      transport((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        bodies.add(body);
        return http.Response(
          jsonEncode({
            'code': 200,
            'data': {'id': 1, 'scope': body['scope']},
          }),
          200,
        );
      });
      await service.submit(current, seriesOpening);
      await service.submit(current, ending);
      expect(bodies.first['scope'], 'series');
      expect(bodies.first['source_key'], current.seriesKey);
      expect(bodies.first['episode_id'], 20);
      expect(bodies.last['scope'], 'episode');
      expect(bodies.last['source_key'], current.sourceKey);
    },
  );

  test(
    'old server cannot silently report a series upload as successful',
    () async {
      transport(
        (_) async => http.Response('{"code":200,"data":{"id":1}}', 200),
      );
      await expectLater(
        service.submit(current, seriesOpening),
        throwsFormatException,
      );
    },
  );

  test('query and feedback include series identity', () async {
    final requests = <http.Request>[];
    transport((request) async {
      requests.add(request);
      return http.Response('{"code":200,"data":{"segments":[]}}', 200);
    });
    await service.query(next, 1500000);
    await service.feedback(next, opening, true);
    expect(requests.first.url.queryParameters['series_key'], next.seriesKey);
    expect(
      (jsonDecode(requests.last.body) as Map)['series_key'],
      next.seriesKey,
    );
  });

  test(
    'a pending query merges with newer local edits without another request',
    () async {
      final response = Completer<http.Response>();
      var requests = 0;
      transport((_) {
        requests++;
        return response.future;
      });
      final controller = PlaybackController();
      addTearDown(controller.dispose);
      controller.setSkipContext(current);
      controller.timeline.value = const (
        position: Duration.zero,
        buffered: Duration.zero,
        duration: Duration(minutes: 24),
      );
      final query = controller.refreshSkipSegments();
      controller.beginSkipSelection('op');
      controller.updateSkipSelection(12000, 90000);
      controller.beginSkipSelection('ed');
      controller.updateSkipSelection(1300000, 1400000);
      expect(await controller.finishSkipSelection(allEpisodes: true), isTrue);
      expect(controller.skipData.value.editableFor('op')!.startMs, 12000);
      expect(local(next).segments.single.type, 'ed');
      await controller.skipService.disable(current, 'op', true);
      response.complete(
        http.Response(
          jsonEncode({
            'code': 200,
            'data': {
              'segments': [
                {...opening.toJson(), 'id': 'remote', 'origin': 'community'},
              ],
            },
          }),
          200,
        ),
      );
      await query;
      expect(requests, 1);
      expect(controller.skipData.value.segments.single.type, 'ed');
      expect(controller.skipData.value.editableFor('op')!.startMs, 12000);
    },
  );

  testWidgets('cancelling episode verification cannot pop the player panel', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    transport((_) => response.future);
    final controller = PlaybackController()..setSkipContext(current);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => SkipSegmentsPanel.show(context, controller),
            child: const Text('设置'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('绑定 / 更正'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('绑定'));
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pump();
    response.complete(http.Response('{"subject_id":1}', 200));
    await tester.pumpAndSettle();
    expect(find.text('绑定 / 更正'), findsOneWidget);
    expect(controller.skipContext, same(current));
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.dispose();
  });

  testWidgets(
    'loading track markers preserves the slider and mirrors RTL bounds',
    (tester) async {
      final data = ValueNotifier(const SkipData());
      addTearDown(data.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: SkipSegmentTrack(
              data: data,
              duration: const Duration(minutes: 24),
              position: Duration.zero,
              barHeight: 4,
              child: Material(child: Slider(value: 0, onChanged: (_) {})),
            ),
          ),
        ),
      );
      final slider = tester.state(find.byType(Slider));
      data.value = const SkipData(segments: [opening]);
      await tester.pump();
      expect(tester.state(find.byType(Slider)), same(slider));
      final paint = tester.widget<CustomPaint>(
        find
            .ancestor(
              of: find.byType(Slider),
              matching: find.byWidgetPredicate(
                (w) => w is CustomPaint && w.foregroundPainter != null,
              ),
            )
            .first,
      );
      final bounds = paint
          .foregroundPainter!
          .semanticsBuilder!(const Size(1440, 24))
          .single
          .rect;
      expect(bounds, const Rect.fromLTRB(1340, 0, 1430, 24));
    },
  );

  testWidgets('segment details can be saved from a short landscape panel', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 320);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final controller = PlaybackController()..setSkipContext(current);
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(minutes: 24),
    );
    await controller.skipService.saveLocal(current, [opening]);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => SkipSegmentsPanel.show(context, controller),
            child: const Text('设置'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    for (final action in [
      find.byKey(const ValueKey('skip-details-op')),
      find.byKey(const ValueKey('share-skip-series')),
      find.text('保存到本机'),
    ]) {
      await tester.scrollUntilVisible(action, 160);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
    }
    expect(local(next).segments.single.startMs, opening.startMs);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.dispose();
  });

  testWidgets('dragging a handle preserves the other millisecond boundary', (
    tester,
  ) async {
    final controller = PlaybackController()..setSkipContext(current);
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(milliseconds: 10500),
    );
    controller.beginSkipSelection('op');
    controller.updateSkipSelection(1250, 8246);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SkipSelectionControls(controller: controller)),
      ),
    );

    final track = tester.getRect(find.byType(RangeSlider));
    Offset at(double fraction) =>
        Offset(track.left + track.width * fraction, track.center.dy);
    await tester.dragFrom(at(0.78), at(0.60) - at(0.78));
    await tester.pumpAndSettle();
    final end = controller.skipSelection.value!.range.endMs;
    expect(controller.skipSelection.value!.range.startMs, 1250);
    expect(end, lessThan(8246));
    expect(controller.timeline.value.position.inMilliseconds, end);

    await tester.dragFrom(at(0.12), at(0.3) - at(0.12));
    await tester.pumpAndSettle();
    final range = controller.skipSelection.value!.range;
    expect(range.startMs, greaterThan(1250));
    expect(range.endMs, end);
    expect(controller.timeline.value.position.inMilliseconds, range.startMs);
    await tester.dragFrom(at(0.60), at(1) - at(0.60));
    await tester.pumpAndSettle();
    expect(controller.skipSelection.value!.range, (
      startMs: range.startMs,
      endMs: 10500,
    ));
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.dispose();
  });

  testWidgets('in-video save menu applies the selected type to all episodes', (
    tester,
  ) async {
    final controller = PlaybackController();
    controller.setSkipContext(current);
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(minutes: 24),
    );
    controller.beginSkipSelection('op');
    controller.updateSkipSelection(10000, 100000);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 320,
              height: 155,
              child: SkipSelectionControls(controller: controller),
            ),
          ),
        ),
      ),
    );
    final saveScope = find.byKey(const ValueKey('save-skip-selection-scope'));
    await tester.ensureVisible(saveScope);
    await tester.tap(saveScope);
    await tester.pumpAndSettle();
    await tester.tap(find.text('片头应用到全集'));
    await tester.pumpAndSettle();
    expect(controller.skipSelection.value, isNull);
    expect(local(next).segments.single.startMs, 10000);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.dispose();
  });
}
