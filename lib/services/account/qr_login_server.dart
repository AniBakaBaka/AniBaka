import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:baka/core/network_service.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/token_response.dart';

/// 每个二维码只接收一次登录，刷新二维码会关闭旧监听。
class QrLoginServer {
  QrLoginServer({Future<InternetAddress?> Function()? findAddress})
    : _findAddress =
          findAddress ?? (() => NetworkService.findLanIpv4(privateOnly: true));

  final Future<InternetAddress?> Function() _findAddress;
  final _received = Completer<({TokenResponse credentials, AppUser user})?>();
  HttpServer? _server;

  late final Future<Uri?> address = _listen();
  Future<({TokenResponse credentials, AppUser user})?> get loginResult =>
      _received.future;

  static Uri? parseAddress(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'http' ||
        !uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.path != '/auth' ||
        (uri.queryParameters['session'] ?? '').isEmpty) {
      return null;
    }
    final ip = InternetAddress.tryParse(uri.host);
    return ip != null && NetworkService.isLanIpv4(ip) ? uri : null;
  }

  Future<Uri?> _listen() async {
    final ip = await _findAddress();
    if (_received.isCompleted) return null;
    if (ip == null) throw StateError('无法获取局域网 IP，请检查网络');
    final server = await HttpServer.bind(ip, 0);
    if (_received.isCompleted) {
      await server.close(force: true);
      return null;
    }
    _server = server;
    final random = Random.secure();
    final session = base64UrlEncode(
      List.generate(18, (_) => random.nextInt(256)),
    );
    server.listen((request) => _handle(request, session));
    return Uri(
      scheme: 'http',
      host: ip.address,
      port: server.port,
      path: '/auth',
      queryParameters: {'session': session},
    );
  }

  Future<void> _handle(HttpRequest request, String session) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    if (request.method == 'GET' && request.uri.path == '/ping') {
      response.write('{"status":"ok"}');
    } else if (request.method != 'POST' || request.uri.path != '/auth') {
      response.statusCode = HttpStatus.notFound;
    } else if (request.uri.queryParameters['session'] != session) {
      response.statusCode = HttpStatus.forbidden;
    } else {
      try {
        final data =
            await utf8.decoder.bind(request).transform(json.decoder).single
                as Map<String, dynamic>;
        final credentials = TokenResponse.fromJson(data);
        final user = AppUser.fromJson(data['user'] as Map<String, dynamic>);
        if (!user.isLoggedIn) throw const FormatException('缺少用户身份');
        if (_received.isCompleted) {
          response.statusCode = HttpStatus.conflict;
        } else {
          response.write('{"msg":"ok"}');
          _received.complete(
            response.close().then(
              (_) => (credentials: credentials, user: user),
            ),
          );
          return;
        }
      } on FormatException {
        response.statusCode = HttpStatus.badRequest;
      } on TypeError {
        response.statusCode = HttpStatus.badRequest;
      } on IOException {
        return;
      }
    }
    await response.close();
  }

  Future<void> stop() async {
    if (!_received.isCompleted) _received.complete(null);
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }
}
