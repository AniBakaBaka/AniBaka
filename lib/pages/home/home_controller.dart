import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/anime_filter.dart';
import 'package:flutter/foundation.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/api/post.dart';
import 'package:baka/core/app_storage.dart';

typedef HomeItem = Map;
typedef HomeItems = List<HomeItem>;

/// 首页的数据与请求状态。各板块独立通知 UI，网络结果缓存 24 小时。
class HomeController {
  static const List<int> rankDays = [1000, 90, 30, 2];
  static const _recommendedKey = 'home_feed_bgm_v4_推荐';

  static final _requests = RequestCache<String, HomeItems>(limit: 0);

  final DateTime Function() _now;
  late String _swipersKey;
  int _swipersRequest = 0;
  final feed = FilteredPages<Map>(ContentFilter.isNsfw);
  final ValueNotifier<HomeItems> swipers = ValueNotifier(const []);
  final ValueNotifier<List<HomeItems>> schedule = ValueNotifier(
    _emptyGroups(7),
  );
  final ranks = ValueNotifier(List<HomeItems?>.filled(rankDays.length, null));
  final ValueNotifier<int> week = ValueNotifier(DateTime.now().weekday - 1);
  final ValueNotifier<int> rankIndex = ValueNotifier(0);
  final filter = ValueNotifier(AnimeFilter.presets.first);

  int? _nextPage = 1;
  bool get hasMore => _nextPage != null;
  int _feedRequest = 0;
  final loadingFeed = ValueNotifier(false);
  ({AnimeFilter filter, bool force, Future<bool> result})? _firstPage;
  bool _disposed = false;

  HomeController({DateTime Function()? now}) : _now = now ?? DateTime.now {
    final cachedFeed = _cachedItems(_recommendedKey, allowExpired: true);
    if (cachedFeed != null) {
      feed.addPage(cachedFeed, reset: true);
      _nextPage = cachedFeed.isEmpty ? null : 2;
    }
    _swipersKey = _swiperCacheKey(_seasonStart(_now()));
    if (!Instances.isTV) {
      swipers.value = _cachedItems(_swipersKey, allowExpired: true) ?? const [];
      ranks.value[0] = _cachedItems('home_rank_bgm_v2_0', allowExpired: true);
    }
    if (Instances.isDesktopPlatform) {
      final cached = peekBgmCalendar(allowExpired: true);
      if (cached != null) schedule.value = cached;
    }
  }

  /// The constructor has already published the cached first page. Only
  /// refresh expired or missing sections, otherwise the first frame is
  /// immediately followed by an identical rebuild of the lists.
  Future<void> refresh({bool force = true}) async {
    await Future.wait([
      if (force || _cachedItems(_recommendedKey) == null)
        loadFeed(force: force),
      if (!Instances.isTV) ...[
        if (force ||
            _cachedItems('home_rank_bgm_v2_${rankIndex.value}') == null)
          loadRank(force: force),
        if (force || _cachedItems(_swipersKey) == null)
          loadSwipers(force: force),
      ],
      if (Instances.isDesktopPlatform && (force || peekBgmCalendar() == null))
        loadSchedule(force: force),
    ]);
  }

  static List<HomeItems> _emptyGroups(int count) =>
      List<HomeItems>.filled(count, const []);

  Iterable<AnimeFilter> get displayFilters sync* {
    yield* AnimeFilter.presets;
    if (filter.value.feed == null) yield filter.value;
  }

  void dispose() {
    _disposed = true;
    ++_feedRequest;
    _firstPage = null;
    ++_swipersRequest;
    feed.dispose();
    loadingFeed.dispose();
    swipers.dispose();
    schedule.dispose();
    ranks.dispose();
    week.dispose();
    rankIndex.dispose();
    filter.dispose();
  }

  Future<void> loadFeed({bool force = false}) async {
    if (_disposed) return;
    final selected = filter.value;
    final running = _firstPage;
    if (running != null &&
        running.filter == selected &&
        (!force || running.force)) {
      await running.result;
      return;
    }
    final request = ++_feedRequest;
    final result = _loadPage(1, request, force: force);
    _firstPage = (filter: selected, force: force, result: result);
    await result;
    if (request == _feedRequest) _firstPage = null;
  }

  Future<bool> loadMore() async {
    if (_disposed) return false;
    final request = _feedRequest;
    final first = _firstPage;
    if (first != null) {
      final ready = await first.result;
      if (request != _feedRequest) return !_disposed;
      if (!ready) return hasMore;
    }
    final page = _nextPage;
    if (page == null) return false;
    if (loadingFeed.value) return true;
    await _loadPage(page, request);
    return !_disposed && (request != _feedRequest || hasMore);
  }

  Future<bool> _loadPage(int page, int request, {bool force = false}) async {
    loadingFeed.value = true;
    try {
      final items = await _fetchFeed(filter.value, page, force: force);
      if (request != _feedRequest) return true;
      _nextPage = items.isEmpty ? null : page + 1;
      if (page == 1 || items.isNotEmpty) {
        feed.addPage(items, reset: page == 1);
      }
      return items.isNotEmpty;
    } catch (error) {
      Log.w('Home', 'home feed page $page: $error');
      return false;
    } finally {
      if (request == _feedRequest) loadingFeed.value = false;
    }
  }

  Future<void> selectFilter(AnimeFilter value) async {
    if (_disposed || filter.value == value) return;
    filter.value = value;
    _nextPage = 1;
    feed.addPage(const [], reset: true);
    await loadFeed();
  }

  Future<HomeItems> _fetchFeed(
    AnimeFilter selected,
    int page, {
    bool force = false,
  }) async {
    const pageSize = 21;

    Future<HomeItems> fetch() async {
      final offset = (page - 1) * pageSize;
      switch (selected.feed) {
        case AnimeFeed.pure:
          return getPost('', '推荐', page, 50);
        case AnimeFeed.recommended:
          final subjects = await getTrendingSubjects(
            type: 2,
            limit: pageSize,
            offset: offset,
          );
          return convertBgmSubjectsToAppFormat(
            subjects,
            trending: true,
          ).toList();
        case AnimeFeed.latest:
        case null:
          final latest = selected.feed == AnimeFeed.latest;
          final subjects = await searchBgm(
            tags: selected.tags,
            limit: pageSize,
            offset: offset,
            sort: latest ? 'heat' : 'rank',
            airDate: latest
                ? AnimeFilter(year: _now().year).airDate
                : selected.airDate,
          );
          return convertBgmSubjectsToAppFormat(subjects).toList();
      }
    }

    if (page > 1 || selected.feed == AnimeFeed.pure) return fetch();
    final cacheKey = selected.feed == AnimeFeed.recommended
        ? _recommendedKey
        : 'home_feed_filter_v4_${selected.feed == AnimeFeed.latest ? _now().year : ''}_${selected.cacheKey}';
    return _cached(cacheKey, fetch, force: force);
  }

  Future<void> loadSwipers({bool force = false}) async {
    final season = _seasonStart(_now());
    final key = _swiperCacheKey(season);
    final request = ++_swipersRequest;
    if (_swipersKey != key) {
      _swipersKey = key;
      swipers.value = const [];
    }
    try {
      final items = await _cached(
        key,
        () => _fetchSwipers(season),
        force: force,
      );
      if (request != _swipersRequest ||
          key != _swiperCacheKey(_seasonStart(_now()))) {
        return;
      }
      swipers.value = items;
    } catch (error) {
      Log.w('Home', 'home swipers: $error');
    }
  }

  static DateTime _seasonStart(DateTime date) =>
      DateTime(date.year, ((date.month - 1) ~/ 3) * 3 + 1);

  static String _swiperCacheKey(DateTime season) =>
      'home_swiper_bgm_season_v1_${season.year}_${season.month}';

  /// 当季首播的 TV / WEB 动画按 Bangumi 收藏热度选取，名单不依赖站内帖子。
  static Future<HomeItems> _fetchSwipers(DateTime season) async {
    final end = DateTime(season.year, season.month + 3);
    final subjects = await searchBgm(
      limit: 24,
      sort: 'heat',
      airDate: [
        '>=${season.toIso8601String().substring(0, 10)}',
        '<${end.toIso8601String().substring(0, 10)}',
      ],
    );
    final candidates = subjects.where((subject) {
      final platform = subject['platform']?.toString().toLowerCase();
      final date = DateTime.tryParse(subject['date']?.toString() ?? '');
      return (platform == 'tv' || platform == 'web') &&
          subject['nsfw'] != true &&
          date != null &&
          !date.isBefore(season) &&
          date.isBefore(end);
    });
    final seen = <int>{};
    final items = convertBgmSubjectsToAppFormat(candidates)
        .where(
          (item) =>
              resolveCoverImage(item) != null && seen.add(item['bgmId'] as int),
        )
        .take(6)
        .toList();
    // 不把上游空响应缓存一天；同季已有内容可保留，后续刷新还能重试。
    if (items.isEmpty) throw StateError('Bangumi 当季暂无可展示的番剧');

    return items;
  }

  Future<void> loadRank({bool force = false}) async {
    final index = rankIndex.value;
    try {
      final items = await _cached('home_rank_bgm_v2_$index', () async {
        final subjects = await searchBgm(
          limit: 21,
          sort: 'rank',
          airDate: _rankAirDateFilter(rankDays[index]),
        );
        return convertBgmSubjectsToAppFormat(subjects).toList();
      }, force: force);
      if (!_disposed) ranks.value = List.of(ranks.value)..[index] = items;
    } catch (error) {
      Log.w('Home', 'home rank $index: $error');
      if (!_disposed && ranks.value[index] == null) {
        ranks.value = List.of(ranks.value)..[index] = const [];
      }
    }
  }

  /// 排行榜各档期对应的 BGM 放送日期下限；总榜不限日期。
  static List<String>? _rankAirDateFilter(int days) {
    if (days >= 1000) return null;
    final start = DateTime.now().subtract(Duration(days: days));
    return ['>=${start.toIso8601String().substring(0, 10)}'];
  }

  Future<void> selectRank(int index) async {
    if (rankIndex.value == index) return;
    rankIndex.value = index;
    if (ranks.value[index]?.isNotEmpty != true) await loadRank();
  }

  Future<void> loadSchedule({bool force = false}) async {
    try {
      final days = await getBgmCalendar(force: force);
      if (!_disposed) schedule.value = days;
    } catch (error) {
      Log.w('Home', 'home schedule: $error');
    }
  }

  /// 读取缓存，并合并同一 key 的并发网络请求。
  static Future<HomeItems> _cached(
    String key,
    Future<HomeItems> Function() loader, {
    bool force = false,
  }) {
    if (!force) {
      final cached = _cachedItems(key);
      if (cached != null) return Future.value(cached);
    }

    return _requests.get(key, () async {
      final data = await loader();
      await AppStorage.homeCache.write(key, data);
      return data;
    });
  }

  static HomeItems? _cachedItems(String key, {bool allowExpired = false}) {
    final cached = AppStorage.homeCache.read(key, allowExpired: allowExpired);
    return cached is List ? cached.cast<Map>() : null;
  }
}
