import 'dart:async';
import 'dart:io';

import 'package:baka/api/api_config.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/token_response.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/network_service.dart';
import 'package:http/http.dart' as http;

const _bangumiApiBase = 'https://api.bgm.tv';

class BangumiSyncException implements Exception {
  const BangumiSyncException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class BangumiAccount {
  const BangumiAccount({
    required this.username,
    required this.nickname,
    this.avatarUrl,
  });

  final String username;
  final String nickname;
  final String? avatarUrl;

  factory BangumiAccount.fromJson(Map<String, dynamic> json) => BangumiAccount(
    username: json['username'] as String? ?? '',
    nickname: json['nickname'] as String? ?? '',
    avatarUrl: switch (json['avatar']) {
      final Map avatar => avatar['large'] as String?,
      _ => json['avatar_url'] as String?,
    },
  );

  Map<String, dynamic> toJson() => {
    'username': username,
    'nickname': nickname,
    if (avatarUrl != null) 'avatar_url': avatarUrl,
  };
}

class BangumiOAuthBroker {
  const BangumiOAuthBroker({this._api});

  final ApiTransport? _api;
  ApiTransport get _transport => _api ?? apiTransport;

  String get _base => '${ApiConfig.host}/api/v1/bangumi/oauth';

  Future<({String authorizationUrl, String state, DateTime expiresAt})> begin({
    Future<void>? abortTrigger,
  }) async {
    final start = DateTime.now();
    final data = await _transport.postData<Map<String, dynamic>>(
      '$_base/start',
      const {},
      notifyOnError: false,
      abortTrigger: abortTrigger,
    );
    return (
      authorizationUrl: data['authorization_url'] as String,
      state: data['state'] as String,
      expiresAt: start.add(Duration(seconds: data['expires_in'] as int)),
    );
  }

  Future<TokenResponse> waitForCompletion(
    String state, {
    required Duration timeout,
    Future<void>? abortTrigger,
  }) async {
    final uri = Uri.parse(
      '$_base/status',
    ).replace(queryParameters: {'state': state});
    var poll = Completer<void>();
    var stopped = false;
    void stop() {
      stopped = true;
      if (!poll.isCompleted) poll.complete();
    }

    final deadline = Timer(timeout, stop);
    abortTrigger?.then((_) => stop());
    try {
      while (!stopped) {
        final data = await _transport.getData<Map<String, dynamic>>(
          uri.toString(),
          notifyOnError: false,
          abortTrigger: poll.future,
        );
        if (stopped) break;
        if (data['status'] == 'complete') {
          return TokenResponse.fromJson(data, tokenKey: 'access_token');
        }
        if (data['status'] != 'pending') {
          throw const FormatException('无效的 Bangumi 授权状态');
        }
        final next = Timer(const Duration(seconds: 2), poll.complete);
        await poll.future;
        next.cancel();
        poll = Completer<void>();
      }
      throw http.RequestAbortedException(uri);
    } on http.RequestAbortedException {
      if (!deadline.isActive) {
        throw TimeoutException('等待 AniBaka 授权结果超时，请检查网络后重试', timeout);
      }
      rethrow;
    } finally {
      deadline.cancel();
    }
  }

  Future<void> acknowledge(String state) async {
    await _transport.postData<Map<String, dynamic>>('$_base/ack', {
      'state': state,
    }, notifyOnError: false);
  }

  Future<TokenResponse> refresh(String refreshToken) async {
    final data = await _transport.postData<Map<String, dynamic>>(
      '$_base/refresh',
      {'refresh_token': refreshToken},
      notifyOnError: false,
    );
    return TokenResponse.fromJson(data, tokenKey: 'access_token');
  }
}

class BangumiApi {
  BangumiApi({http.Client? client})
    : _client = client ?? NetworkService.createClient();

  final http.Client _client;
  final String _userAgent =
      'AniBakaBaka/AniBaka/${Instances.appVersion} '
      '(${Platform.operatingSystem}) (https://github.com/AniBakaBaka/AniBaka)';
  void close() => _client.close();

  Future<BangumiAccount> getMe(
    String token, {
    Future<void>? abortTrigger,
  }) async {
    final json = await _request<Map<String, dynamic>>(
      'GET',
      '/v0/me',
      token: token,
      abortTrigger: abortTrigger,
    );
    return BangumiAccount.fromJson(json);
  }

  Future<AnimeCollection?> getCollection(String token, int subjectId) async {
    try {
      final json = await _request<Map<String, dynamic>>(
        'GET',
        '/v0/users/-/collections/$subjectId',
        token: token,
      );
      return AnimeCollection.fromBangumi(json);
    } on BangumiSyncException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<Map<int, AnimeCollection>> getAnimeCollections(
    String token,
    String username,
  ) async {
    final user = Uri.encodeComponent(username);
    final byId = <int, AnimeCollection>{};
    await for (final page in _collectionPages(
      token,
      '/v0/users/$user/collections?subject_type=2',
    )) {
      final expected = byId.length + page.length;
      for (final row in page) {
        final item = AnimeCollection.fromBangumi(row);
        byId[item.bgmId!] = item;
      }
      if (byId.length != expected) {
        throw const BangumiSyncException('Bangumi 收藏分页出现重复条目，请重新同步');
      }
    }
    return byId;
  }

  Stream<List<Map<String, dynamic>>> _collectionPages(
    String token,
    String path,
  ) async* {
    var offset = 0;
    while (true) {
      final page = await _request<Map<String, dynamic>>(
        'GET',
        '$path&limit=100&offset=$offset',
        token: token,
      );
      final items = (page['data'] as List).cast<Map<String, dynamic>>();
      final total = page['total'] as int;
      if (items.isEmpty && offset < total) {
        throw const BangumiSyncException('Bangumi 收藏分页不完整，请重新同步');
      }
      if (items.isNotEmpty) yield items;
      offset += items.length;
      if (offset >= total) return;
    }
  }

  /// 写入收藏。[statusOnly] 为 true 时只提交 `type`。
  Future<void> putCollection(
    String token,
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    final subjectId = collection.bgmId;
    if (subjectId == null || subjectId <= 0) return;
    await _request<void>(
      'POST',
      '/v0/users/-/collections/$subjectId',
      token: token,
      body: statusOnly
          ? {'type': collection.status}
          : {
              'type': collection.status,
              'rate': collection.rating,
              'comment': collection.comment ?? '',
              'private': collection.isPrivate,
              'tags': collection.tags,
            },
    );
  }

  Future<void> putEpisodeProgress(
    String token,
    int subjectId,
    int watched,
  ) async {
    final episodes = <({num sort, int id, bool seen})>[];
    var ordered = true;
    await for (final page in _episodePages(token, subjectId)) {
      for (final item in page) {
        final episode = item['episode'] as Map;
        final sort = episode['sort'] as num;
        if (episodes.isNotEmpty && episodes.last.sort > sort) ordered = false;
        episodes.add((
          sort: sort,
          id: episode['id'] as int,
          seen: item['type'] == 2,
        ));
      }
    }
    if (!ordered) episodes.sort((a, b) => a.sort.compareTo(b.sort));
    final doneIds = <int>[], resetIds = <int>[];
    for (var i = 0; i < episodes.length; i++) {
      final episode = episodes[i];
      if (i < watched && !episode.seen) doneIds.add(episode.id);
      if (i >= watched && episode.seen) resetIds.add(episode.id);
    }
    if (doneIds.isNotEmpty) {
      await _putEpisodes(token, subjectId, doneIds, 2);
    }
    if (resetIds.isNotEmpty) {
      await _putEpisodes(token, subjectId, resetIds, 0);
    }
  }

  /// 按集号标记单集；集号是 Bangumi 的 `sort`，不是源数组下标。
  /// 没有这一集时返回 false。
  Future<bool> setEpisodeWatched(
    String token,
    int subjectId,
    num episodeNumber, {
    required bool watched,
  }) async {
    final type = watched ? 2 : 0;
    await for (final page in _episodePages(token, subjectId)) {
      for (final item in page) {
        final episode = item['episode'] as Map;
        if (episode['sort'] != episodeNumber) continue;
        if (item['type'] != type) {
          await _putEpisodes(token, subjectId, [episode['id'] as int], type);
        }
        return true;
      }
    }
    return false;
  }

  Stream<List<Map<String, dynamic>>> _episodePages(
    String token,
    int subjectId,
  ) => _collectionPages(
    token,
    '/v0/users/-/collections/$subjectId/episodes?episode_type=0',
  );

  Future<void> _putEpisodes(
    String token,
    int subjectId,
    List<int> episodeIds,
    int type,
  ) {
    return _request<void>(
      'PATCH',
      '/v0/users/-/collections/$subjectId/episodes',
      token: token,
      body: {'episode_id': episodeIds, 'type': type},
    );
  }

  Future<T> _request<T>(
    String method,
    String path, {
    required String token,
    Map<String, dynamic>? body,
    Future<void>? abortTrigger,
  }) async {
    try {
      final response = await sendHttp(
        _client,
        method,
        Uri.parse('$_bangumiApiBase$path'),
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          HttpHeaders.acceptHeader: 'application/json',
          HttpHeaders.userAgentHeader: _userAgent,
        },
        data: body,
        abortTrigger: abortTrigger,
      );
      // Bangumi mutation endpoints may successfully return 204 with no body.
      if (response.body.isEmpty && null is T) return null as T;
      return decodeJson<T>(response.body);
    } on ApiException catch (error) {
      final status = error.statusCode;
      if (status == 401 || status == 403) {
        throw BangumiSyncException(
          'Bangumi Access Token 无效、已过期或权限不足',
          statusCode: status,
        );
      }
      throw BangumiSyncException(
        error.serverMessage ?? 'Bangumi 请求失败（$status）',
        statusCode: status,
      );
    }
  }
}
