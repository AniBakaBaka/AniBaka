import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/source_adapter.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/ts_prefix_fixtures.dart';

const _manifest =
    '#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nsegment.ts\n#EXT-X-ENDLIST\n';

Iterable<Uri> _segmentUris(String url, String manifest) =>
    LineSplitter.split(manifest)
        .where((line) => line.isNotEmpty && !line.startsWith('#'))
        .map(Uri.parse(url).resolve);
SourceAdapter _adapter(
  String base, {
  bool redirects = false,
  bool proxyMedia = false,
}) => SourceAdapter(
  SourceRule(
    id: 'lifecycle',
    name: 'Lifecycle',
    baseUrl: base,
    directConnection: true,
    play: [
      PipelineStep('template', {
        'value': '{episodeId:raw}',
        'materializeHls': !proxyMedia,
        'proxyMedia': proxyMedia,
        'resolveMediaRedirects': redirects,
      }),
    ],
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
  });

  test('调度按播放优先和入队顺序补位，跳过满额域名和取消的队首', () async {
    final scheduler = RequestScheduler(maxConcurrent: 2, maxPerHost: 1);
    await scheduler.acquire('a');
    await scheduler.acquire('b');
    final order = <String>[];
    Future<void> queue(
      String host, [
      RequestPriority priority = RequestPriority.search,
    ]) => scheduler
        .acquire(host, priority: priority)
        .then((_) => order.add(host));

    final a = queue('a', RequestPriority.play);
    final cancel = SourceOperation();
    final removed = expectLater(
      scheduler.acquire('c', cancelToken: cancel),
      throwsA(isA<RequestCancelledException>()),
    );
    final d = queue('d');
    final c = queue('c');
    final e = queue('e', RequestPriority.play);
    cancel.cancel();
    await removed;
    scheduler.release('b');
    await e;
    scheduler.release('a');
    await a;
    scheduler.release('e');
    await d;
    scheduler.release('d');
    await c;
    expect(order, ['e', 'a', 'd', 'c']);
    scheduler.release('a');
    scheduler.release('c');
  });

  test(
    'POST playlists keep episode segments separate across prefetch and playback',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final posts = <String>[];
      final started = Completer<void>();
      final release = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/api/playlist' && request.method == 'POST') {
          final id = await utf8.decoder.bind(request).join();
          posts.add(id);
          if (id == 'one' && !started.isCompleted) {
            started.complete();
            await release.future;
          }
          request.response.write(switch (id) {
            'invalid' => '{"error":"no playlist"}',
            'empty' => '#EXTM3U\n#EXT-X-ENDLIST\n',
            'live' => '#EXTM3U\n#EXTINF:4,\nsegment.ts\n',
            'local' => _manifest.replaceFirst('segment.ts', 'file:///private'),
            _ => _manifest.replaceFirst('segment.ts', '$id.ts'),
          });
        } else {
          request.response.write(request.uri.path);
        }
        await request.response.close();
      });
      final adapter = SourceAdapter(
        SourceRule(
          id: 'post-hls',
          name: 'POST HLS',
          baseUrl: base,
          play: [
            const PipelineStep('fetch', {
              'url': '/api/playlist',
              'method': 'POST',
              'contentType': 'text/plain',
              'body': '{episodeId:raw}',
            }),
            const PipelineStep('hlsManifest', {}),
          ],
        ),
      );
      final dio = Dio();
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        adapter.dispose();
        dio.close(force: true);
        await server.close(force: true);
      });
      final probe = SourceOperation();
      final abandoned = expectLater(
        probe.run(() => adapter.resolveLineMedia('one')),
        throwsA(isA<RequestCancelledException>()),
      );
      await started.future;
      final playback = Future.wait([
        adapter.resolveLineMedia('one'),
        adapter.resolveLineMedia('two'),
      ]);
      probe.cancel();
      await abandoned;
      release.complete();
      final episodes = await playback;
      expect(posts, unorderedEquals(['one', 'two']));
      expect(episodes.first.url, isNot(episodes.last.url));
      expect(
        Uri.parse(episodes.first.url).port,
        Uri.parse(episodes.last.url).port,
      );
      for (final (i, media) in episodes.indexed) {
        adapter.stopPlaybackKeepAlive();
        final prepared = await adapter.preparePlaybackMedia(
          media,
          filterHlsAds: false,
        );
        final manifest = (await dio.get<String>(prepared.url)).data!;
        final segment = _segmentUris(prepared.url, manifest).single;
        expect(
          (await dio.getUri<String>(segment)).data,
          '/api/${i == 0 ? 'one' : 'two'}.ts',
        );
      }
      for (final id in ['invalid', 'empty', 'live', 'local']) {
        expect((await adapter.resolveLineMedia(id)).url, isEmpty, reason: id);
      }
    },
  );

  test(
    'proxied files stream on demand and retain Range, HEAD and headers',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final requests = <({String method, String? range, String? referer})>[];
      server.listen((request) async {
        requests.add((
          method: request.method,
          range: request.headers.value('range'),
          referer: request.headers.value('referer'),
        ));
        final response = request.response;
        response.headers
          ..contentType = ContentType('video', 'mp4')
          ..set('accept-ranges', 'bytes');
        if (request.headers.value('range') == 'bytes=2-5') {
          response.statusCode = 206;
          response.headers.set('content-range', 'bytes 2-5/10');
          response.contentLength = 4;
          response.add([2, 3, 4, 5]);
        } else {
          response.contentLength = 10;
          if (request.method != 'HEAD') {
            response.add(List.generate(10, (i) => i));
          }
        }
        await response.close();
      });
      final adapter = _adapter(base, proxyMedia: true);
      final dio = Dio();
      addTearDown(() async {
        adapter.dispose();
        dio.close(force: true);
        await server.close(force: true);
      });
      final media = await adapter.preparePlaybackMedia((
        url: '$base/episode.mp4',
        httpHeaders: {'Referer': '$base/player/'},
      ));
      expect(requests, isEmpty);
      expect(media.httpHeaders, isEmpty);

      final head = await dio.head<void>(media.url);
      expect(head.headers.value('content-length'), '10');
      final part = await dio.get<List<int>>(
        media.url,
        options: Options(
          headers: {'Range': 'bytes=2-5'},
          responseType: ResponseType.bytes,
        ),
      );
      expect(part.statusCode, 206);
      expect(part.headers.value('content-range'), 'bytes 2-5/10');
      expect(part.headers.value('content-type'), 'video/mp4');
      expect(part.data, [2, 3, 4, 5]);
      expect(requests.map((r) => r.method), ['HEAD', 'GET']);
      expect(requests.last.range, 'bytes=2-5');
      expect(requests.every((r) => r.referer == '$base/player/'), isTrue);

      final next = await adapter.preparePlaybackMedia((
        url: '$base/next.mp4',
        httpHeaders: const {},
      ));
      await expectLater(
        dio.head<void>(media.url),
        throwsA(isA<DioException>()),
      );
      adapter.dispose();
      await expectLater(dio.head<void>(next.url), throwsA(isA<DioException>()));
    },
  );

  test('late A cannot replace B proxy or its media headers', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final base = 'http://127.0.0.1:${server.port}';
    final aStarted = Completer<void>();
    final releaseA = Completer<void>();
    server.listen((request) async {
      if (request.uri.path == '/a.m3u8') {
        aStarted.complete();
        await releaseA.future;
      }
      try {
        request.response.write(
          request.uri.path.endsWith('.m3u8')
              ? _manifest
              : request.headers.value('X-Episode'),
        );
        await request.response.close();
      } catch (_) {}
    });
    final adapter = _adapter(base, proxyMedia: true);
    final dio = Dio();
    addTearDown(() async {
      adapter.dispose();
      dio.close(force: true);
      await server.close(force: true);
    });
    final a = adapter.preparePlaybackMedia((
      url: '$base/a.m3u8',
      httpHeaders: const {'X-Episode': 'A'},
    ), filterHlsAds: false);
    final rejected = expectLater(a, throwsA(isA<RequestCancelledException>()));
    await aStarted.future;
    final b = await adapter.preparePlaybackMedia((
      url: '$base/b.m3u8',
      httpHeaders: const {'X-Episode': 'B'},
    ), filterHlsAds: false);
    releaseA.complete();
    await rejected;
    final text = (await dio.get<String>(b.url)).data!;
    expect(
      (await dio.getUri<String>(_segmentUris(b.url, text).single)).data,
      'B',
    );
    adapter.dispose();
    await expectLater(dio.get<String>(b.url), throwsA(isA<DioException>()));
  });

  test(
    'first nested keep-alive uses session cookies while probes stay bare',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final requests = <(String, String?, String?)>[];
      server.listen((request) async {
        requests.add((
          request.uri.path,
          request.uri.queryParameters['id'],
          request.headers.value(HttpHeaders.cookieHeader),
        ));
        if (request.uri.path == '/start') {
          request.response.cookies.add(Cookie('session', 'one')..path = '/');
        }
        request.response.write('ok');
        await request.response.close();
      });
      PipelineStep refresh(String path, {String enabled = 'true'}) =>
          PipelineStep('fetch', {
            'playbackKeepAlive': enabled,
            'url': '$base/$path?id={id}',
          });
      final adapter = SourceAdapter(
        SourceRule(
          id: 'keep-alive',
          name: 'Keep-alive',
          baseUrl: base,
          directConnection: true,
          play: [
            PipelineStep.first([
              [
                refresh('off', enabled: 'false'),
                refresh('refresh', enabled: 'TRUE'),
              ],
              [refresh('other')],
            ]),
          ],
        ),
      );
      addTearDown(() async {
        adapter.dispose();
        await server.close(force: true);
      });
      await adapter.fetch('$base/start');
      final media = '$base/video.mp4?id=A%2BB';
      await adapter.startPlaybackKeepAlive(media);
      adapter.stopPlaybackKeepAlive();
      expect((await adapter.resolveDirectMedia(media)).url, media);
      expect(requests, [
        ('/start', null, null),
        ('/refresh', 'A+B', 'session=one'),
        ('/video.mp4', 'A+B', null),
      ]);
    },
  );

  test(
    'cookie-bound validation checks the current session on each probe',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final adapter = SourceAdapter(
        SourceRule(
          id: 'session',
          name: 'Session',
          baseUrl: base,
          directConnection: true,
          play: [
            const PipelineStep('template', {'validateWithCookies': true}),
          ],
        ),
      );
      addTearDown(() async {
        adapter.dispose();
        await server.close(force: true);
      });
      final probes = <String?>[];
      server.listen((request) async {
        if (request.uri.path == '/session') {
          request.response.cookies.add(Cookie('session', 'ready')..path = '/');
        } else {
          probes.add(request.headers.value(HttpHeaders.cookieHeader));
          if (probes.length == 1 && probes.single == 'session=ready') {
            request.response.add([0, 1, 2]);
          } else {
            request.response.statusCode = HttpStatus.forbidden;
          }
        }
        await request.response.close();
      });
      final media = '$base/video.mp4';
      await adapter.fetch('$base/session');
      expect((await adapter.resolveDirectMedia(media)).url, media);
      expect((await adapter.resolveDirectMedia(media)).url, isEmpty);
      expect(probes, ['session=ready', 'session=ready']);
    },
  );

  test(
    'cached URLs are checked and a late rejection cannot undo a refresh',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final adapter = _adapter(base);
      final url = '$base/episode.mp4';
      final oldProbe = Completer<void>();
      final release = Completer<void>();
      var status = 404;
      var probes = 0;
      server.listen((request) async {
        probes++;
        request.response.statusCode = status;
        if (probes == 3) {
          oldProbe.complete();
          await release.future;
        }
        request.response.headers.contentType = ContentType('video', 'mp4');
        if (request.response.statusCode == 200) {
          request.response.add([0, 1, 2, 3]);
        }
        await request.response.close();
      });
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        adapter.dispose();
        await server.close(force: true);
      });
      expect(
        (await adapter.resolvePlaybackMedia(url, skipValidation: true)).url,
        url,
      );
      expect(probes, 0);
      expect((await adapter.resolvePlaybackMedia(url)).url, isEmpty);
      expect(probes, 1);
      status = 200;
      expect(
        (await adapter.resolvePlaybackMedia(url, forceRefresh: true)).url,
        url,
      );
      expect((await adapter.resolvePlaybackMedia(url)).url, url);
      expect(probes, 2);

      adapter.invalidatePlaybackMedia(url);
      await adapter.resolvePlaybackMedia(url, skipValidation: true);
      status = 404;
      final stale = adapter.resolvePlaybackMedia(url);
      await oldProbe.future;
      status = 200;
      expect(
        (await adapter.resolvePlaybackMedia(url, forceRefresh: true)).url,
        url,
      );
      release.complete();
      expect((await stale).url, isEmpty);
      expect((await adapter.resolvePlaybackMedia(url)).url, url);
      expect(probes, 4);
    },
  );

  test(
    'image-named HLS serves clean TS and preserves key byte ranges',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      final wrapped = [
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
        ...List.filled(459, 0),
        ...contentPrefixBytes,
      ];
      final requests = <({String path, String? range, String? referer})>[];
      server.listen((request) async {
        requests.add((
          path: request.uri.path,
          range: request.headers.value('range'),
          referer: request.headers.value('referer'),
        ));
        final response = request.response;
        response.headers.contentType = ContentType('image', 'webp');
        if (request.uri.path.startsWith('/index/listres/')) {
          response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="$base/key.bin"\n'
            '#EXTINF:4,\n#EXT-X-BYTERANGE:4@2\n$base/ranged.ts\n'
            '#EXTINF:4,\n$base/segment.webp\n#EXT-X-ENDLIST\n',
          );
        } else if (request.uri.path == '/key.bin' ||
            request.uri.path == '/ranged.ts') {
          response.statusCode = 206;
          response.headers.set('content-range', 'bytes 2-5/16');
          response.add([2, 3, 4, 5]);
        } else {
          response.contentLength = wrapped.length;
          response.headers.set('etag', 'original-image');
          response.add(wrapped);
        }
        await response.close();
      });
      final adapter = SourceAdapter(
        SourceRule(
          id: 'wrapped-ts',
          name: 'Wrapped TS',
          baseUrl: base,
          directConnection: true,
          play: [
            const PipelineStep('template', {
              'value': '{episodeId:raw}',
              'stripHlsTsPrefix': true,
            }),
          ],
        ),
      );
      final dio = Dio();
      addTearDown(() async {
        adapter.dispose();
        dio.close(force: true);
        await server.close(force: true);
      });
      final media = await adapter.preparePlaybackMedia((
        url: '$base/index/listres/sample.webp?user=guest',
        httpHeaders: {'Referer': '$base/player/'},
      ), filterHlsAds: false);
      expect(media.url, endsWith('/manifest.m3u8'));
      final manifest = (await dio.get<String>(media.url)).data!;
      final segments = _segmentUris(media.url, manifest);
      final key = RegExp(r'URI="([^"]+)"').firstMatch(manifest)!.group(1)!;
      final segmentResponse = await dio.getUri<List<int>>(
        segments.last,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Range': 'bytes=10-', 'If-Range': 'original-image'},
        ),
      );
      expect(segmentResponse.statusCode, 200);
      expect(segmentResponse.headers.value('content-type'), 'video/mp2t');
      expect(segmentResponse.headers.value('content-length'), isNull);
      expect(segmentResponse.headers.value('content-range'), isNull);
      expect(segmentResponse.headers.value('etag'), isNull);
      expect(segmentResponse.data, contentPrefixBytes);
      final ranged = await dio.getUri<List<int>>(
        segments.first,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Range': 'bytes=2-5'},
        ),
      );
      expect(
        requests.firstWhere((r) => r.path == '/ranged.ts').range,
        'bytes=2-5',
      );
      expect(ranged.headers.value('content-range'), 'bytes 2-5/16');
      expect(ranged.data, [2, 3, 4, 5]);
      final keyResponse = await dio.getUri<List<int>>(
        Uri.parse(media.url).resolve(key),
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Range': 'bytes=2-5'},
        ),
      );
      expect(keyResponse.statusCode, 206);
      expect(keyResponse.headers.value('content-range'), 'bytes 2-5/16');
      expect(keyResponse.data, [2, 3, 4, 5]);
      expect(
        requests.firstWhere((r) => r.path == '/segment.webp').range,
        isNull,
      );
      expect(
        requests.firstWhere((r) => r.path == '/key.bin').range,
        'bytes=2-5',
      );
      expect(requests.every((r) => r.referer == '$base/player/'), isTrue);
    },
  );
}
