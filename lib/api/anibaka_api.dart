import 'package:baka/api/api_config.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/page.dart';
import 'package:baka/models/play_history.dart';
import 'package:baka/models/watch_party.dart';

/// 收藏、历史及详情的现有接口；新业务接口放在各自业务文件中。
final class AniBakaApi {
  AniBakaApi._();

  static String get _baseUrl => '${ApiConfig.host}/api/v1';

  /// 条目详情单条响应可达数十 KB（海报 / 剧照数组），做有界 LRU：
  /// 只保留最近 16 条、10 分钟内有效，避免长时间浏览把整份详情常驻内存。
  static final _animeDetails =
      RequestCache<(String, int), Map<String, dynamic>?>(
        limit: 16,
        ttl: const Duration(minutes: 10),
        shouldCache: (value) => value != null,
      );

  /// 集截图按 (bgm_id / tmdb_id / tvdb_id, season, episode) 缓存。
  static final _episodeStills =
      RequestCache<
        ({
          String origin,
          int? bgmId,
          int? tmdbId,
          String? tvdbId,
          int season,
          int episode,
        }),
        Map<String, dynamic>?
      >(
        limit: 16,
        ttl: const Duration(minutes: 10),
        shouldCache: (value) => value != null,
      );

  static Future<AnimeCollection?> _getCollection(String url) async {
    final value = await apiTransport.getOptionalData<Map<String, dynamic>>(url);
    return value == null ? null : AnimeCollection.fromJson(value);
  }

  static Future<bool> _deleted(String url) async => ApiTransport.accepted(
    await apiTransport.deleteJson<Map<String, dynamic>>(url),
  );

  static Future<AnimeCollection> saveCollection(
    AnimeCollection collection,
  ) async => AnimeCollection.fromJson(
    await apiTransport.postData<Map<String, dynamic>>(
      '$_baseUrl/collection',
      collection.toJson(),
    ),
  );

  static Future<({List<AnimeCollection> list, int total, int pageSize})>
  getCollections({
    int page = 1,
    int pageSize = 20,
    int? status,
    int? bgmId,
  }) async {
    final uri = Uri.parse('$_baseUrl/collection').replace(
      queryParameters: {
        'page': '$page',
        'page_size': '$pageSize',
        if (status != null) 'status': '$status',
        if (bgmId != null) 'bgm_id': '$bgmId',
      },
    );
    final pageData = await apiTransport.getData<Map<String, dynamic>>(
      uri.toString(),
    );
    return (
      list: [
        for (final item in pageData['list'] as List? ?? const [])
          AnimeCollection.fromJson(item as Map<String, dynamic>),
      ],
      total: pageData['total'] as int,
      pageSize: pageData['page_size'] as int,
    );
  }

  /// A null filter counts the entire collection, including unknown statuses.
  static Future<Map<CollectionStatus?, int>> getCollectionStats() async {
    final json = await apiTransport.getData<Map<String, dynamic>>(
      '$_baseUrl/collection/stats',
    );
    return {
      null: json['total'] as int,
      for (final status in CollectionStatus.values)
        status:
            json[switch (status) {
                  CollectionStatus.doing => 'do',
                  CollectionStatus.onHold => 'on_hold',
                  _ => status.name,
                }]
                as int,
    };
  }

  static Future<AnimeCollection?> getCollectionByPostId(int postId) =>
      _getCollection('$_baseUrl/collection/post/$postId');

  static Future<AnimeCollection?> getCollectionByBgmId(int bgmId) =>
      _getCollection('$_baseUrl/bgm-collection/$bgmId');

  static Future<bool> deleteCollection(int postId) =>
      _deleted('$_baseUrl/collection/$postId');

  static Future<bool> deleteCollectionByBgmId(int bgmId) =>
      _deleted('$_baseUrl/bgm-collection/$bgmId');

  static Future<void> savePlayHistory(
    PlayHistory history, {
    bool notifyOnError = true,
  }) async {
    await apiTransport.postData<Map<String, dynamic>>(
      '$_baseUrl/play-history',
      history.toJson(),
      notifyOnError: notifyOnError,
    );
  }

  static Future<List<PlayHistory>> getPlayHistory({
    int pageSize = 20,
    int page = 1,
  }) async {
    final json = await apiTransport.getData<Map<String, dynamic>>(
      '$_baseUrl/play-history?page_size=$pageSize&page=$page',
    );
    return parseList(json['list'], PlayHistory.fromJson);
  }

  static Future<void> deletePlayHistory(Set<int> ids) async {
    final data = await apiTransport.postData<Map<String, dynamic>>(
      '$_baseUrl/play-history/batch-delete',
      {'ids': ids.toList()},
    );
    if (data['count'] != ids.length) {
      throw StateError('部分云端记录未删除，请重试');
    }
  }

  static Future<bool> clearPlayHistory() =>
      _deleted('$_baseUrl/play-history-clear');

  static Future<Map<String, dynamic>?> getAnimeDetail(int bgmId) =>
      _animeDetails.get(
        (ApiConfig.host, bgmId),
        () => apiTransport.getData<Map<String, dynamic>?>(
          '$_baseUrl/anime/detail?bgm_id=$bgmId',
          notifyOnError: false,
        ),
      );

  static Map<String, dynamic>? peekAnimeDetail(int bgmId) =>
      _animeDetails.peek((ApiConfig.host, bgmId));

  static Future<Map<String, dynamic>?> getEpisodeStills({
    int? bgmId,
    int? tmdbId,
    String? tvdbId,
    int season = 1,
    int episode = 1,
  }) {
    final key = (
      origin: ApiConfig.host,
      bgmId: bgmId,
      tmdbId: tmdbId,
      tvdbId: tvdbId,
      season: season,
      episode: episode,
    );
    return _episodeStills.get(key, () {
      final uri = Uri.parse('$_baseUrl/anime/episode/stills').replace(
        queryParameters: {
          if (tmdbId != null && tmdbId > 0) 'tmdb_id': '$tmdbId',
          if (bgmId != null && bgmId > 0) 'bgm_id': '$bgmId',
          if (tvdbId != null && tvdbId.isNotEmpty) 'tvdb_id': tvdbId,
          'season': '$season',
          'ep': '$episode',
        },
      );
      return apiTransport.getData<Map<String, dynamic>?>(
        uri.toString(),
        notifyOnError: false,
      );
    });
  }

  static String get _watchBaseUrl => '$_baseUrl/watch';

  static Future<WatchPartyInvite> createWatchRoom(
    WatchPartyMedia media,
  ) async => WatchPartyInvite.fromJson(
    await apiTransport.postData<Map<String, dynamic>>('$_watchBaseUrl/rooms', {
      'media': media.toJson(),
    }, notifyOnError: false),
  );

  static Future<List<WatchPartyInvite>> listWatchRooms({
    Future<void>? abortTrigger,
  }) async {
    final data = await apiTransport.getData<Map<String, dynamic>>(
      '$_watchBaseUrl/rooms',
      notifyOnError: false,
      abortTrigger: abortTrigger,
    );
    return [
      for (final room in data['rooms'] as List<dynamic>)
        WatchPartyInvite.fromJson(room as Map<String, dynamic>),
    ];
  }

  static Future<WatchPartyInvite> getWatchInvite(String code) async =>
      WatchPartyInvite.fromJson(
        await apiTransport.getData<Map<String, dynamic>>(
          '$_watchBaseUrl/invites/${Uri.encodeComponent(code)}',
          notifyOnError: false,
        ),
      );

  static Future<String> joinWatchRoom(String code, String nickname) async {
    final data = await apiTransport.postData<Map<String, dynamic>>(
      '$_watchBaseUrl/invites/${Uri.encodeComponent(code)}/join',
      {'nickname': nickname},
      notifyOnError: false,
    );
    return data['websocketUrl'] as String;
  }

  static Future<void> closeWatchRoom(String roomId) async {
    await _deleted('$_watchBaseUrl/rooms/${Uri.encodeComponent(roomId)}');
  }
}
