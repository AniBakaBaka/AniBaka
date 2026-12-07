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
    required this.post,
    required this.episodeDate,
    this.time,
    this.platforms = const [],
    this.premiereOnly = false,
  });
  final String key;
  final String? time;
  final String episodeDate;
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
    final dates = List.generate(
      8,
      (day) => scheduleDate(monday.add(Duration(days: day))),
    );
    final days = List.generate(7, (_) => <ScheduleEntry>[]);
    final scheduledIds = <int>{};
    if (timetable != null) {
      final dayOf = {
        scheduleDate(monday.subtract(const Duration(days: 1))): -1,
        for (var i = 0; i < dates.length; i++) dates[i]: i,
      };
      final posts = <int, Map>{
        if (calendar != null)
          for (final day in calendar)
            for (final post in day) post['bgmId'] as int: post,
      };
      final records = <String, ({Map post, bool japanese})>{};
      final sites = <(String, String, String), ({Map data, int lastDay})>{};
      for (final record in (timetable['items'] as List).cast<Map>()) {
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
          japanese: item['lang'] == 'ja',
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

      final events = (timetable['events'] as List).cast<Map>();
      final broadcasts =
          <
            (String, int),
            ({String clock, List<SchedulePlatform>? platforms})
          >{};
      for (final event in events) {
        if (event['kind'] != 'broadcast') continue;
        final key = event['key'] as String;
        final day = dayOf[event['date']]!;
        final at = event['at'] as String;
        final platforms = day >= 0 && day < 7 ? <SchedulePlatform>[] : null;
        // Keep the RFC 3339 seconds and fractions for the 24-hour comparison.
        broadcasts[(key, day)] = (
          clock: at.substring(11),
          platforms: platforms,
        );
        if (platforms == null) continue;

        final record = records[key]!;
        final time = event['time'] as String;
        final id = record.post['bgmId'] as int?;
        if (id != null) scheduledIds.add(id);
        days[day].add(
          ScheduleEntry(
            key: '$key/$at',
            time: time,
            // UTC+8 的 23 点段在日本已是次日。
            episodeDate: record.japanese && time.startsWith('23:')
                ? dates[day + 1]
                : dates[day],
            post: record.post,
            platforms: platforms,
            premiereOnly: event['timing'] == 'premiere_only',
          ),
        );
      }
      final meta = timetable['site_meta'] as Map;
      for (final event in events) {
        if (event['kind'] != 'platform') continue;
        final key = event['key'] as String;
        final day = dayOf[event['date']]!;
        var broadcastDay = day;
        var target = broadcasts[(key, day)];
        // 午夜更新优先归到 24 小时内最近一次放送；同日提前上线也保留。
        final previous = broadcasts[(key, day - 1)];
        if (previous != null) {
          final clock = (event['at'] as String).substring(11);
          if ((target == null || clock.compareTo(target.clock) < 0) &&
              clock.compareTo(previous.clock) <= 0) {
            target = previous;
            broadcastDay--;
          }
        }
        final platforms = target?.platforms;
        if (platforms == null) continue;
        final site = event['site'] as String;
        final siteKey = (key, site, event['site_id'] as String? ?? '');
        final platform = sites[siteKey]!;
        if (platform.lastDay == broadcastDay) continue;
        final data = platform.data;
        sites[siteKey] = (data: data, lastDay: broadcastDay);
        final url = data['url'] as String?;
        platforms.add(
          SchedulePlatform(
            name: meta[site]['title'] as String,
            time: "${broadcastDay == day ? '' : '次日 '}${event['time']}",
            url: url == null || url.isEmpty ? null : Uri.parse(url),
            regions: (data['regions'] as List?)?.cast<String>() ?? const [],
          ),
        );
      }
    }
    for (var day = 0; calendar != null && day < calendar.length; day++) {
      final seen = <int>{};
      for (final post in calendar[day]) {
        final id = post['bgmId'] as int;
        if (scheduledIds.contains(id) || !seen.add(id)) continue;
        days[day].add(
          ScheduleEntry(
            key: 'unknown/$id/$day',
            episodeDate: dates[day],
            post: post,
          ),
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
