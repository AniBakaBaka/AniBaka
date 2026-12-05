/// 登录 / 刷新接口返回的凭证。
///
/// `expires_in`（相对秒数，线上现状）优先于 `token_expires_at`（绝对时间），
/// 两者都缺失时，由服务器通过 HTTP 401 通知客户端刷新。
class TokenResponse {
  const TokenResponse(this.token, {this.refreshToken, this.expiresAt});

  factory TokenResponse.fromJson(
    Map<String, dynamic> json, {
    String tokenKey = 'token',
  }) {
    final token = json[tokenKey];
    if (token is! String || token.isEmpty) {
      throw FormatException('响应缺少 $tokenKey');
    }
    final seconds = json['expires_in'];
    return TokenResponse(
      token,
      refreshToken: json['refresh_token'] as String?,
      expiresAt: seconds is num
          ? DateTime.now().toUtc().add(Duration(seconds: seconds.toInt()))
          : DateTime.tryParse(json['token_expires_at'] as String? ?? ''),
    );
  }

  final String token;
  final String? refreshToken;
  final DateTime? expiresAt;

  bool get isExpired =>
      expiresAt != null && !expiresAt!.isAfter(DateTime.now());

  /// The [TokenResponse.fromJson] form, for handing a sign-in to another device.
  Map<String, dynamic> toJson() => {
    'token': token,
    'refresh_token': ?refreshToken,
    'token_expires_at': ?expiresAt?.toUtc().toIso8601String(),
  };
}
