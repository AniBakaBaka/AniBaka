import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_schedule.dart';
import 'package:baka/pages/schedule/schedule_service.dart';
import 'package:baka/pages/schedule/update_schedule_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Schedule extends ScheduleService {
  final requests = <int>[];
  String episodePrefix = 'Episode';
  final weeks = <DateTime, ScheduleWeek>{};
  int loads = 0;

  @override
  Future<ScheduleWeek> loadWeek(DateTime monday, {bool force = false}) async {
    loads++;
    return weeks.putIfAbsent(
      monday,
      () => (
        days: [
          List.generate(
            100,
            (id) => (
              key: 'show-$id',
              episodeDate: scheduleDate(monday),
              time: '12:00',
              premiereOnly: false,
              platforms: const <SchedulePlatform>[],
              post: {
                'bgmId': id,
                'title': 'Show $id',
                'nsfw': id.isOdd,
                'image': 'https://example.test/cover',
              },
            ),
          ),
          ...List.generate(6, (_) => <ScheduleEntry>[]),
        ],
        stale: false,
        checkedAt: null,
        timingUnavailable: false,
        calendarUnavailable: false,
      ),
    );
  }

  @override
  Future<Map<String, String>> loadEpisodeLabels(
    int id,
    DateTime monday, {
    bool refresh = false,
  }) async {
    requests.add(id);
    return {scheduleDate(monday): '$episodePrefix $id'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'service requests both week boundaries and tolerates a calendar outage',
    () async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      late Uri timetable;
      final client = MockClient((request) async {
        if (request.url.path == '/p1/calendar') return http.Response('', 503);
        timetable = request.url;
        return http.Response(
          '{"code":0,"data":{"source":{"checked_at":"2026-11-16T00:00:00Z","stale":false},"items":[],"events":[],"site_meta":{}}}',
          200,
        );
      });
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        client: client,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
      addTearDown(client.close);
      final week = await const ScheduleService().loadWeek(
        DateTime.utc(2026, 11, 16),
        force: true,
      );
      expect(timetable.path, '/api/v1/anime/schedule');
      expect(timetable.queryParameters, {
        'date': '2026-11-15',
        'days': '9',
        'tz': 'Asia/Shanghai',
      });
      expect(week.calendarUnavailable, isTrue);
      expect(week.timingUnavailable, isFalse);
      expect(week.days, hasLength(7));
    },
  );

  test(
    'midnight platform releases belong to one broadcast across the week boundary',
    () {
      final monday = DateTime.utc(2026, 11, 16);
      Map event(
        int day,
        String time, {
        bool platform = false,
        String seconds = '00',
      }) {
        final date = monday.add(Duration(days: day));
        return {
          'kind': platform ? 'platform' : 'broadcast',
          'key': 'daily',
          'date': scheduleDate(date),
          'time': time,
          'at': '${scheduleDate(date)}T$time:$seconds+08:00',
          'weekday': date.weekday,
          if (platform) 'site': 'stream',
        };
      }

      final week = mergeScheduleWeek(
        monday: monday,
        timetable: {
          'source': {'checked_at': '2026-11-16T00:00:00Z'},
          'site_meta': {
            'stream': {'title': 'Stream'},
          },
          'items': [
            {
              'key': 'daily',
              'bgm_id': 1,
              'name_cn': '每日放送',
              'item': {
                'lang': 'ja',
                'sites': [
                  {'site': 'stream', 'id': ''},
                ],
              },
              'rules': [
                {'timing': 'broadcast'},
              ],
            },
          ],
          'events': [
            event(-1, '23:30'),
            event(0, '00:10', platform: true),
            event(0, '23:30'),
            event(1, '12:00', seconds: '00.25'),
            event(2, '12:00', seconds: '00.2501', platform: true),
            event(5, '23:30'),
            event(6, '00:15', platform: true),
            event(6, '23:30'),
            event(7, '00:20', platform: true),
            event(7, '23:30'),
            event(7, '23:45', platform: true),
          ],
        },
      );
      expect(week.calendarUnavailable, isTrue);
      expect(week.days[0].single.platforms, isEmpty);
      expect(week.days[1].single.platforms, isEmpty);
      expect(week.days[5].single.platforms.single.time, '次日 00:15');
      expect(week.days[6].single.platforms.single.time, '次日 00:20');
      expect(week.days[6].single.episodeDate, '2026-11-23');
    },
  );

  testWidgets('refresh updates labels even when entries are reused', (
    tester,
  ) async {
    final service = _Schedule();
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateSchedulePage(
          service: service,
          now: () => DateTime.utc(2026, 11, 16),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Episode 0'), findsOneWidget);
    service.episodePrefix = 'Updated';
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh;
    await Future.wait([refresh(), refresh()]);
    await tester.pumpAndSettle();
    expect(service.loads, 2);
    expect(find.text('Updated 0'), findsOneWidget);
    expect(service.requests.where((id) => id == 0), hasLength(2));
  });

  testWidgets('filter changes update the visible time group', (tester) async {
    addTearDown(() => contentFilter.value = false);
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateSchedulePage(
          service: _Schedule(),
          now: () => DateTime.utc(2026, 11, 16),
        ),
      ),
    );
    await tester.pumpAndSettle();
    contentFilter.value = true;
    await tester.pumpAndSettle();
    expect(find.text('同一时刻 · 50部'), findsOneWidget);
    expect(find.text('Show 1'), findsNothing);
    contentFilter.value = false;
    await tester.pumpAndSettle();
    expect(find.text('同一时刻 · 100部'), findsOneWidget);
    expect(find.text('Show 1'), findsOneWidget);
  });

  testWidgets(
    'resuming follows today across midnight and preserves a manually selected day',
    (tester) async {
      var now = DateTime.utc(2026, 11, 16, 15, 59);
      await tester.pumpWidget(
        MaterialApp(
          home: UpdateSchedulePage(service: _Schedule(), now: () => now),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Show 0'), findsOneWidget);

      now = now.add(const Duration(minutes: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('这一天暂无放送排期'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('schedule-day-0')));
      now = now.add(const Duration(days: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Show 0'), findsOneWidget);
    },
  );

  testWidgets('a schedule drag only loads chapters for rows that settle', (
    tester,
  ) async {
    final service = _Schedule();
    await tester.pumpWidget(
      MaterialApp(
        home: UpdateSchedulePage(
          service: service,
          now: () => DateTime.utc(2026, 11, 16),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('同一时刻 · 100部'), findsOneWidget);
    final initial = service.requests.toList();
    expect(initial.length, inExclusiveRange(0, 100));
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    for (var i = 0; i < 12; i++) {
      await drag.moveBy(const Offset(0, -200));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(service.requests, initial);
    await drag.up();
    await tester.pumpAndSettle();
    final settled = service.requests.skip(initial.length);
    expect(settled, isNotEmpty);
    expect(settled.first, greaterThan(initial.last + 1));
    final visible = tester.widgetList<Text>(
      find.textContaining('Episode ').hitTestable(),
    );
    expect(visible, isNotEmpty);
    for (final label in visible) {
      expect(settled, contains(int.parse(label.data!.split(' ').last)));
    }
  });
}
