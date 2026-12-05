import 'package:baka/models/anime_schedule.dart';
import 'package:baka/pages/schedule/schedule_service.dart';
import 'package:baka/pages/schedule/update_schedule_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Schedule extends ScheduleService {
  final requests = <int>[];

  @override
  Future<ScheduleWeek> loadWeek(DateTime monday, {bool force = false}) async =>
      ScheduleWeek(
        days: [
          List.generate(
            100,
            (id) => ScheduleEntry(
              key: 'show-$id',
              date: monday,
              time: '12:00',
              post: {
                'bgmId': id,
                'title': 'Show $id',
                'image': 'https://example.test/cover',
              },
            ),
          ),
          ...List.generate(6, (_) => <ScheduleEntry>[]),
        ],
        stale: false,
        checkedAt: null,
      );

  @override
  Future<Map<String, String>> loadEpisodeLabels(ScheduleEntry entry) async {
    requests.add(entry.bgmId!);
    return {scheduleDate(entry.date): 'Episode ${entry.bgmId}'};
  }
}

void main() {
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
