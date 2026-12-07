import 'package:baka/core/app_logger.dart';
import 'dart:io';

import 'package:baka/services/torrent/piece_manager.dart';

/// Loopback HTTP endpoint for a single selected file.
class TorrentStreamServer {
  TorrentStreamServer._(this._server);

  static final _rangeRegex = RegExp(
    r'^bytes=(\d*)-(\d*)$',
    caseSensitive: false,
  );
  final HttpServer _server;

  String get streamUrl => 'http://127.0.0.1:${_server.port}/stream.video';

  static Future<TorrentStreamServer> bind(PieceManager pieces) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(
      (request) => _handleRequest(request, pieces),
      onError: (Object e) => Log.w('StreamServer', '请求处理失败', e),
    );
    return TorrentStreamServer._(server);
  }

  Future<void> stop() => _server.close(force: true);

  static Future<void> _handleRequest(
    HttpRequest request,
    PieceManager pm,
  ) async {
    final response = request.response;
    final fileSize = pm.targetFile.length;
    final range = _parseRange(
      request.method == 'GET' ? request.headers.value('range') : null,
      fileSize,
    );
    if (range == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set('Content-Range', 'bytes */$fileSize');
      response.contentLength = 0;
      await response.close();
      return;
    }
    final (rangeStart, rangeEnd, isRange) = range;
    final contentLength = rangeEnd - rangeStart + 1;

    response.headers
      ..set(
        'Content-Type',
        pm.targetFile.mimeType ?? 'application/octet-stream',
      )
      ..set('Accept-Ranges', 'bytes')
      ..contentLength = contentLength;

    if (isRange) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        'Content-Range',
        'bytes $rangeStart-$rangeEnd/$fileSize',
      );
    }

    try {
      if (request.method != 'HEAD') {
        // addStream propagates socket backpressure to the piece reader.
        await response.addStream(pm.readFile(rangeStart, rangeEnd + 1));
      }
    } catch (_) {
      // 客户端断开等正常错误
    } finally {
      await response.close().catchError((_) {});
    }
  }

  /// Unsupported/malformed ranges are ignored; null means unsatisfiable.
  static (int start, int end, bool isRange)? _parseRange(
    String? header,
    int fileSize,
  ) {
    if (header == null) return (0, fileSize - 1, false);
    final m = _rangeRegex.firstMatch(header.trim());
    if (m == null) return (0, fileSize - 1, false);

    final rawStart = m.group(1)!;
    final rawEnd = m.group(2)!;
    if (rawStart.isEmpty && rawEnd.isEmpty) return (0, fileSize - 1, false);
    if (fileSize == 0) return null;

    // Only non-negative decimals match. Overflow can be saturated at fileSize:
    // starts are unsatisfiable, while ends and suffix lengths cover the tail.
    final end = int.tryParse(rawEnd) ?? fileSize;
    if (rawStart.isEmpty) {
      if (end == 0) return null;
      return ((fileSize - end).clamp(0, fileSize), fileSize - 1, true);
    }
    final start = int.tryParse(rawStart) ?? fileSize;
    if (start >= fileSize || end < start) return null;
    return (start, end.clamp(start, fileSize - 1), true);
  }
}
