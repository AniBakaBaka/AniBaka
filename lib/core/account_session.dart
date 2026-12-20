import 'dart:convert';

import 'package:baka/core/app_logger.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/token_response.dart';
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';

/// Owns account identity and serializes credential writes across transitions.
/// [generation] changes on every identity change so in-flight work for the
/// previous identity can be discarded.
class AccountSession {
  AccountSession(this.preferences, {required this.refreshTokens})
    : _credentials = TokenResponse(
        preferences.getString(_tokenKey) ?? '',
        refreshToken: preferences.getString(_refreshKey),
        expiresAt: DateTime.tryParse(preferences.getString(_expiresKey) ?? ''),
      ) {
    if (token.isEmpty) return;
    final stored = preferences.getString(_userKey);
    if (stored == null) return;
    try {
      _user.value = AppUser.fromJson(
        jsonDecode(stored) as Map<String, dynamic>,
      );
    } catch (error) {
      Log.w('Account', 'Stored profile unreadable; signed out view', error);
    }
  }

  static const _tokenKey = 'usertoken';
  static const _refreshKey = 'refresh_token';
  static const _expiresKey = 'token_expires_at';
  static const _userKey = 'userinfo';

  final SharedPreferences preferences;
  final Future<TokenResponse?> Function(String refreshToken) refreshTokens;
  final _user = _UserNotifier(const AppUser.guest());
  ValueListenable<AppUser> get user => _user;
  TokenResponse _credentials;
  TokenResponse get credentials => _credentials;
  String get token => _credentials.token;
  int generation = 0;
  bool closed = false;
  Future<bool>? _refresh;
  Future<void>? _writes;

  bool get isLoggedIn => user.value.isLoggedIn;

  Future<void> login(TokenResponse credentials, AppUser next) {
    if (closed) throw StateError('Account session is closed');
    generation++;
    _refresh = null;
    _credentials = credentials;
    Log.i('Account', token.isEmpty ? 'Signed out' : 'Signed in as ${next.id}');
    final write = _persist(
      _storedCredentials
        ..[_userKey] = token.isEmpty ? null : jsonEncode(next.toJson()),
    );
    _user.value = next;
    return write;
  }

  Future<void> logout() =>
      login(const TokenResponse(''), const AppUser.guest());

  /// Notifies account listeners when a linked identity (such as Bangumi)
  /// changes without altering the AniBaka [AppUser] value.
  void notifyIdentityChanged() => _user.notify();

  Future<void> saveUser(AppUser next) {
    if (closed || token.isEmpty || (isLoggedIn && next.id != user.value.id)) {
      throw StateError('账号已变更，无法保存用户资料');
    }
    final write = _persist({_userKey: jsonEncode(next.toJson())});
    _user.value = next;
    return write;
  }

  /// Concurrent callers share one refresh; a refresh that outlives its
  /// identity reports false and stores nothing.
  Future<bool> refresh() {
    final revision = generation;
    return _refresh ??= _refreshCredentials(revision).whenComplete(() {
      if (revision == generation) _refresh = null;
    });
  }

  Future<bool> _refreshCredentials(int revision) async {
    final refreshToken = _credentials.refreshToken;
    if (closed ||
        token.isEmpty ||
        refreshToken == null ||
        refreshToken.isEmpty) {
      return false;
    }
    final next = await refreshTokens(refreshToken);
    if (closed || revision != generation) return false;
    if (next == null || next.token.isEmpty) {
      Log.w('Account', 'Refresh token rejected');
      return false;
    }
    _credentials = next.refreshToken == null
        ? TokenResponse(
            next.token,
            refreshToken: refreshToken,
            expiresAt: next.expiresAt,
          )
        : next;
    await _persist(_storedCredentials);
    return revision == generation;
  }

  Map<String, String?> get _storedCredentials => {
    _tokenKey: token.isEmpty ? null : token,
    _refreshKey: _credentials.refreshToken,
    _expiresKey: _credentials.expiresAt?.toUtc().toIso8601String(),
  };

  Future<void> _persist(Map<String, String?> values) {
    final write = (_writes ?? Future<void>.value()).then((_) async {
      final saved = await Future.wait([
        for (final MapEntry(:key, :value) in values.entries)
          value == null
              ? preferences.remove(key)
              : preferences.setString(key, value),
      ]);
      if (saved.contains(false)) throw StateError('无法保存账号信息');
    });
    _writes = write.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) =>
          Log.e('Account', 'Credential write failed', error, stack),
    );
    return write;
  }

  Future<void> close() {
    closed = true;
    generation++;
    return _writes ?? Future<void>.value();
  }
}

class _UserNotifier extends ValueNotifier<AppUser> {
  _UserNotifier(super.value);

  void notify() => notifyListeners();
}
