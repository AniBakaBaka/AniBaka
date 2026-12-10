import 'dart:async';
import 'dart:convert';

import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/data/skip_segments.dart';
import 'package:baka/playback/engine/playback_controller.dart';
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

final seriesOpening = SkipSegment.tryParse({
  ...opening.toJson(),
  'scope': 'series',
})!;
final seriesEnding = SkipSegment.tryParse({
  ...ending.toJson(),
  'scope': 'series',
})!;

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
    'episode correction overrides template; applying again replaces only current correction',
    () async {
      await service.saveLocal(current, [seriesOpening]);
      final correction = SkipSegment.tryParse({
        ...opening.toJson(),
        'start_ms': 12000,
      })!;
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

  test('切走剧集时取消公共标注请求，迟到的响应也不能覆盖新剧集', () async {
    final started = Completer<void>();
    final response = Completer<http.StreamedResponse>();
    var aborted = false;
    final client = MockClient.streaming((request, _) {
      (request as http.AbortableRequest).abortTrigger!.then(
        (_) => aborted = true,
      );
      started.complete();
      return response.future;
    });
    addTearDown(client.close);
    apiTransport = ApiTransport(
      session: apiTransport.session,
      client: client,
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    final controller = PlaybackController();
    addTearDown(controller.dispose);
    controller.skips.setContext(current);
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(minutes: 24),
    );
    final loading = controller.skips.refresh();
    await started.future;
    const unbound = SkipContext(sourceKey: 'unbound');
    controller.skips.setContext(unbound);
    response.complete(
      http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'code': 200,
              'data': {
                'segments': [opening.toJson()],
              },
            }),
          ),
        ),
        200,
      ),
    );
    await loading;
    expect(aborted, isTrue);
    expect(controller.skips.data.value.context, same(unbound));
    expect(controller.skips.data.value.segments, isEmpty);
  });

  test('一条坏标注不会挡住其余公共区间，坏的本地修正可以重新保存', () async {
    transport(
      (_) async => http.Response(
        jsonEncode({
          'code': 200,
          'data': {
            'segments': [
              {'type': 'op'},
              {...ending.toJson(), 'origin': 'community'},
            ],
          },
        }),
        200,
      ),
    );
    final remote = await service.query(current, ending.durationMs);
    expect(remote.segments.single.type, 'ed');
    await Instances.sp.setString(
      'player_skip_segments_v1',
      jsonEncode({
        current.localKey: {
          'op': {'type': 'op'},
        },
      }),
    );
    final merged = service.mergeLocal(current, ending.durationMs, [
      opening,
      ...remote.segments,
    ], message: '');
    expect(merged.segments.map((s) => s.type), ['ed']);
    await service.saveLocal(current, [opening]);
    expect(local(current).segments.single.type, 'op');
  });
}
