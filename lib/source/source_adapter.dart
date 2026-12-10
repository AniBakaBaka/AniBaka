import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:async/async.dart' show AsyncCache;
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:http_parser/http_parser.dart' show CaseInsensitiveMap;
import 'package:synchronized/synchronized.dart';

import 'package:baka/api/bgm.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/network_service.dart';
import 'package:baka/playback/domain/playback_request.dart' show PlaybackMedia;
import 'package:baka/playback/data/playback_settings.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/hls/hls_ad_filter.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/hls/hls_proxy.dart';
import 'package:baka/source/hls/mpeg_ts.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/scheduler_interceptor.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/source/webview_adapter.dart';

export 'package:baka/playback/domain/playback_request.dart' show PlaybackMedia;

const PlaybackMedia _noMedia = (url: '', httpHeaders: <String, String>{});

/// Runs one anx-rule/2 source: its HTTP session, the pipeline I/O boundary,
/// media validation and player-side preparation (HLS proxy, keep-alive).
class SourceAdapter implements PipelineHost {
  SourceAdapter(SourceRule rule) : rule = rule.expandRecipes();

  static const PipelineInterpreter _interpreter = PipelineInterpreter();
  static const Map<String, String> _defaultMediaHeaders = {
    'User-Agent': WebViewAdapter.desktopUserAgent,
    'Accept': '*/*',
  };
  static const _playExtra = {
    SchedulerInterceptor.priorityKey: RequestPriority.play,
  };
  static const _playNoRetry = {
    ..._playExtra,
    RetryInterceptor.skipRetryKey: true,
  };
  static const _reachTtl = Duration(minutes: 3);
  static const _rejectTtl = Duration(minutes: 8);

  final SourceRule rule;
  String get name => rule.name;
  String get baseUrl => rule.baseUrl;
  late final _play = _readPlayOptions();
  late final _cacheable =
      !_play.flags.contains('cookieSession') &&
      !_play.operations.contains('setMediaHeaders') &&
      !_play.operations.contains('hlsManifest');
  late final _materializesHls =
      _play.decoder != null ||
      const {
        'materializeHls',
        'proxyMedia',
        'stripHlsTsPrefix',
      }.any(_play.flags.contains);

  // Inspect all branches in declaration order, including ones not selected at runtime.
  ({
    Set<String> flags,
    Set<String> operations,
    PipelineStep? keepAlive,
    Map<String, dynamic>? decoder,
  })
  _readPlayOptions() {
    final flags = <String>{};
    final operations = <String>{};
    PipelineStep? keepAlive;
    Map<String, dynamic>? decoder;
    final pending = rule.play.reversed.toList();
    while (pending.isNotEmpty) {
      final step = pending.removeLast();
      operations.add(step.op);
      flags.addAll(step.params.keys.where(step.flag));
      if (step.flag('playbackKeepAlive')) keepAlive ??= step;
      if (step.params['hlsManifestDecode'] case final Map config) {
        decoder ??= config.cast<String, dynamic>();
      }
      for (final branch in step.branches.reversed) {
        pending.addAll(branch.reversed);
      }
    }
    return (
      flags: flags,
      operations: operations,
      keepAlive: keepAlive,
      decoder: decoder,
    );
  }

  /// Rule headers without blank values; a blank value only suppresses a default.
  late final Map<String, String> _ruleMediaHeaders = _nonBlank(rule.headers);

  final SourceOperation _lifetime = SourceOperation();
  final CookieJar _cookieJar = CookieJar();
  late final _cookieManager = CookieManager(_cookieJar);
  int _activeOperations = 0;
  bool get hasActiveOperations => _activeOperations > 0;
  VoidCallback? onIdle;
  final _clients = <bool, Dio>{};

  final _urls = RequestCache<String, String>(
    limit: 128,
    ttl: const Duration(minutes: 10),
  );
  final _reach = RequestCache<String, bool>(limit: 128);
  final _pendingUrls = <String, SourceOperation>{};
  final _pendingLines =
      <
        String,
        ({
          SourceOperation scope,
          Future<PlaybackMedia> media,
          Set<Object> callers,
        })
      >{};
  int _mediaRevision = 0;

  late final _playLock = Lock();
  SourceOperation? _keepAlive;
  SourceOperation? _hlsPreparation;
  HlsProxy? _hlsProxy;
  HlsProxy? _responsePlaylists;
  late final _bindingPlaylists = AsyncCache<HlsProxy>.ephemeral();

  /// Signed media sources opt out when their token and playback requests must
  /// use the same direct network exit.
  bool get useSystemProxy => !rule.directConnection;

  @override
  bool get allowWebview => rule.useWebview;

  late final String? _userAgent = rule.nativeWebviewUserAgent
      ? null
      : _ruleMediaHeaders['User-Agent']?.trim() ??
            WebViewAdapter.desktopUserAgent;

  Dio get dio => _sessionClient(useSystemProxy);

  Dio _sessionClient(bool viaProxy) => _clients.putIfAbsent(viaProxy, () {
    _lifetime.throwIfCancelled();
    final client = _scheduledClient(viaProxy);
    client.options
      ..headers.addAll({
        'User-Agent': WebViewAdapter.desktopUserAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        'Connection': 'keep-alive',
        ...rule.headers,
      })
      ..receiveTimeout = const Duration(seconds: 30)
      ..validateStatus = (status) => status != null && status < 600;
    client.interceptors.addAll([RetryInterceptor(client), _cookieManager]);
    return client;
  });

  // Probes and redirects share cookie-less clients with the player's headers.
  static final _bareDio = _scheduledClient(true);
  static final _bareDirectDio = _scheduledClient(false);
  Dio get _probeClient => useSystemProxy ? _bareDio : _bareDirectDio;

  static Dio _scheduledClient(bool viaProxy) =>
      Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            validateStatus: (_) => true,
          ),
        )
        ..httpClientAdapter = NetworkService.createDioAdapter(
          useSystemProxy: viaProxy,
        )
        ..interceptors.add(SchedulerInterceptor());

  /// A configured proxy's exit may be refused by the CDN (e.g. region-blocked)
  /// while the media is reachable directly, so proxied media requests get one
  /// direct retry. [bare] requests use the shared cookie-less client.
  Future<Response<T>> _mediaRequest<T>(
    Uri uri,
    String method,
    Map<String, String> headers, {
    ResponseType responseType = ResponseType.stream,
    CancelToken? cancelToken,
    bool bare = false,
    ValidateStatus? validateStatus,
    Map<String, dynamic> extra = _playExtra,
  }) async {
    final options = Options(
      method: method,
      headers: headers,
      responseType: responseType,
      validateStatus: validateStatus ?? (_) => true,
      extra: extra,
    );
    Future<Response<T>> send(Dio client) =>
        client.requestUri<T>(uri, options: options, cancelToken: cancelToken);
    final client = bare ? _probeClient : dio;
    if (!useSystemProxy || NetworkService.findProxy(uri) == 'DIRECT') {
      return send(client);
    }
    try {
      final response = await send(client);
      if ((response.statusCode ?? 0) < 400) return response;
      // Drop the refused body before retrying so its slot is released.
      if (response.data case final ResponseBody body) {
        await body.stream.listen(null, onError: (Object _) {}).cancel();
      }
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
    }
    return send(bare ? _bareDirectDio : _sessionClient(false));
  }

  /// Bounds a request; cancelling its token also aborts the response stream.
  static Future<T> _bounded<T>(
    Duration timeout,
    Future<T> Function(CancelToken cancel) request,
  ) async {
    final cancel = CancelToken();
    try {
      return await request(cancel).timeout(timeout);
    } finally {
      cancel.cancel();
    }
  }

  /// Scopes work to this adapter: disposing it cancels the work, and the
  /// repository keeps an adapter alive while work is active.
  Future<T> runOperation<T>(Future<T> Function() action) async {
    _lifetime.throwIfCancelled();
    _activeOperations++;
    try {
      return await _lifetime.runChild(action);
    } finally {
      if (--_activeOperations == 0) onIdle?.call();
    }
  }

  void dispose() {
    if (_lifetime.isCancelled) return;
    stopPlaybackKeepAlive();
    unawaited(_responsePlaylists?.close());
    onIdle = null;
    _lifetime.cancel();
    _urls.clear();
    _reach.clear();
    _pendingUrls.clear();
    _pendingLines.clear();
    for (final client in _clients.values) {
      client.close(force: true);
    }
    _clients.clear();
  }

  Future<List<Series>> search(String query, {bool enhanceWithBgm = true}) =>
      runOperation(() async {
        final series = await _interpreter.runSearch(rule, this, query);
        if (!enhanceWithBgm) return series;
        await runConcurrent(series.length, 5, (index) async {
          final item = series[index];
          try {
            final subject = await resolveBgmSubject(title: item.name);
            SourceOperation.check();
            item.image = subject?.imageUrl ?? item.image;
            item.description = subject?.summary ?? item.description ?? '暂无简介';
            item.bgmId = subject?.subjectId ?? item.bgmId;
            item.score = subject?.score ?? item.score;
          } catch (_) {
            SourceOperation.check();
          }
        });
        return series;
      });

  Future<PlaybackCatalog> getPlaybackCatalog(String seriesId) => runOperation(
    () async => PlaybackCatalog.fromSources(
      await _interpreter.runDetail(rule, this, seriesId),
    ),
  );

  /// Runs the play pipeline for [episodeId]. Rules without per-request media
  /// headers or cookies cache the URL; a probe drops server-rejected links.
  Future<PlaybackMedia> resolvePlaybackMedia(
    String episodeId, {
    bool forceRefresh = false,
    bool skipValidation = false,
  }) => runOperation(() async {
    final pending = SourceOperation.current!;
    if (forceRefresh) invalidatePlaybackMedia(episodeId);
    final revision = _mediaRevision;
    final cached = _cacheable ? _urls.peek(episodeId) : null;
    if (_cacheable && cached == null) _pendingUrls[episodeId] = pending;
    try {
      final media = cached == null
          ? await _playEpisode(episodeId)
          : (url: cached, httpHeaders: _mediaHeaders(cached));
      if (media.url.isEmpty) return _noMedia;
      if (forceRefresh && revision == _mediaRevision) _reach.remove(media.url);
      if (!skipValidation && !await _reachable(media.url, media.httpHeaders)) {
        if (revision == _mediaRevision &&
            cached != null &&
            _urls.peek(episodeId) == cached) {
          _urls.remove(episodeId);
        }
        Log.w('Source', '$name: 媒体被服务器拒绝，丢弃: ${media.url}');
        return _noMedia;
      }
      if (identical(_pendingUrls[episodeId], pending)) {
        _urls.put(episodeId, media.url);
      }
      return media;
    } finally {
      if (identical(_pendingUrls[episodeId], pending)) {
        _pendingUrls.remove(episodeId);
      }
    }
  });

  void invalidatePlaybackMedia(String episodeId) {
    _mediaRevision++;
    _pendingLines.remove(episodeId);
    _pendingUrls.remove(episodeId);
    if (_urls.peek(episodeId) case final url?) _reach.remove(url);
    _urls.remove(episodeId);
  }

  /// Playback and switcher probes can request the same signed media. Only the
  /// last caller leaving an in-flight request cancels its transport.
  Future<PlaybackMedia> resolveLineMedia(String token) async {
    final caller = SourceOperation.current;
    caller?.throwIfCancelled();
    final kind = MediaTokenKind.classify(token);
    if (kind == MediaTokenKind.empty) return _noMedia;
    if (kind == MediaTokenKind.torrent) {
      return (url: token, httpHeaders: const <String, String>{});
    }

    final line = _pendingLines.putIfAbsent(token, () {
      final scope = SourceOperation(parent: _lifetime);
      final media = scope.run(
        () => kind == MediaTokenKind.directMedia && _cacheable
            ? resolveDirectMedia(token)
            : resolvePlaybackMedia(token),
      );
      return (scope: scope, media: media, callers: <Object>{});
    });
    final ticket = Object();
    line.callers.add(ticket);
    void release() {
      if (!line.callers.remove(ticket) || line.callers.isNotEmpty) return;
      if (identical(_pendingLines[token]?.scope, line.scope)) {
        _pendingLines.remove(token);
      }
      line.scope.cancel();
    }

    final detach = caller?.onCancel(release);
    try {
      return await (caller?.wait(line.media) ?? line.media);
    } finally {
      detach?.call();
      release();
    }
  }

  /// A direct media link with the rule's media headers; no media when the
  /// server rejects it (自动匹配认领前必须通过).
  Future<PlaybackMedia> resolveDirectMedia(String url) =>
      runOperation(() async {
        final headers = _mediaHeaders(url);
        return await _reachable(url, headers)
            ? (url: url, httpHeaders: headers)
            : _noMedia;
      });

  static Map<String, String> _nonBlank(Map<String, String> declared) {
    final headers = CaseInsensitiveMap<String>.from(declared);
    if (headers.values.every((value) => value.trim().isEmpty)) {
      for (final entry in _defaultMediaHeaders.entries) {
        headers.putIfAbsent(entry.key, () => entry.value);
      }
    }
    return headers..removeWhere((_, value) => value.trim().isEmpty);
  }

  /// The player's headers for [url]: the play result's (else the rule's)
  /// non-blank headers. Signed CDN links reject the site's Referer.
  Map<String, String> _mediaHeaders(
    String url, [
    Map<String, String> declared = const {},
  ]) {
    final headers = declared.isEmpty ? _ruleMediaHeaders : _nonBlank(declared);
    if (headers.containsKey('Referer') &&
        VideoUrlExtractor.isSignedCdnUrl(url)) {
      return CaseInsensitiveMap<String>.from(headers)..remove('Referer');
    }
    return headers;
  }

  /// Resolve the URL and its headers against the same rule session.
  Future<PlaybackMedia> _resolveEpisode(String episodeId) async {
    try {
      final media = await _interpreter.runPlayMedia(rule, this, episodeId);
      SourceOperation.check();
      final playlist = media.playlist;
      final origin = playlist?.uri.toString() ?? media.url;
      if (origin.isEmpty) {
        Log.w('Source', '$name: 播放管线未得到媒体地址: $episodeId');
        return _noMedia;
      }
      final headers = _mediaHeaders(origin, media.mediaHeaders);
      if (playlist != null) {
        // Segment requests use the adapter's cookie jar for each target host.
        final proxy =
            _responsePlaylists ??
            await _bindingPlaylists.fetch(_bindResponsePlaylists);
        SourceOperation.check();
        final url = proxy.addPlaylist(
          playlist,
          headers: headers,
          stripTsPrefix: _play.flags.contains('stripHlsTsPrefix'),
        );
        return (url: url, httpHeaders: const <String, String>{});
      }
      final resolved = (url: media.url, httpHeaders: headers);
      if (media.cookieNames.isEmpty && media.cookiePrefixes.isEmpty) {
        return resolved;
      }
      final selected = CookieManager.getCookies([
        for (final cookie in await _cookieJar.loadForRequest(Uri.parse(origin)))
          if (cookie.value.isNotEmpty &&
              (media.cookieNames.contains(cookie.name) ||
                  media.cookiePrefixes.any(
                    (prefix) =>
                        prefix.isNotEmpty && cookie.name.startsWith(prefix),
                  )))
            cookie,
      ]);
      if (selected.isEmpty) return resolved;
      final withCookies = CaseInsensitiveMap<String>.from(headers)
        ..update(
          'Cookie',
          (value) => '${value.trim()}; $selected',
          ifAbsent: () => selected,
        );
      return (url: media.url, httpHeaders: withCookies);
    } catch (error) {
      SourceOperation.check();
      Log.w('Source', '$name: 播放管线失败', error);
      return _noMedia;
    }
  }

  Future<HlsProxy> _bindResponsePlaylists() async {
    final proxy = await HlsProxy.bind(_mediaRequest<ResponseBody>);
    if (_lifetime.isCancelled) {
      await proxy.close();
      throw const RequestCancelledException();
    }
    return _responsePlaylists = proxy;
  }

  /// Play pages that issue a single-use credential must resolve one at a time.
  Future<PlaybackMedia> _playEpisode(String episodeId) {
    if (!_play.flags.contains('cookieSession')) {
      return _resolveEpisode(episodeId);
    }
    final queued = _playLock.synchronized(() {
      SourceOperation.check();
      return _resolveEpisode(episodeId);
    });
    return SourceOperation.current!.wait(queued);
  }

  /// Whether the media may play; only a definite server rejection says no.
  Future<bool> _reachable(String url, Map<String, String> headers) async {
    if (isTorrentLink(url)) return true;
    final withCookies = _play.flags.contains('validateWithCookies');
    if (!withCookies) {
      if (VideoUrlExtractor.classify(url) == VideoUrlKind.nonMedia) {
        return false;
      }
      if (VideoUrlExtractor.isSignedCdnUrl(url)) return true;
    }
    final cacheVerdict = _cacheable && !withCookies;
    final revision = _mediaRevision;
    if (cacheVerdict) {
      final cached = _reach.peek(url);
      if (cached != null) return cached;
    }
    final temporary = VideoUrlExtractor.isOnDemandMediaPath(url);
    final reachable = await _probe(url, headers, temporary: temporary);
    SourceOperation.check();
    // Only definite verdicts are cached. Temporary media may appear shortly
    // after a rejection, so its rejection is never remembered.
    if (cacheVerdict &&
        revision == _mediaRevision &&
        reachable != null &&
        (reachable || !temporary)) {
      _reach.put(url, reachable, ttl: reachable ? _reachTtl : _rejectTtl);
    }
    return reachable ?? true;
  }

  static final RegExp _nonMediaContentType = RegExp(
    r'^\s*(?:text/html|application/xhtml|text/xml|application/xml|'
    r'application/json|image/)',
    caseSensitive: false,
  );

  static bool _isOk(int? status) =>
      status == HttpStatus.ok || status == HttpStatus.partialContent;

  /// A ranged GET with the player's headers. Null means the status and prefix
  /// could not establish whether the URL is playable.
  Future<bool?> _probe(
    String url,
    Map<String, String> headers, {
    required bool temporary,
  }) async {
    const prefixBytes = 64;
    final timeout = Duration(
      milliseconds: rule.mediaValidationTimeoutMs > 0
          ? rule.mediaValidationTimeoutMs
          : 2000,
    );
    try {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.host.isEmpty ||
          !(uri.isScheme('http') || uri.isScheme('https'))) {
        return false;
      }
      return await _bounded(timeout, (cancel) async {
        final probeHeaders = CaseInsensitiveMap<String>.from(headers)
          ..[HttpHeaders.rangeHeader] = 'bytes=0-${prefixBytes - 1}';
        if (_play.flags.contains('validateWithCookies')) {
          final cookies = await _cookieManager.loadCookies(
            RequestOptions(path: url, headers: headers),
          );
          if (cookies.isNotEmpty) {
            probeHeaders[HttpHeaders.cookieHeader] = cookies;
          }
        }
        final response = await _mediaRequest<ResponseBody>(
          uri,
          'GET',
          probeHeaders,
          cancelToken: cancel,
          bare: true,
        );
        final status = response.statusCode;
        final nonMedia = _nonMediaContentType.hasMatch(
          response.headers.value(HttpHeaders.contentTypeHeader) ?? '',
        );
        if (!_isOk(status)) {
          return switch (status) {
            HttpStatus.unavailableForLegalReasons => false,
            HttpStatus.unauthorized ||
            HttpStatus.forbidden when !temporary || nonMedia => false,
            HttpStatus.notFound || HttpStatus.gone when !temporary => false,
            _ => null,
          };
        }
        final head = await _readPrefix(response.data!.stream, prefixBytes);
        if (head.isEmpty) return false;
        final text = utf8.decode(head, allowMalformed: true).trimLeft();
        // RFC 8216: #EXTM3U is the first line of every playlist.
        if (text.startsWith('#EXTM3U')) return true;
        if (text.startsWith('<') ||
            text.startsWith('{') ||
            text.startsWith('[')) {
          return false;
        }
        // Encrypted playlists are opaque; other media is judged by its type.
        return VideoUrlExtractor.isHlsUrl(url) ? null : !nonMedia;
      });
    } catch (_) {
      SourceOperation.check();
      // A timeout or transport failure does not establish a dead URL.
      return null;
    }
  }

  /// Reads up to [limit] bytes, stopping earlier when
  /// [enough] accepts the prefix; leaving the loop cancels the response.
  static Future<Uint8List> _readPrefix(
    Stream<Uint8List> stream,
    int limit, [
    bool Function(Uint8List prefix)? enough,
  ]) async {
    final buffer = Uint8List(limit);
    var length = 0;
    await for (final chunk in stream) {
      final count = math.min(chunk.length, limit - length);
      buffer.setRange(length, length + count, chunk);
      length += count;
      if ((enough?.call(Uint8List.sublistView(buffer, 0, length)) ?? false) ||
          length == buffer.length) {
        break;
      }
    }
    return Uint8List.sublistView(buffer, 0, length);
  }

  /// Starts the rule's authorization refresh while the media is playing.
  Future<void> startPlaybackKeepAlive(String mediaUrl) async {
    stopPlaybackKeepAlive();
    final step = _play.keepAlive;
    final mediaUri = Uri.tryParse(mediaUrl);
    if (step == null || mediaUri == null || !mediaUri.hasScheme) return;

    final variables = <String, String>{
      'mediaUrl': mediaUrl,
      ...mediaUri.queryParameters,
    };
    String render(Object? template) =>
        renderRuleTemplate(template.toString(), (name) => variables[name]);
    if (step.params['variables'] case final Map declared) {
      for (final entry in declared.entries) {
        variables[entry.key.toString()] = render(entry.value);
      }
    }
    final url = Uri.tryParse(render(step.str('url')?.trim() ?? ''));
    if (url == null || !url.hasScheme) {
      Log.w('Source', '${rule.id}: invalid playback keep-alive URL: $url');
      return;
    }
    final headers = <String, String>{
      if (step.params['headers'] case final Map raw)
        for (final entry in raw.entries)
          entry.key.toString(): render(entry.value),
    };
    final expectedBody = step.str('expectedBody')?.trim() ?? '';

    // Cancelling the scope stops the timer and any request in flight.
    final scope = _keepAlive = SourceOperation();
    final refresh = AsyncCache<void>.ephemeral();
    Future<void> send() => refresh.fetch(() async {
      try {
        final response = await scope.run(
          () => dio.getUri<String>(
            url,
            options: Options(
              headers: headers,
              responseType: ResponseType.plain,
              validateStatus: (_) => true,
            ),
          ),
        );
        final status = response.statusCode ?? 0;
        final body = response.data?.trim() ?? '';
        if (status < 200 ||
            status >= 300 ||
            (expectedBody.isNotEmpty && body != expectedBody)) {
          Log.w(
            'Source',
            '${rule.id}: playback keep-alive rejected (HTTP $status, body: $body)',
          );
        }
      } catch (error) {
        if (!scope.isCancelled) {
          Log.w('Source', '${rule.id}: playback keep-alive failed', error);
        }
      }
    });

    await send();
    if (scope.isCancelled) return;
    final timer = Timer.periodic(
      Duration(seconds: (step.intValue('intervalSeconds') ?? 10).clamp(1, 300)),
      (_) => unawaited(send()),
    );
    scope.onCancel(timer.cancel);
  }

  /// Stops the keep-alive and releases the HLS proxy of the previous media.
  void stopPlaybackKeepAlive() {
    _responsePlaylists?.releasePlaylist();
    _keepAlive?.cancel();
    _keepAlive = null;
    _hlsPreparation?.cancel();
    _hlsPreparation = null;
    unawaited(_hlsProxy?.close());
    _hlsProxy = null;
  }

  /// Prepares a stable player-facing URL: follows redirect-only entries and,
  /// when the rule asks for it, serves the HLS manifest through a local proxy.
  /// A newer preparation cancels this one.
  Future<PlaybackMedia> preparePlaybackMedia(
    PlaybackMedia media, {
    bool? filterHlsAds,
    void Function(String message)? onHlsAdFilterStatus,
    void Function(String key)? onTimelinePrepared,
  }) => runOperation(() async {
    _hlsPreparation?.cancel();
    final preparation = _hlsPreparation = SourceOperation.current!;
    try {
      final prepared = _play.flags.contains('resolveMediaRedirects')
          ? await _followRedirects(media)
          : media;
      final uri = Uri.tryParse(prepared.url);
      if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
        return prepared;
      }
      final headers = prepared.httpHeaders;
      if (!VideoUrlExtractor.isHlsUrl(prepared.url)) {
        return _play.flags.contains('proxyMedia')
            ? _installProxy(
                await HlsProxy.startMedia(
                  uri,
                  headers: headers,
                  fetch: _mediaRequest<ResponseBody>,
                ),
              )
            : prepared;
      }

      final filtersAds =
          filterHlsAds ??
          PlaybackSettingsService.getFilterHlsAdsOverride() ??
          _play.flags.contains('filterHlsAds');
      final fromResponse = _responsePlaylists?.retainPlaylist(uri) ?? false;
      if (!filtersAds && (fromResponse || !_materializesHls)) return prepared;

      PlaybackMedia skip(String log, [String? status]) {
        Log.i('Source', '${rule.id}: $log');
        if (filtersAds && status != null) onHlsAdFilterStatus?.call(status);
        return prepared;
      }

      try {
        var playlist = await _fetchPlaylist(uri, headers);
        // Encrypted masters also need a decoded, materialized media variant.
        if (playlist.isMaster) {
          if (!filtersAds && _play.decoder == null) {
            return skip('HLS 主清单不做物化（未开启 filterHlsAds）');
          }
          final variant = playlist.variant;
          if (variant == null) {
            return skip('HLS 主清单无法选定单一变体', 'HLS 去广告未生效：不支持此多码率清单');
          }
          playlist = await _fetchPlaylist(variant.uri, headers);
          Log.i(
            'Source',
            '${rule.id}: HLS 主清单选定变体 ${variant.resolution}@${variant.bandwidth ~/ 1000}kbps',
          );
        }
        if (!playlist.isVod) {
          return skip('直播清单无 #EXT-X-ENDLIST', 'HLS 去广告未生效：仅支持完整点播清单');
        }

        HlsAdFilterOutcome? outcome;
        if (filtersAds) {
          final budget = SourceOperation(
            parent: preparation,
            timeout: const Duration(seconds: 15),
          );
          try {
            outcome = await budget.run(
              () => HlsAdFilter.apply(
                playlist,
                probe: (segment) => _fingerprint(segment, headers),
              ),
            );
          } on RequestCancelledException {
            if (!budget.timedOut) rethrow;
            preparation.throwIfCancelled();
            outcome = const HlsAdFilterOutcome(detail: '分片探测超时，保留完整清单');
          } finally {
            budget.close();
          }
        }
        final proxied = _installProxy(
          await HlsProxy.start(
            playlist,
            headers: headers,
            stripTsPrefix:
                !fromResponse && _play.flags.contains('stripHlsTsPrefix'),
            removed: outcome?.removed,
            fetch: _mediaRequest<ResponseBody>,
          ),
        );
        if (outcome != null) {
          Log.i('Source', '${rule.id}: HLS 去广告 ${outcome.detail}');
          onHlsAdFilterStatus?.call(
            outcome.changed
                ? '已过滤 ${outcome.removedSegments} 个广告分片，'
                      '共 ${outcome.removedSeconds.toStringAsFixed(1)} 秒'
                : 'HLS 去广告：${outcome.detail}',
          );
        }
        onTimelinePrepared?.call(outcome?.timelineKey ?? 'original');
        return proxied;
      } on Exception catch (error) {
        preparation.throwIfCancelled();
        return skip(
          'HLS manifest materialization failed: $error',
          'HLS 去广告未生效：网络或分片处理失败，已保留原视频',
        );
      }
    } finally {
      if (identical(_hlsPreparation, preparation)) _hlsPreparation = null;
    }
  });

  /// A cancelled (superseded or disposed) preparation never installs its proxy.
  PlaybackMedia _installProxy(HlsProxy proxy) {
    if (SourceOperation.current!.isCancelled) {
      unawaited(proxy.close());
      throw const RequestCancelledException();
    }
    unawaited(_hlsProxy?.close());
    _hlsProxy = proxy;
    return (url: proxy.url, httpHeaders: const <String, String>{});
  }

  static const _originHeaders = {
    'authorization',
    'cookie',
    'host',
    'origin',
    'referer',
  };

  /// Follows redirect-only entry points with HEAD before handing them to
  /// libmpv; origin credentials stay on the original authority.
  Future<PlaybackMedia> _followRedirects(PlaybackMedia media) async {
    final origin = Uri.tryParse(media.url);
    if (origin == null ||
        !origin.isScheme('http') && !origin.isScheme('https')) {
      return media;
    }
    late final foreign = {
      for (final entry in media.httpHeaders.entries)
        if (!_originHeaders.contains(entry.key.toLowerCase()))
          entry.key: entry.value,
    };
    var current = origin;
    try {
      for (var hop = 0; hop <= 5; hop++) {
        final target = current;
        final headers = target.origin == origin.origin
            ? media.httpHeaders
            : foreign;
        final response = await _bounded(
          const Duration(seconds: 20),
          (cancel) => _probeClient.headUri<void>(
            target,
            cancelToken: cancel,
            options: Options(headers: headers, followRedirects: false),
          ),
        );
        final status = response.statusCode ?? 0;
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location != null &&
            const {301, 302, 303, 307, 308}.contains(status)) {
          current = target.resolve(location);
          continue;
        }
        if (status >= 200 && status < 400) {
          return (url: '$target', httpHeaders: headers);
        }
        Log.w('Source', '$name: 媒体重定向 HTTP $status: ${target.host}');
        return media;
      }
      Log.w('Source', '$name: 媒体重定向次数过多: ${origin.host}');
    } catch (error) {
      SourceOperation.check();
      Log.w('Source', '$name: 媒体重定向解析失败', error);
    }
    return media;
  }

  /// The manifest may redirect; segments resolve against the final URI.
  Future<HlsPlaylist> _fetchPlaylist(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final decoder = _play.decoder;
    final response = await _mediaRequest<Object>(
      uri,
      'GET',
      headers,
      responseType: decoder == null ? ResponseType.plain : ResponseType.bytes,
      validateStatus: _isOk,
      extra: _playNoRetry,
    );
    final data = response.data!;
    return HlsPlaylist.parse(
      decoder == null
          ? data as String
          : HlsPlaylist.decodeManifest(data as List<int>, decoder),
      response.realUri,
    );
  }

  /// Stops the request as soon as PAT/PMT and SPS identify the video.
  Future<HlsVideoFingerprint?> _fingerprint(
    Uri segment,
    Map<String, String> headers,
  ) async {
    final cancel = CancelToken();
    try {
      final response = await _mediaRequest<ResponseBody>(
        segment,
        'GET',
        {
          ...headers,
          HttpHeaders.rangeHeader:
              'bytes=0-${MpegTsFingerprint.probeBytes - 1}',
        },
        cancelToken: cancel,
        validateStatus: _isOk,
        extra: _playNoRetry,
      );
      final reader = MpegTsFingerprint();
      HlsVideoFingerprint? fingerprint;
      await _readPrefix(
        response.data!.stream,
        MpegTsFingerprint.probeBytes,
        (prefix) => (fingerprint = reader.read(prefix)) != null,
      );
      return fingerprint;
    } on DioException {
      SourceOperation.check();
      return null;
    } finally {
      cancel.cancel();
    }
  }

  @override
  Future<String> fetch(
    String url, {
    String method = 'GET',
    Map<String, String>? headers,
    Object? body,
    String? referer,
    String? contentType,
    RequestPriority priority = RequestPriority.search,
  }) async {
    try {
      final response = await dio.request<String>(
        url,
        data: body,
        options: Options(
          method: method,
          responseType: ResponseType.plain,
          contentType: contentType == 'form'
              ? Headers.formUrlEncodedContentType
              : contentType,
          headers: {
            if (referer != null && referer.isNotEmpty) 'Referer': referer,
            ...?headers,
          },
          extra: {
            SchedulerInterceptor.priorityKey: priority,
            // A play pipeline with a browser fallback owns recovery itself.
            if (priority == RequestPriority.play &&
                allowWebview &&
                _play.operations.contains('sniff'))
              RetryInterceptor.skipRetryKey: true,
          },
        ),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      SourceOperation.check();
      Log.w(
        'Source',
        '$name: fetch 失败 $url: ${e.message ?? e.type.name}, '
            'status: ${e.response?.statusCode}',
      );
      return '';
    }
  }

  @override
  Future<String> renderWithWebview(
    String url, {
    bool Function(String html)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async {
    if (!allowWebview) return '';
    try {
      final (html, cookies) = await WebViewAdapter.render(
        url,
        userAgent: _userAgent,
        isReady: isReady,
        timeout: timeout,
        settleDelay: settleDelay,
      );
      SourceOperation.check();
      final jar = WebViewAdapter.parseCookies(cookies).toList();
      if (jar.isNotEmpty) {
        await _cookieJar.saveFromResponse(Uri.parse(url), jar);
      }
      return html;
    } catch (e) {
      SourceOperation.check();
      Log.w('Source', '$name: WebView 渲染失败', e);
      return '';
    }
  }

  @override
  Future<String> sniffWithWebview(
    String url, {
    required Duration timeout,
    String? stopWhenVisible,
  }) async {
    if (!allowWebview) return '';
    try {
      return await WebViewAdapter.sniff(
        url,
        userAgent: _userAgent,
        timeout: timeout,
        cookieHeader: _ruleMediaHeaders['Cookie'],
        followEmbeddedPlayer: _play.flags.contains('followEmbeddedPlayer'),
        stopWhenVisible: stopWhenVisible,
      );
    } catch (e) {
      SourceOperation.check();
      Log.w('Source', '$name: WebView 嗅探失败', e);
      return '';
    }
  }

  @override
  String toString() => name;
}

/// Retries GETs after transient transport failures. Rule requests accept
/// every status below 600, so HTTP errors are left to the pipeline.
class RetryInterceptor extends Interceptor {
  RetryInterceptor(this._dio);

  final Dio _dio;
  static const int _maxRetries = 2;
  static const skipRetryKey = 'anx.skipNetworkRetry';
  static const _countKey = 'anx.retryCount';

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final options = err.requestOptions;
    final retries = options.extra[_countKey] as int? ?? 0;
    final transient = switch (err.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionError => true,
      _ => false,
    };
    if (!transient ||
        retries >= _maxRetries ||
        options.method != 'GET' ||
        options.extra[skipRetryKey] == true ||
        (options.cancelToken?.isCancelled ?? false)) {
      return handler.next(err);
    }
    options.extra[_countKey] = retries + 1;
    try {
      handler.resolve(await _dio.fetch(options));
    } on DioException catch (e) {
      handler.next(e);
    }
  }
}
