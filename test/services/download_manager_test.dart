import 'dart:async';
import 'dart:io';

import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/download_task.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import '../support/ts_prefix_fixtures.dart';

class _EpisodeSource extends Fake implements SourceAdapterService {
  final lines = <int?>[];

  @override
  Future<String?> resolveEpisodeUrl(PlaybackRequest request, int index) async {
    lines.add(request.lineIndex);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('direct downloads and HLS byte ranges write the requested bytes', () async {
    final root = await Directory.systemTemp.createTemp('baka-resume-');
    addTearDown(() => root.delete(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final dir = Instances.isDesktopPlatform
        ? await Instances.desktopDataDirectory('downloads')
        : root;
    expect(dir.absolute.path.startsWith(root.absolute.path), isTrue);
    await Hive.openBox<dynamic>(
      AppStorage.downloadTasksBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(Hive.close);
    final service = DownloadService();
    addTearDown(service.dispose);
    await service.init();
    final ranges = <String, List<String?>>{};
    final segment = contentPrefixBytes.sublist(0, 188 * 3);
    service.client.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final name = options.uri.pathSegments.last;
          if (name == 'playlist.m3u8') {
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data:
                    '#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:${segment.length}@3\nasset.ts\n'
                    '#EXTINF:1,\n#EXT-X-BYTERANGE:2\nasset.ts\n'
                    '#EXTINF:1,\n#EXT-X-BYTERANGE:${segment.length}@3\nasset.ts\n#EXT-X-ENDLIST\n',
              ),
            );
            return;
          }
          final requests = ranges.putIfAbsent(name, () => [])
            ..add(options.headers['Range'] as String?);
          final code = switch (name) {
            'ignored' || 'asset.ts' => 200,
            'retry' => requests.length == 1 ? 416 : 200,
            'unsatisfied' => 416,
            _ => 206,
          };
          final bytes = name == 'asset.ts'
              ? [0, 1, 2, ...segment, 5, 6]
              : code == 206
              ? [3, 4]
              : [5, 6, 7];
          final headers = {
            'content-length': ['${bytes.length}'],
            if (code == 206)
              'content-range': [
                name == 'wrong' ? 'bytes 1-2/3' : 'bytes 2-3/4',
              ],
          };
          if (requests.length > 2) {
            handler.reject(DioException(requestOptions: options));
            return;
          }
          final response = Response<ResponseBody>(
            requestOptions: options,
            statusCode: code,
            headers: Headers.fromMap(headers),
            data: ResponseBody.fromBytes(bytes, code, headers: headers),
          );
          if (code == 416) {
            handler.reject(
              DioException.badResponse(
                statusCode: code,
                requestOptions: options,
                response: response,
              ),
            );
          } else {
            handler.resolve(response);
          }
        },
      ),
    );
    for (final name in [
      'partial',
      'ignored',
      'retry',
      'wrong',
      'unsatisfied',
      'playlist.m3u8',
    ]) {
      final file = File('${dir.path}/$name.mp4');
      if (name != 'playlist.m3u8') await file.writeAsBytes([1, 2]);
      final task = DownloadTask(
        id: name,
        url: 'https://download.test/$name',
        filename: '$name.mp4',
        title: name,
      );
      final finished = Completer<DownloadStatus>();
      task.statusNotifier.addListener(() {
        if (task.status == DownloadStatus.completed ||
            task.status == DownloadStatus.failed) {
          finished.complete(task.status);
        }
      });
      service.addTasks([task]);
      final failed = name == 'wrong' || name == 'unsatisfied';
      expect(
        await finished.future,
        failed ? DownloadStatus.failed : DownloadStatus.completed,
        reason: name,
      );
      if (name == 'playlist.m3u8') {
        expect(await File(task.filePath!).readAsBytes(), [
          ...segment,
          5,
          6,
          ...segment,
        ]);
        expect(
          ranges['asset.ts'],
          unorderedEquals([
            'bytes=3-${2 + segment.length}',
            'bytes=${3 + segment.length}-${4 + segment.length}',
          ]),
        );
        continue;
      }
      expect(await file.readAsBytes(), switch (name) {
        'partial' => [1, 2, 3, 4],
        'ignored' || 'retry' => [5, 6, 7],
        _ => [1, 2],
      }, reason: name);
      expect(ranges[name], [
        'bytes=2-',
        if (name == 'retry' || name == 'unsatisfied') null,
      ]);
      if (!failed) expect(task.toJson()['totalBytes'], await file.length());
    }
  });
  test(
    'HLS retries reuse matching fragments and replace changed playlists',
    () async {
      final root = await Directory.systemTemp.createTemp('baka-hls-retry-');
      addTearDown(() => root.delete(recursive: true));
      final cache = await Directory('${root.path}/series.hls').create();
      final manifest = File('${cache.path}/index.m3u8');
      await Hive.openBox<dynamic>(
        AppStorage.downloadTasksBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final service = DownloadService();
      addTearDown(service.dispose);
      await service.init();
      var segment = 'a.aac';
      final fetched = <String>[];
      service.client.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final name = options.uri.pathSegments.last;
            if (name == 'playlist.m3u8') {
              handler.resolve(
                Response<String>(
                  requestOptions: options,
                  statusCode: 200,
                  data: '#EXTM3U\n#EXTINF:1,\n$segment\n#EXT-X-ENDLIST\n',
                ),
              );
            } else {
              fetched.add(name);
              handler.resolve(
                Response<ResponseBody>(
                  requestOptions: options,
                  statusCode: 200,
                  data: ResponseBody.fromBytes(name.codeUnits, 200),
                ),
              );
            }
          },
        ),
      );
      for (segment in ['a.aac', 'a.aac', 'b.aac']) {
        final finished = Completer<void>();
        service.onCompleted = (_) => finished.complete();
        final task = DownloadTask(
          id: 'show',
          title: 'show',
          filename: 'show.m3u8',
          url: 'https://download.test/playlist.m3u8',
          filePath: manifest.path,
        );
        service.addTasks([task]);
        await finished.future;
        expect(File(task.filePath!).absolute.uri, manifest.absolute.uri);
        expect(
          await File('${cache.path}/segment_00000.aac').readAsBytes(),
          segment.codeUnits,
        );
        service.deleteWhere((_) => true, deleteFiles: false);
      }
      expect(fetched, ['a.aac', 'b.aac']);
    },
  );

  test('batch resolution uses the line selected when submitted', () async {
    await Hive.openBox<dynamic>(
      AppStorage.downloadTasksBoxName,
      bytes: Uint8List(0),
    );
    addTearDown(Hive.close);
    final service = DownloadService();
    addTearDown(service.dispose);
    final source = _EpisodeSource();
    final request = PlaybackRequest(
      source: 'test',
      lineIndex: 1,
      episodes: const [
        PlaybackEpisode(title: '1', lines: ['a', 'b']),
        PlaybackEpisode(title: '2', lines: ['c', 'd']),
      ],
    );
    final info = Completer<BgmInfo>();
    final batch = service.enqueueEpisodes(
      request,
      [0, 1],
      sources: source,
      bgmInfo: info.future,
    );
    request.lineIndex = 2;
    info.complete(const BgmInfo());
    await batch;
    expect(source.lines, [1, 1]);
  });

  test(
    'resume after HLS merge makes zero requests, clear keeps files and delete removes sidecars',
    () async {
      final root = await Directory.systemTemp.createTemp('baka-merged-');
      addTearDown(() => root.delete(recursive: true));
      final cache = await Directory('${root.path}/show.hls').create();
      final video = await File(
        '${cache.path}/video.ts',
      ).writeAsBytes([1, 2, 3]);
      final sidecar = await File(
        '${root.path}/danmaku.json',
      ).writeAsString('[]');
      await Hive.openBox<dynamic>(
        AppStorage.downloadTasksBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final service = DownloadService();
      addTearDown(service.dispose);
      await service.init();
      var requests = 0;
      service.client.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
      final task = DownloadTask(
        id: 'a',
        title: 'a',
        filename: 'a.m3u8',
        url: 'https://download.test/a.m3u8',
        filePath: '${cache.path}/index.m3u8',
        danmakuPath: sidecar.path,
        status: DownloadStatus.paused,
      );
      final finished = Completer<void>();
      service.onCompleted = (_) => finished.complete();
      service.addTasks([task]);
      service.resume(task);
      await finished.future;
      expect(requests, 0);
      expect(task.progress.value, (bytes: 3, total: 3, fraction: 1.0));
      final saved = task.toJson();
      service.deleteWhere((_) => true, deleteFiles: false);
      expect(await video.exists(), isTrue);
      expect(await sidecar.exists(), isTrue);
      service.addTasks([DownloadTask.fromJson(saved)]);
      service.deleteWhere((_) => true);
      await service.dispose();
      expect(await cache.exists(), isFalse);
      expect(await sidecar.exists(), isFalse);
    },
  );

  test(
    'an interrupted legacy task restores its progress and episode number',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'baka-download-migration-',
      );
      addTearDown(() => root.delete(recursive: true));
      Hive.init(root.path);
      final box = await Hive.openBox<List>(AppStorage.downloadTasksBoxName);
      addTearDown(Hive.close);
      await box.put('download_tasks', [
        {
          'id': 'old',
          'url': 'https://download.test/movie',
          'filename': 'old.mp4',
          'title': 'old',
          'status': DownloadStatus.downloading.index,
          'episodeIndex': 3,
          'progress': 0.25,
          'downloadedBytes': 25,
          'totalBytes': 100,
        },
      ]);
      await box.close();
      final service = DownloadService();
      addTearDown(service.dispose);
      await service.init();
      final task = service.tasks.single;
      expect(task.progress.value, (bytes: 25, total: 100, fraction: 0.25));
      expect(task.episodeNumber, 3);
      expect(task.status, DownloadStatus.paused);
      expect(AppStorage.downloadTasksBox.keys, [0]);
      await service.dispose();
      await AppStorage.downloadTasksBox.close();
      final restored = DownloadService();
      addTearDown(restored.dispose);
      await restored.init();
      expect(restored.tasks.single.id, 'old');
      expect(restored.tasks.single.progress.value.bytes, 25);
    },
  );
}
