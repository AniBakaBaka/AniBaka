/// Calendar dates are UTC values used as civil dates, always displayed in UTC+8.
DateTime scheduleToday(DateTime now) {
  final local = now.toUtc().add(const Duration(hours: 8));
  return DateTime.utc(local.year, local.month, local.day);
}

String scheduleDate(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

class SchedulePlatform {
  const SchedulePlatform({
    required this.name,
    required this.time,
    this.url,
    this.regions = const [],
  });
  final String name;
  final String time;
  final Uri? url;
  final List<String> regions;
}

class ScheduleEntry {
  const ScheduleEntry({
    required this.key,
    required this.date,
    required this.post,
    this.time,
    this.episodeDate,
    this.platforms = const [],
    this.premiereOnly = false,
  });
  final String key;
  final DateTime date;
  final String? time;
  final String? episodeDate;
  final Map post;
  final List<SchedulePlatform> platforms;
  final bool premiereOnly;
  int? get bgmId => post['bgmId'] as int?;
  String get title => post['title'] as String;
}

class ScheduleWeek {
  const ScheduleWeek({
    required this.days,
    required this.stale,
    required this.checkedAt,
    this.timingUnavailable = false,
    this.calendarUnavailable = false,
  });
  final List<List<ScheduleEntry>> days;
  final bool stale;
  final DateTime? checkedAt;
  final bool timingUnavailable;
  final bool calendarUnavailable;

  factory ScheduleWeek.merge({
    required DateTime monday,
    List<List<Map>>? calendar,
    Map<String, dynamic>? timetable,
  }) {
    final dates = List.generate(7, (day) => monday.add(Duration(days: day)));
    final nextMonday = scheduleDate(monday.add(const Duration(days: 7)));
    int dayOf(Map event) =>
        event['date'] == nextMonday ? 7 : (event['weekday'] as int) - 1;

    final days = List.generate(7, (_) => <ScheduleEntry>[]);
    final posts = <int, Map>{
      if (timetable != null && calendar != null)
        for (final day in calendar)
          for (final post in day) post['bgmId'] as int: post,
    };
    final records = <String, ({Map post, int? sourceOffset})>{};
    final sites = <(String, String, String), ({Map data, int lastDay})>{};
    final scheduledIds = <int>{};
    for (final record
        in (timetable?['items'] as List? ?? const []).cast<Map>()) {
      final key = record['key'] as String;
      final item = record['item'] as Map;
      final id = record['bgm_id'] as int?;
      records[key] = (
        post:
            posts[id] ??
            <String, dynamic>{
              'title': record['name_cn'] as String,
              'source': 'bgm',
              'bgmId': id,
            },
        sourceOffset: switch (item['lang']) {
          'ja' => 9,
          'zh-Hans' || 'zh-Hant' => 8,
          _ => null,
        },
      );
      if (id != null &&
          (record['rules'] as List).first['timing'] == 'broadcast') {
        scheduledIds.add(id);
      }
      for (final site in (item['sites'] as List? ?? const []).cast<Map>()) {
        sites[(key, site['site'] as String, site['id'] as String)] = (
          data: site,
          lastDay: -1,
        );
      }
    }

    final events = (timetable?['events'] as List? ?? const []).cast<Map>();
    final broadcasts = List.generate(
      8,
      (_) => <String, ({String clock, List<SchedulePlatform> platforms})>{},
      growable: false,
    );
    for (final event in events) {
      if (event['kind'] != 'broadcast') continue;
      final key = event['key'] as String;
      final day = dayOf(event);
      final at = event['at'] as String;
      final platforms = <SchedulePlatform>[];
      // The endpoint returns RFC 3339 timestamps in the same UTC+8 offset.
      // The clock suffix retains seconds and fractions that HH:mm omits.
      broadcasts[day][key] = (clock: at.substring(11), platforms: platforms);
      if (day == 7) continue;

      final record = records[key]!;
      final id = record.post['bgmId'] as int?;
      if (id != null) scheduledIds.add(id);
      days[day].add(
        ScheduleEntry(
          key: '$key/$at',
          date: dates[day],
          time: event['time'] as String,
          episodeDate: record.sourceOffset == null
              ? null
              : scheduleDate(
                  DateTime.parse(
                    at,
                  ).toUtc().add(Duration(hours: record.sourceOffset!)),
                ),
          post: record.post,
          platforms: platforms,
          premiereOnly: event['timing'] == 'premiere_only',
        ),
      );
    }
    final meta = timetable?['site_meta'] as Map?;
    for (final event in events) {
      if (event['kind'] != 'platform') continue;
      final key = event['key'] as String;
      final day = dayOf(event);
      var broadcastDay = day;
      var target = broadcasts[day][key];
      // 午夜更新优先归到 24 小时内最近一次放送；同日提前上线也保留。
      final previous = day == 0 ? null : broadcasts[day - 1][key];
      if (previous != null) {
        final clock = (event['at'] as String).substring(11);
        if ((target == null || clock.compareTo(target.clock) < 0) &&
            clock.compareTo(previous.clock) <= 0) {
          target = previous;
          broadcastDay--;
        }
      }
      if (target == null || broadcastDay == 7) continue;
      final site = event['site'] as String;
      final siteKey = (key, site, event['site_id'] as String? ?? '');
      final platform = sites[siteKey]!;
      if (platform.lastDay == broadcastDay) continue;
      final data = platform.data;
      sites[siteKey] = (data: data, lastDay: broadcastDay);
      final url = data['url'] as String?;
      target.platforms.add(
        SchedulePlatform(
          name: meta![site]['title'] as String,
          time: "${broadcastDay == day ? '' : '次日 '}${event['time']}",
          url: url == null || url.isEmpty ? null : Uri.parse(url),
          regions: (data['regions'] as List?)?.cast<String>() ?? const [],
        ),
      );
    }
    for (var day = 0; calendar != null && day < calendar.length; day++) {
      final seen = <int>{};
      for (final post in calendar[day]) {
        final id = post['bgmId'] as int;
        if (scheduledIds.contains(id) || !seen.add(id)) continue;
        days[day].add(
          ScheduleEntry(key: 'unknown/$id/$day', date: dates[day], post: post),
        );
      }
    }
    final source = timetable?['source'] as Map?;
    return ScheduleWeek(
      days: days,
      timingUnavailable: timetable == null,
      calendarUnavailable: calendar == null,
      stale: source?['stale'] as bool? ?? false,
      checkedAt: timetable == null
          ? null
          : DateTime.parse(source!['checked_at'] as String),
    );
  }
}
