import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/hls/hls_ts_prefix.dart';
import 'package:baka/source/runtime/source_operation.dart';

typedef HlsTargetFetch =
    Future<Response<ResponseBody>> Function(
      Uri uri,
      String method,
      Map<String, String> headers,
    );

class _ProxyEntry {
  _ProxyEntry(this.manifest, this.targets, this.headers);

  final String? manifest;
  final List<({Uri uri, bool strip})> targets;
  final Map<String, String> headers;
  DateTime lastUsed = DateTime.now();
}

/// Loopback server for a materialized VOD manifest or a ranged media file.
/// Requests use [HlsTargetFetch], keeping the rule's headers and network policy.
class HlsProxy {
  HlsProxy._(this._server, this._fetch) {
    // Requests inherit the proxy scope, not the completed preparation budget.
    _server.listen(
      (request) => unawaited(
        _operation.run(() => _serve(request)).catchError((Object _) {}),
      ),
    );
  }

  static const _forwardedRequestHeaders = [
    HttpHeaders.rangeHeader,
    HttpHeaders.ifRangeHeader,
    HttpHeaders.ifModifiedSinceHeader,
    HttpHeaders.ifNoneMatchHeader,
  ];

  static const _streamHeaders = [
    HttpHeaders.contentTypeHeader,
    HttpHeaders.cacheControlHeader,
  ];
  static const _forwardedResponseHeaders = [
    ..._streamHeaders,
    HttpHeaders.contentLengthHeader,
    HttpHeaders.contentRangeHeader,
    HttpHeaders.acceptRangesHeader,
    HttpHeaders.etagHeader,
    HttpHeaders.lastModifiedHeader,
  ];

  final HttpServer _server;
  final _random = Random.secure();
  final _entries = <String, _ProxyEntry>{};
  _ProxyEntry? _playing;
  final HlsTargetFetch _fetch;
  final SourceOperation _operation = SourceOperation();
  Future<void>? _closing;

  /// URL of a single resource published by [start] or [startMedia].
  String get url {
    final entry = _entries.entries.single;
    return _urlFor(entry.key, entry.value);
  }

  static Future<HlsProxy> bind(HlsTargetFetch fetch) async =>
      HlsProxy._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), fetch);

  String _register(_ProxyEntry entry) {
    // Prefetched URLs can be handed to the player for ten minutes. Keep them
    // longer, and retain a paused player and downloads still reading segments.
    final cutoff = DateTime.now().subtract(const Duration(minutes: 20));
    _entries.removeWhere(
      (_, old) => old != _playing && old.lastUsed.isBefore(cutoff),
    );
    final key = List.generate(
      4,
      (_) => _random.nextInt(1 << 30).toRadixString(36),
    ).join('-');
    _entries[key] = entry;
    return _urlFor(key, entry);
  }

  String _urlFor(String key, _ProxyEntry entry) =>
      'http://${_server.address.address}:${_server.port}/$key/'
      '${entry.manifest == null ? 'media/0' : 'manifest.m3u8'}';

  bool retainPlaylist(Uri uri) {
    final path = uri.pathSegments;
    _playing =
        uri.scheme == 'http' &&
            uri.host == _server.address.address &&
            uri.port == _server.port &&
            path.length == 2 &&
            path.last == 'manifest.m3u8'
        ? _entries[path.first]
        : null;
    return _playing != null;
  }

  void releasePlaylist() => _playing = null;

  /// Forward a file without downloading it first; Range and HEAD stay intact.
  static Future<HlsProxy> startMedia(
    Uri uri, {
    required Map<String, String> headers,
    required HlsTargetFetch fetch,
  }) async {
    final proxy = await bind(fetch);
    proxy._register(_ProxyEntry(null, [(uri: uri, strip: false)], headers));
    return proxy;
  }

  static Future<HlsProxy> start(
    HlsPlaylist playlist, {
    required Map<String, String> headers,
    required bool stripTsPrefix,
    required HlsTargetFetch fetch,
    Uint8List? removed,
  }) async {
    final proxy = await bind(fetch);
    try {
      proxy.addPlaylist(
        playlist,
        headers: headers,
        stripTsPrefix: stripTsPrefix,
        removed: removed,
        requireHttpResources: false,
      );
      return proxy;
    } catch (_) {
      await proxy.close();
      rethrow;
    }
  }

  String addPlaylist(
    HlsPlaylist playlist, {
    required Map<String, String> headers,
    required bool stripTsPrefix,
    bool requireHttpResources = true,
    Uint8List? removed,
  }) {
    final ids = <({Uri uri, bool strip}), int>{};
    final text = playlist.render(
      removed: removed,
      requireHttpResources: requireHttpResources,
      rewrite: (uri, wholeSegment) {
        final target = (uri: uri, strip: stripTsPrefix && wholeSegment);
        final id = ids.putIfAbsent(target, () => ids.length);
        return 'media/${id.toRadixString(36)}';
      },
    );
    return _register(
      _ProxyEntry(text, ids.keys.toList(growable: false), headers),
    );
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _operation.cancel();
    try {
      await _server.close(force: true);
    } finally {
      _operation.close();
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.pathSegments;
      final entry = path.isEmpty ? null : _entries[path.first];
      if (entry == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      entry.lastUsed = DateTime.now();
      if (entry.manifest != null &&
          path.length == 2 &&
          path[1] == 'manifest.m3u8') {
        response.headers
          ..contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
            charset: 'utf-8',
          )
          ..set(HttpHeaders.cacheControlHeader, 'no-store');
        response.write(entry.manifest);
        await response.close();
        return;
      }
      final id = path.length == 3 && path[1] == 'media'
          ? int.tryParse(path[2], radix: 36)
          : null;
      if (id == null || id < 0 || id >= entry.targets.length) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final target = entry.targets[id];
      final strip = target.strip;
      final headers = Map<String, String>.of(entry.headers);
      if (strip) {
        // Prefix removal changes byte offsets and validators. A full 200 body
        // is valid for a Range request; keys and init maps keep normal ranges.
        headers.removeWhere(
          (key, _) => _forwardedRequestHeaders.contains(key.toLowerCase()),
        );
      } else {
        for (final name in _forwardedRequestHeaders) {
          final value = request.headers.value(name);
          if (value != null) headers[name] = value;
        }
      }
      final isHead = request.method == 'HEAD';
      final remote = await _fetch(target.uri, isHead ? 'HEAD' : 'GET', headers);
      response.statusCode = remote.statusCode ?? HttpStatus.badGateway;
      final transform = strip && remote.statusCode == HttpStatus.ok;
      for (final name
          in transform ? _streamHeaders : _forwardedResponseHeaders) {
        final values = remote.headers[name];
        if (values == null || values.isEmpty) continue;
        // Cache-Control can repeat. Omit ambiguous single-value headers.
        if (name == HttpHeaders.cacheControlHeader) {
          response.headers.set(name, values);
        } else if (values.length == 1 && values.single.isNotEmpty) {
          response.headers.set(name, values.single);
        }
      }
      final stream = remote.data?.stream;
      if (stream != null) {
        if (isHead) {
          await stream.listen(null, onError: (Object _) {}).cancel();
        } else if (transform) {
          await _addStrippedSegment(response, stream);
        } else {
          await response.addStream(stream);
        }
      }
      await response.close();
    } catch (error) {
      try {
        response.statusCode = HttpStatus.badGateway;
      } catch (_) {}
      try {
        await response.close();
      } catch (_) {}
      Log.w('Hls', 'HLS proxy request failed: $error');
    }
  }

  static Future<void> _addStrippedSegment(
    HttpResponse response,
    Stream<Uint8List> stream,
  ) async {
    final chunks = StreamIterator(
      HlsTsPrefix.strip(
        stream,
        onTransportStream: (_) =>
            response.headers.contentType = ContentType('video', 'mp2t'),
      ),
    );
    try {
      // addStream freezes response headers, so inspect the prefix first.
      if (!await chunks.moveNext()) return;
      Stream<Uint8List> remaining() async* {
        yield chunks.current;
        while (await chunks.moveNext()) {
          yield chunks.current;
        }
      }

      await response.addStream(remaining());
    } finally {
      await chunks.cancel();
    }
  }
}
