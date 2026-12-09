import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/network_service.dart';
import 'package:flutter/foundation.dart';

/// Serves one log archive on the LAN at an unguessable path, so a phone can
/// download a TV's logs by scanning a QR code.
class LogShareServer {
  HttpServer? _server;
  final downloads = ValueNotifier<int>(0);

  bool _closed = false;
  late final Future<({String url, LogArchive archive})?> ready = _start()
      .onError((Object error, StackTrace stack) {
        Log.e('LogShare', 'TV log export failed', error, stack);
        Error.throwWithStackTrace(error, stack);
      });

  Future<({String url, LogArchive archive})?> _start() async {
    if (_closed) return null;
    final archive = await Log.createArchive();
    if (_closed) return null;
    final address = await NetworkService.findLanIpv4();
    if (_closed) return null;
    if (address == null) throw StateError('未找到可用的局域网地址，请检查电视网络连接');
    final random = Random.secure();
    final token = base64UrlEncode([
      for (var i = 0; i < 18; i++) random.nextInt(256),
    ]);
    final path = '/logs/$token/${Uri.encodeComponent(archive.fileName)}';
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      return null;
    }
    _server = server;
    server.listen((request) => _serve(request, path, archive));
    Log.i('LogShare', 'Serving ${archive.fileName} on ${address.address}');
    return (
      url: 'http://${address.address}:${server.port}$path',
      archive: archive,
    );
  }

  Future<void> _serve(
    HttpRequest request,
    String path,
    LogArchive archive,
  ) async {
    final response = request.response;
    try {
      try {
        if (request.method != 'GET' || request.uri.path != path) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        response.headers
          ..contentType = ContentType('application', 'zip')
          ..set(
            'content-disposition',
            'attachment; filename="${archive.fileName}"',
          )
          ..set(HttpHeaders.cacheControlHeader, 'no-store')
          ..contentLength = archive.sizeBytes;
        await response.addStream(archive.file.openRead());
      } finally {
        await response.close();
      }
      if (!_closed) downloads.value++;
    } catch (error) {
      if (!_closed) Log.w('LogShare', 'Download failed', error);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    downloads.dispose();
    await _server?.close(force: true);
  }
}
