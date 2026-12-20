import 'package:baka/api/api_config.dart';
import 'package:baka/api/bgm.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/models/anime_schedule.dart';
import 'package:baka/utils/json_values.dart';

class ScheduleService {
  const ScheduleService({this._api});

  final ApiTransport? _api;

  Future<ScheduleWeek> loadWeek(DateTime monday, {bool force = false}) async {
    // 两端各取一天，才能区分周日深夜放送和周一提前上线。
    final start = scheduleDate(monday.subtract(const Duration(days: 1)));
    final (timetable, calendar) = await (
      _loadSource(
        '放送排期',
        () => (_api ?? apiTransport).getData<Map<String, dynamic>>(
          '${ApiConfig.host}/api/v1/anime/schedule?date=$start&days=9&tz=Asia/Shanghai',
          notifyOnError: false,
        ),
      ),
      _loadSource('番剧日历', () => getBgmCalendar(force: force)),
    ).wait;
    if (timetable == null && calendar == null) {
      throw StateError('暂时无法获取更新时间表');
    }
    return mergeScheduleWeek(
      monday: monday,
      calendar: calendar,
      timetable: timetable,
    );
  }

  Future<T?> _loadSource<T>(String name, Future<T> Function() load) async {
    try {
      return await load();
    } catch (error, stackTrace) {
      Log.w('Schedule', '$name加载失败', error, stackTrace);
      return null;
    }
  }

  Future<Map<String, String>> loadEpisodeLabels(
    int id,
    DateTime monday, {
    bool refresh = false,
  }) async {
    final start = scheduleDate(monday);
    // 日本深夜放送的章节日期可能落在下周一。
    final end = scheduleDate(monday.add(const Duration(days: 7)));
    final episodes = await getBgmEpisodes(id, refresh: refresh);
    final labels = <String, StringBuffer>{};
    for (final episode in episodes) {
      final date = episode['airdate'] as String;
      if (date.compareTo(start) < 0 || date.compareTo(end) > 0) continue;
      final label = labels.putIfAbsent(date, StringBuffer.new);
      if (label.isNotEmpty) label.writeln();
      final sort = episode['sort'] as num;
      if (sort > 0) {
        label.write('第 ${sort == sort.round() ? sort.toInt() : sort} 话 · ');
      }
      label.write(
        trimmed(episode['name_cn']) ?? trimmed(episode['name']) ?? '本集标题待公布',
      );
    }
    return {
      for (final entry in labels.entries) entry.key: entry.value.toString(),
    };
  }
}
