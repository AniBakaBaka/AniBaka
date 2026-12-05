import 'dart:async';
import 'dart:io';

import 'package:baka/api/api_config.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/token_response.dart';
import 'package:http/http.dart' as http;

typedef AccountActionResult = ({bool success, String message});

enum ProfileField { name, qq, sign }

class LoginService {
  LoginService([ApiTransport? client]) : client = client ?? apiTransport;

  static final qqPattern = AppUser.qqPattern;
  static final emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
  static final codePattern = RegExp(r'^\d{6}$');

  final ApiTransport client;
  AccountSession get session => client.session;

  static String normalizeRecoveryAddress(String value) {
    final address = value.trim().toLowerCase();
    return qqPattern.hasMatch(address) ? '$address@qq.com' : address;
  }

  static bool isValidEmail(String value) => emailPattern.hasMatch(value.trim());

  static bool isValidRecoveryAddress(String value) =>
      emailPattern.hasMatch(normalizeRecoveryAddress(value));

  static bool isValidCode(String value) => codePattern.hasMatch(value.trim());

  static String? validatePassword(
    String? value, {
    String label = '密码',
    bool requireLength = true,
  }) {
    if (value == null || value.isEmpty) return '请填写$label';
    if (requireLength && value.runes.length < 8) return '密码至少需要 8 位';
    return null;
  }

  Future<AccountActionResult> performLogin({
    required String name,
    required String pwd,
  }) => _accountAction(
    '/user/login',
    {'name': name.trim(), 'pwd': pwd, 'platform': 'app'},
    '登录',
    onSuccess: (res) => session.login(
      TokenResponse.fromJson(res),
      AppUser.fromJson(res['user'] as Map<String, dynamic>),
    ),
    successMessage: '登录成功',
  );

  Future<AccountActionResult> performRegister({
    required String name,
    required String pwd,
    String qq = '',
  }) => _accountAction('/user/register', {
    'name': name.trim(),
    'pwd': pwd,
    'qq': qq.trim(),
  }, '注册');

  Future<AccountActionResult> updateUser(
    ProfileField field,
    String value, {
    String currentPassword = '',
  }) async {
    final current = session.user.value;
    if (!current.isLoggedIn) return (success: false, message: '请先登录');
    return _accountAction(
      '/user/register',
      {
        'id': current.id,
        'name': current.name,
        'qq': current.qq,
        'sign': current.sign,
        field.name: value,
        'level': current.level,
        if (currentPassword.isNotEmpty) 'current_password': currentPassword,
      },
      '更新',
      onSuccess: _saveProfile,
    );
  }

  Future<AccountActionResult> sendEmailCode({
    required String email,
    required String purpose,
    String currentPassword = '',
  }) => _accountAction('/user/email/code', {
    'email': purpose == 'reset_password'
        ? normalizeRecoveryAddress(email)
        : email.trim(),
    'purpose': purpose,
    if (purpose == 'bind_email') 'current_password': currentPassword,
  }, '发送验证码');

  Future<AccountActionResult> resetPassword({
    required String email,
    required String code,
    required String password,
  }) => _accountAction('/user/password/reset', {
    'email': normalizeRecoveryAddress(email),
    'code': code.trim(),
    'new_password': password,
  }, '重置密码');

  Future<AccountActionResult> sendPasswordChangeCode() {
    final account = session.user.value;
    if (!account.isLoggedIn || account.recoveryEmail.isEmpty) {
      return Future.value((success: false, message: '请先绑定找回邮箱'));
    }
    return sendEmailCode(
      email: account.recoveryEmail,
      purpose: 'reset_password',
    );
  }

  Future<AccountActionResult> changePassword({
    required String code,
    required String password,
  }) async {
    final account = session.user.value;
    if (!account.isLoggedIn || account.recoveryEmail.isEmpty) {
      return (success: false, message: '请先绑定找回邮箱');
    }
    if (!isValidCode(code)) {
      return (success: false, message: '请输入 6 位验证码');
    }
    if (password.runes.length < 8) {
      return (success: false, message: '密码至少需要 8 位');
    }
    final revision = session.generation;
    final result = await resetPassword(
      email: account.recoveryEmail,
      code: code,
      password: password,
    );
    if (result.success && revision == session.generation) {
      await session.logout();
    }
    return result;
  }

  Future<AccountActionResult> bindEmail({
    required String email,
    required String code,
    required String currentPassword,
  }) => _accountAction(
    '/user/email/bind',
    {
      'email': email.trim(),
      'code': code.trim(),
      'current_password': currentPassword,
    },
    '绑定邮箱',
    onSuccess: _saveProfile,
    successMessage: '邮箱已验证并绑定',
  );

  Future<void> _saveProfile(Map<String, dynamic> response) => session.saveUser(
    AppUser.fromJson(response['data'] as Map<String, dynamic>),
  );

  Future<AccountActionResult> _accountAction(
    String path,
    Map<String, dynamic> body,
    String action, {
    Future<void> Function(Map<String, dynamic> result)? onSuccess,
    String? successMessage,
  }) async {
    final revision = session.generation;
    try {
      final result = await client.postJson<Map<String, dynamic>>(
        '${ApiConfig.host}$path',
        body,
        notifyOnError: false,
      );
      ApiTransport.accepted(result);
      if (revision != session.generation) {
        return (success: false, message: '账号已变更');
      }
      await onSuccess?.call(result);
      return (
        success: true,
        message:
            successMessage ??
            (result['msg'] ?? result['message']) as String? ??
            '$action成功',
      );
    } catch (error) {
      return (success: false, message: _failureMessage(error, action));
    }
  }

  static String _failureMessage(Object error, String action) {
    if (error is ApiException) {
      if (error.serverMessage case final message?) return message;
      final status = error.statusCode;
      if (status == null) return error.message;
      if (status == 429) return '请求过于频繁，请稍后重试';
      if (status >= 500) return '服务器暂时不可用（HTTP $status），请稍后重试';
      return '$action失败（HTTP $status），请稍后重试';
    }
    if (error is TimeoutException) return '$action请求超时，请稍后重试';
    if (error is SocketException || error is http.ClientException) {
      return '无法连接服务器，请检查网络或切换 APP 线路';
    }
    if (error is HandshakeException) return '无法建立安全连接，请检查网络或切换 APP 线路';
    if (error is FormatException || error is TypeError) {
      return '服务器响应异常，请稍后重试';
    }
    return '$action失败，请稍后重试';
  }
}
