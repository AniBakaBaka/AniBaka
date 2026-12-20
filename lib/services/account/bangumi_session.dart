import 'dart:async';
import 'dart:convert';

import 'package:baka/api/api_config.dart';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/token_response.dart';
import 'package:baka/utils/json_values.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BangumiSession {
  BangumiSession(
    this.accountSession,
    this.api, {
    this._oauth = const BangumiOAuthBroker(),
  });

  SharedPreferences get preferences => accountSession.preferences;
  final AccountSession accountSession;
  int generation = 0;
  BangumiAccount? _account;
  Future<String>? _refresh;
  Completer<void>? _loginAbort;
  int _advanceGeneration() {
    _refresh = null;
    _episodeWrites.clear();
    _lastWatched = null;
    return ++generation;
  }

  void ensureCurrent(int revision) {
    if (revision != generation) {
      throw const BangumiSyncException('Bangumi 账号已变更');
    }
  }

  static const _tokenKey = 'bangumi_access_token';
  static const _refreshTokenKey = 'bangumi_refresh_token';
  static const _tokenExpiresAtKey = 'bangumi_token_expires_at';
  static const _accountKey = 'bangumi_account';
  static const _snapshotKey = 'bangumi_sync_snapshot';
  static const _pendingPushKey = 'bangumi_sync_pending_push';
  static const _lastSyncKey = 'bangumi_last_sync_at';
  static const _localSnapshotKey = 'bangumi_local_sync_snapshot';
  static const _localPendingPushKey = 'bangumi_local_sync_pending_push';
  static const _localLastSyncKey = 'bangumi_local_last_sync_at';
  static const _autoMarkEpisodeKey = 'bangumi_auto_mark_episode';
  static const _quickMarkGridKey = 'bangumi_quick_mark_grid';

  final BangumiApi api;
  final BangumiOAuthBroker _oauth;

  bool get isLocalMode => accountSession.token.isEmpty;

  bool get autoMarkEpisode => preferences.getBool(_autoMarkEpisodeKey) ?? true;

  Future<void> setAutoMarkEpisode(bool value) async {
    await preferences.setBool(_autoMarkEpisodeKey, value);
  }

  bool get quickMarkGrid => preferences.getBool(_quickMarkGridKey) ?? true;

  Future<void> setQuickMarkGrid(bool value) async {
    await preferences.setBool(_quickMarkGridKey, value);
  }

  String scopedKey(String base) {
    final owner = account?.username ?? '';
    final key = '$base:$owner';
    return isLocalMode ? key : '$key:site:${accountSession.user.value.id}';
  }

  String get snapshotKey =>
      scopedKey(isLocalMode ? _localSnapshotKey : _snapshotKey);
  String get pendingPushKey =>
      scopedKey(isLocalMode ? _localPendingPushKey : _pendingPushKey);
  String get lastSyncKey =>
      scopedKey(isLocalMode ? _localLastSyncKey : _lastSyncKey);

  bool get isConnected => (preferences.getString(_tokenKey) ?? '').isNotEmpty;

  BangumiAccount? get account {
    if (_account != null) return _account;
    final value = preferences.getString(_accountKey);
    if (value == null || value.isEmpty) return null;
    try {
      return _account = BangumiAccount.fromJson(
        jsonDecode(value) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveAccount(BangumiAccount account) async {
    _account = account;
    if (!await preferences.setString(
      _accountKey,
      jsonEncode(account.toJson()),
    )) {
      throw const BangumiSyncException('无法保存 Bangumi 账号');
    }
  }

  DateTime? get lastSyncAt {
    return DateTime.tryParse(preferences.getString(lastSyncKey) ?? '');
  }

  Future<BangumiAccount> loginWithOAuth(
    Future<void> Function(String url) authorize, {
    required Completer<void> cancellation,
  }) async {
    final site = accountSession.generation;
    final host = ApiConfig.host;
    bool sameSite() =>
        site == accountSession.generation && host == ApiConfig.host;
    late String state;
    final user = await _connect(
      (abort) async {
        final login = await _oauth.begin(abortTrigger: abort.future);
        if (abort.isCompleted) {
          throw const BangumiSyncException('Bangumi 登录已取消');
        }
        state = login.state;
        await authorize(login.authorizationUrl);
        if (abort.isCompleted || !sameSite()) {
          throw const BangumiSyncException('Bangumi 登录已取消');
        }
        return _oauth.waitForCompletion(
          state,
          abortTrigger: abort.future,
          timeout: login.expiresAt.difference(DateTime.now()),
        );
      },
      cancellation: cancellation,
      sameSite: sameSite,
    );
    if (sameSite()) {
      unawaited(_oauth.acknowledge(state).catchError((Object _) {}));
    }
    return user;
  }

  Future<BangumiAccount> connect(String rawToken) async {
    final token = rawToken.trim().replaceFirst(
      RegExp(r'^Bearer\s+', caseSensitive: false),
      '',
    );
    if (token.isEmpty) {
      throw const BangumiSyncException('请输入 Bangumi Access Token');
    }
    return _connect((_) async => TokenResponse(token));
  }

  void cancelLogin() {
    final abort = _loginAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
    _loginAbort = null;
  }

  Future<BangumiAccount> _connect(
    Future<TokenResponse> Function(Completer<void> abort) credentials, {
    Completer<void>? cancellation,
    bool Function()? sameSite,
  }) async {
    cancelLogin();
    final abort = _loginAbort = cancellation ?? Completer<void>();
    void checkLogin() {
      if (abort.isCompleted || sameSite?.call() == false) {
        throw const BangumiSyncException('Bangumi 登录已取消');
      }
    }

    try {
      final token = await credentials(abort);
      checkLogin();
      final user = await api.getMe(token.token, abortTrigger: abort.future);
      checkLogin();
      if (user.username.isEmpty) {
        throw const BangumiSyncException('无法识别 Bangumi 账号');
      }
      final revision = _advanceGeneration();
      await Future.wait([_saveToken(token), _saveAccount(user)]);
      ensureCurrent(revision);
      accountSession.notifyIdentityChanged();
      return user;
    } finally {
      if (identical(_loginAbort, abort)) cancelLogin();
    }
  }

  Future<void> disconnect() async {
    cancelLogin();
    _advanceGeneration();
    final owner = account?.username;
    const syncKeys = {
      _snapshotKey,
      _pendingPushKey,
      _lastSyncKey,
      _localSnapshotKey,
      _localPendingPushKey,
      _localLastSyncKey,
    };
    _account = null;
    await Future.wait([
      preferences.remove(_tokenKey),
      preferences.remove(_refreshTokenKey),
      preferences.remove(_tokenExpiresAtKey),
      preferences.remove(_accountKey),
      for (final key in preferences.getKeys())
        if (syncKeys.contains(key) ||
            (owner != null &&
                syncKeys.any(
                  (base) =>
                      key == '$base:$owner' ||
                      key.startsWith('$base:$owner:site:'),
                )))
          preferences.remove(key),
    ]);
    accountSession.notifyIdentityChanged();
  }

  /// 读取当前 Bangumi 账号的单条收藏，供详情页显示真实状态。
  Future<AnimeCollection?> getCollection(int subjectId) async {
    final revision = generation;
    final token = await accessToken();
    ensureCurrent(revision);
    final result = await api.getCollection(token, subjectId);
    ensureCurrent(revision);
    return result;
  }

  /// 读取当前 Bangumi 账号的全部动画收藏。
  Future<Map<int, AnimeCollection>> getCollections() async {
    final revision = generation;
    final token = await accessToken();
    ensureCurrent(revision);
    final user = await resolveAccount(token);
    ensureCurrent(revision);
    final remote = await api.getAnimeCollections(token, user.username);
    ensureCurrent(revision);
    return remote;
  }

  Future<BangumiAccount> resolveAccount(String token) async {
    final cached = account;
    if (cached != null) return cached;
    final revision = generation;
    final user = await api.getMe(token);
    ensureCurrent(revision);
    await _saveAccount(user);
    ensureCurrent(revision);
    accountSession.notifyIdentityChanged();
    return user;
  }

  /// 直接写入 Bangumi 收藏状态；Access Token 只保存在本机。
  /// [statusOnly] 只提交状态，不动打分、标签、私密与评语。
  Future<void> updateCollection(
    AnimeCollection collection, {
    bool statusOnly = false,
  }) async {
    final revision = generation;
    final token = await accessToken();
    ensureCurrent(revision);
    await api.putCollection(token, collection, statusOnly: statusOnly);
    ensureCurrent(revision);
  }

  final _episodeWrites =
      <(int, num), ({bool watched, bool automatic, Future<bool> result})>{};
  // 播放器会连续保存当前一集的进度。
  (int, num)? _lastWatched;

  Future<bool> setEpisodeWatched({
    required int subjectId,
    required num episodeNumber,
    required bool watched,
    bool automatic = false,
  }) {
    final revision = generation;
    final key = (subjectId, episodeNumber);
    final previous = _episodeWrites[key];
    if (previous != null &&
        previous.watched == watched &&
        previous.automatic == automatic) {
      return previous.result;
    }
    if (previous == null && automatic && watched && _lastWatched == key) {
      return Future.value(true);
    }
    Future<bool> send() async {
      if (previous != null) {
        try {
          await previous.result;
        } catch (_) {
          /* A later choice can still succeed. */
        }
      }
      ensureCurrent(revision);
      final token = await accessToken();
      ensureCurrent(revision);
      if (automatic && watched) {
        final current = await api.getCollection(token, subjectId);
        ensureCurrent(revision);
        if (current == null || current.status == CollectionStatus.wish.value) {
          await api.putCollection(
            token,
            AnimeCollection(
              bgmId: subjectId,
              status: CollectionStatus.doing.value,
            ),
            statusOnly: true,
          );
          ensureCurrent(revision);
        }
      }
      final saved = await api.setEpisodeWatched(
        token,
        subjectId,
        episodeNumber,
        watched: watched,
      );
      ensureCurrent(revision);
      if (saved && watched) {
        _lastWatched = key;
      } else if (_lastWatched == key) {
        _lastWatched = null;
      }
      return saved;
    }

    late final Future<bool> result;
    result = send().whenComplete(() {
      if (identical(_episodeWrites[key]?.result, result)) {
        _episodeWrites.remove(key);
      }
    });
    _episodeWrites[key] = (
      watched: watched,
      automatic: automatic,
      result: result,
    );
    return result;
  }

  Future<String> accessToken() async {
    final token = preferences.getString(_tokenKey);
    if (token == null || token.isEmpty) {
      throw const BangumiSyncException('请先登录 Bangumi');
    }
    final stored = preferences.getString(_tokenExpiresAtKey);
    final expiry = stored == null ? null : DateTime.tryParse(stored);
    if (expiry == null || expiry.isAfter(DateTime.now())) return token;

    final refreshToken = preferences.getString(_refreshTokenKey);
    if (refreshToken == null || refreshToken.isEmpty) {
      throw const BangumiSyncException('Bangumi 登录已过期，请重新登录');
    }
    if (isLocalMode) {
      throw const BangumiSyncException('AniBaka账号未登录，无法续期 Bangumi 登录');
    }
    final revision = generation;
    return _refresh ??= _refreshToken(refreshToken, revision).whenComplete(() {
      if (revision == generation) _refresh = null;
    });
  }

  Future<String> _refreshToken(String previous, int revision) async {
    final token = await _oauth.refresh(previous);
    ensureCurrent(revision);
    await _saveToken(token, previousRefresh: previous);
    ensureCurrent(revision);
    return token.token;
  }

  Future<void> _saveToken(
    TokenResponse token, {
    String? previousRefresh,
  }) async {
    final refresh = token.refreshToken;
    final nextRefresh = refresh == null || refresh.isEmpty
        ? previousRefresh
        : refresh;
    final saved = await Future.wait([
      preferences.setString(_tokenKey, token.token),
      nextRefresh == null
          ? preferences.remove(_refreshTokenKey)
          : preferences.setString(_refreshTokenKey, nextRefresh),
      token.expiresAt == null
          ? preferences.remove(_tokenExpiresAtKey)
          : preferences.setString(
              _tokenExpiresAtKey,
              token.expiresAt!.toUtc().toIso8601String(),
            ),
    ]);
    if (saved.contains(false)) {
      throw const BangumiSyncException('无法保存 Bangumi 凭证');
    }
  }

  Map<String, String> loadSnapshots() {
    final value = preferences.getString(snapshotKey);
    if (value == null || value.isEmpty) return {};
    try {
      return (jsonDecode(value) as Map).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Set<int> loadPendingPush() {
    final value = preferences.getString(pendingPushKey);
    if (value == null || value.isEmpty) return {};
    try {
      return (jsonDecode(value) as List).map(toInt).whereType<int>().toSet();
    } catch (_) {
      return {};
    }
  }
}
