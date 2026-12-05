import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/core/network_service.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/bgm.dart';
import 'package:baka/models/download_task.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/services/download/hls_offline_remux.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/services/playback/episode_numbering.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/utils/gallery_permission.dart';
import 'package:baka/utils/title_matcher.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:saver_gallery/saver_gallery.dart';

late DownloadService downloads;

class DownloadService {
  static final _paths = const LocalFileSystem().path;

  static final _illegalPathCharsRe = RegExp(r'[\\/:*?"<>|\r\n]+');
  static final _whitespaceRe = RegExp(r'\s+');
  static final _contentRange = RegExp(
    r'^bytes (\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  final _items = <DownloadTask>[];
  late final _tasks = _DownloadTasksNotifier(UnmodifiableListView(_items));
  final _keys = <String, int>{};
  int _nextKey = 0;
  ValueListenable<List<DownloadTask>> get tasksListenable => _tasks;
  List<DownloadTask> get tasks => _tasks.value;

  Future<void>? _initialization;
  Future<void>? _running;
  bool _closed = false;
  void Function(DownloadTask task)? onCompleted;

  /// 视频与图片下载共用连接池、系统代理和应用关闭时的资源释放。
  final client = NetworkService.createDio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
      },
    ),
  );

  final _waiting = <DownloadTask>{};
  _DownloadRun? _active;

  Future<void> init() =>
      _initialization ??= _restore().catchError((Object e, StackTrace stack) {
        _initialization = null;
        Error.throwWithStackTrace(e, stack);
      });

  Future<void> _restore() async {
    await AppStorage.open(AppStorage.downloadTasksBoxName);
    final box = AppStorage.downloadTasksBox;
    if (box.get('download_tasks') case final List legacy) {
      // Deterministic keys make an interrupted migration safe to repeat.
      final rows = <int, Map>{};
      for (final row in legacy.whereType<Map>()) {
        rows[rows.length] = row;
      }
      await box.putAll(rows);
      await box.delete('download_tasks');
    }
    if (_closed) return;
    for (final key in box.keys.cast<int>()) {
      final task = DownloadTask.fromJson(box.get(key));
      if (task.status == DownloadStatus.downloading) {
        task.status = DownloadStatus.paused;
      }
      if (task.status == DownloadStatus.waiting) _waiting.add(task);
      _items.add(task);
      _keys[task.id] = key;
      _nextKey = key + 1;
    }
    _tasks.changed();
    _processQueue();
  }

  Future<void>? _disposing;
  Future<void> dispose() => _disposing ??= _dispose();
  Future<void> _dispose() async {
    _closed = true;
    _active?.token.cancel();
    try {
      await _initialization;
      await _running;
      await _fileCleanup;
      if (_initialization != null) await AppStorage.downloadTasksBox.flush();
    } finally {
      client.close(force: true);
      for (final task in tasks) {
        task.dispose();
      }
      _waiting.clear();
      onCompleted = null;
      _tasks.dispose();
    }
  }

  void _store(Iterable<DownloadTask> changed) {
    final rows = {for (final task in changed) _keys[task.id]!: task.toJson()};
    if (rows.isNotEmpty) _publish(AppStorage.downloadTasksBox.putAll(rows));
  }

  void _publish(Future<void> write) {
    unawaited(
      write.catchError(
        (Object e, StackTrace s) => Log.e('Download', '保存任务失败', e, s),
      ),
    );
    _tasks.changed();
  }

  /// 批量缓存固定提交时的剧集和线路，面板关闭、播放器换源后仍可继续解析。
  Future<void> enqueueEpisodes(
    PlaybackRequest request,
    Iterable<int> indexes, {
    required SourceAdapterService sources,
    required Future<BgmInfo> bgmInfo,
    String? cover,
  }) async {
    request = request.copyWith();
    final sourceName = request.metadata['sourceDisplayName'] as String? ?? '';
    final title = request.title;
    final prefix = sourceName.isEmpty ? '${title}_' : '${title}_[$sourceName]_';
    final subtitle = sourceName.isEmpty ? '' : '$sourceName · ';
    final bgmId = (await bgmInfo).subjectId;
    final numbering = EpisodeNumbering.forEpisodes(request.episodes);
    await init();
    for (final index in indexes) {
      if (_closed) return;
      try {
        final id = '${request.downloadTaskPrefix}${index + 1}';
        if (_keys.containsKey(id)) continue;
        final url = await sources.resolveEpisodeUrl(request, index);
        if (_closed) return;
        if (url == null || url.isEmpty) continue;
        final episode = request.episodes[index].title;
        final kind = DownloadTask.inferKind(url);
        final extension = kind == DownloadTaskKind.hls ? 'm3u8' : 'mp4';
        addTasks([
          DownloadTask(
            id: id,
            url: url,
            filename:
                '${_sanitizePathPart('$prefix$episode')}_${index + 1}.$extension',
            title: title,
            subtitle: '$subtitle$episode',
            thumbnail: cover,
            bgmId: bgmId,
            episodeIndex: index + 1,
            episodeNumber: numbering.numberAt(index),
            kind: kind,
          ),
        ]);
      } catch (error) {
        Log.w('Download', '解析缓存剧集 ${index + 1} 失败: $error');
      }
    }
  }

  int addTasks(Iterable<DownloadTask> newTasks) {
    final added = <DownloadTask>[];
    for (final task in newTasks) {
      if (_keys.containsKey(task.id)) continue;
      _keys[task.id] = _nextKey++;
      _items.add(task);
      if (task.status == DownloadStatus.waiting) _waiting.add(task);
      added.add(task);
    }
    _store(added);
    _processQueue();
    return added.length;
  }

  void pause([DownloadTask? selected]) {
    final changed = <DownloadTask>[];
    for (final task in selected == null ? tasks : [selected]) {
      if (task.status != DownloadStatus.downloading &&
          task.status != DownloadStatus.waiting) {
        continue;
      }
      _waiting.remove(task);
      if (identical(_active?.task, task)) _active!.token.cancel();
      task.status = DownloadStatus.paused;
      changed.add(task);
    }
    _store(changed);
  }

  void resume([DownloadTask? selected]) {
    final changed = <DownloadTask>[];
    for (final task in selected == null ? tasks : [selected]) {
      if (task.status != DownloadStatus.paused &&
          task.status != DownloadStatus.failed) {
        continue;
      }
      task.status = DownloadStatus.waiting;
      _waiting.add(task);
      changed.add(task);
    }
    _store(changed);
    _processQueue();
  }

  Future<void>? _fileCleanup;

  void deleteWhere(
    bool Function(DownloadTask) matches, {
    bool deleteFiles = true,
  }) {
    final keys = <int>[];
    _items.removeWhere((task) {
      if (!matches(task)) return false;
      keys.add(_keys.remove(task.id)!);
      _waiting.remove(task);
      final run = _active;
      if (run != null && identical(run.task, task)) {
        run.deleteFiles = deleteFiles;
        run.token.cancel();
      } else {
        if (deleteFiles) {
          _fileCleanup =
              _fileCleanup?.then((_) => _deleteTaskFiles(task)) ??
              _deleteTaskFiles(task);
        }
        task.dispose();
      }
      return true;
    });
    if (keys.isNotEmpty) _publish(AppStorage.downloadTasksBox.deleteAll(keys));
  }

  Future<void> _deleteTaskFiles(DownloadTask task) async {
    final filePath = task.filePath;
    final sidecar = task.danmakuPath;
    for (final entity in [
      if (sidecar != null) File(sidecar),
      if (filePath != null)
        if (task.kind == DownloadTaskKind.hls &&
            _isHlsCache(File(filePath).parent))
          File(filePath).parent
        else
          File(filePath),
    ]) {
      try {
        await entity.delete(recursive: entity is Directory);
      } on PathNotFoundException {
        continue;
      } on FileSystemException catch (e) {
        Log.w('Download', '删除缓存失败', e);
      }
    }
  }

  void _processQueue() {
    if (_closed || _active != null || _waiting.isEmpty) return;
    final task = _waiting.first;
    _waiting.remove(task);
    _running = _downloadFile(task);
  }

  Future<Directory> _downloadDirectory() async {
    if (Instances.isDesktopPlatform) {
      return Instances.desktopDataDirectory('downloads');
    }
    return getApplicationDocumentsDirectory();
  }

  Future<String> _resolveDownloadFilePath(DownloadTask task) async {
    if (task.filePath case final saved?) {
      if (await File(saved).exists()) return saved;
    }
    return _paths.join((await _downloadDirectory()).path, task.filename);
  }

  bool _isHlsCache(Directory dir) =>
      dir.path.endsWith('.hls') || _paths.basename(dir.parent.path) == '.hls';

  Future<Directory> _hlsDirectory(DownloadTask task) async {
    if (task.filePath case final path?) {
      final dir = File(path).parent;
      if (_isHlsCache(dir)) return dir;
    }
    final root = await _downloadDirectory();
    final cache = await Directory(
      _paths.join(root.path, '.hls'),
    ).create(recursive: true);
    return cache.createTemp('episode-');
  }

  Future<void> _downloadFile(DownloadTask task) async {
    // Hold the slot through permission, cancellation, remux and final cleanup.
    final run = _active = _DownloadRun(task);
    final cancelToken = run.token;
    task.status = DownloadStatus.downloading;
    try {
      await _fileCleanup;
      _throwIfCancelled(cancelToken);
      final filePath = task.kind == DownloadTaskKind.hls
          ? await _downloadHls(run)
          : await _downloadDirectFile(run);

      _throwIfCancelled(cancelToken);
      await _completeDownload(task, filePath, cancelToken);
    } catch (error, stack) {
      if (task.status == DownloadStatus.downloading &&
          !_closed &&
          run.deleteFiles == null) {
        task.status = DownloadStatus.failed;
        Log.w('Download', '${task.title} failed', error, stack);
      }
    } finally {
      run.token.cancel();
      if (task.status == DownloadStatus.downloading) {
        task.status = DownloadStatus.paused;
      }
      if (run.deleteFiles == true) await _deleteTaskFiles(task);
      _active = null;
      if (run.deleteFiles != null) {
        task.dispose();
      } else {
        _store([task]);
      }
      _processQueue();
    }
  }

  Future<String> _downloadDirectFile(_DownloadRun run) async {
    final task = run.task;
    final cancelToken = run.token;
    final filePath = await _resolveDownloadFilePath(task);
    _throwIfCancelled(cancelToken);
    task.filePath = filePath;
    _store([task]);

    final file = File(filePath);
    await file.parent.create(recursive: true);
    final offset = await file.exists() ? await file.length() : 0;
    final bytes = await _downloadBytes(
      task.url,
      file,
      cancelToken,
      resumeAt: offset,
      onProgress: (bytes, total) =>
          run.report(bytes, total, total > 0 ? bytes / total : 0),
    );
    task.progress.value = (bytes: bytes, total: bytes, fraction: 1);
    return filePath;
  }

  Future<int> _downloadBytes(
    String url,
    File file,
    CancelToken cancelToken, {
    required ProgressCallback onProgress,
    int resumeAt = 0,
    HlsByteRange? range,
  }) async {
    var start = range?.offset ?? resumeAt;
    final end = range == null ? null : start + range.length;
    Future<Response<ResponseBody>> request() => client.get<ResponseBody>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        receiveDataWhenStatusError: false,
        headers: {
          'Accept-Encoding': 'identity',
          if (start > 0 || end != null)
            'Range': 'bytes=$start-${end == null ? '' : end - 1}',
        },
      ),
    );
    Response<ResponseBody> response;
    try {
      response = await request();
    } on DioException catch (e) {
      if (resumeAt == 0 || e.response?.statusCode != 416) rethrow;
      start = 0;
      response = await request();
    }
    final stream = response.data!.stream;
    final encoding = response.headers.value('content-encoding');
    final identity = encoding == null || encoding == 'identity';
    var skip = 0, bytes = 0;
    int? total = range?.length;
    if (response.statusCode == 206) {
      final match = _contentRange.firstMatch(
        response.headers.value('content-range') ?? '',
      );
      final size = int.tryParse(match?[3] ?? '');
      final stop = (int.tryParse(match?[2] ?? '') ?? -1) + 1;
      if (!identity ||
          match == null ||
          int.parse(match[1]!) != start ||
          stop <= start ||
          stop != (end ?? size) ||
          size != null && stop > size) {
        await stream.listen(null).cancel();
        throw const FormatException('续传响应区间与本地文件不匹配');
      }
      if (range == null) {
        bytes = start;
        total = size;
      }
    } else if (response.statusCode == 200) {
      skip = range?.offset ?? 0;
      if (identity) {
        total ??= int.tryParse(response.headers.value('content-length') ?? '');
      }
    } else {
      await stream.listen(null).cancel();
      throw HttpException('下载响应状态 ${response.statusCode}');
    }
    _throwIfCancelled(cancelToken);
    final output = await file.open(
      mode: bytes == 0 ? FileMode.write : FileMode.append,
    );
    final crop = range != null && response.statusCode == 200;
    try {
      await for (final chunk in stream) {
        _throwIfCancelled(cancelToken);
        final from = min(skip, chunk.length);
        skip -= from;
        if (from == chunk.length) continue;
        final count = crop
            ? min(chunk.length - from, range.length - bytes)
            : chunk.length;
        if (total != null && bytes + count > total) {
          throw const FormatException('下载内容超出响应区间');
        }
        await output.writeFrom(chunk, from, from + count);
        bytes += count;
        onProgress(bytes, total ?? 0);
        if (crop && bytes == range.length) break;
      }
    } finally {
      await output.close();
    }
    if (total != null && bytes != total) throw const FormatException('下载内容不完整');
    return bytes;
  }

  Future<String> _downloadHls(_DownloadRun run) async {
    final task = run.task;
    final cancelToken = run.token;
    final resuming = task.filePath != null;
    final cacheDir = await _hlsDirectory(task);
    final manifestPath = _paths.join(cacheDir.path, 'index.m3u8');
    task.filePath = manifestPath;
    _throwIfCancelled(cancelToken);
    _store([task]);
    if (resuming) await cacheDir.create(recursive: true);
    if (resuming) {
      for (final name in ['video.mp4', 'video.ts']) {
        final video = File(_paths.join(cacheDir.path, name));
        final stat = await video.stat();
        if (stat.type == FileSystemEntityType.file && stat.size > 0) {
          task.filePath = video.path;
          task.progress.value = (
            bytes: stat.size,
            total: stat.size,
            fraction: 1,
          );
          return video.path;
        }
      }
    }

    final plan = await _loadHlsPlan(task.url, cacheDir, cancelToken);
    final total = await _cacheMediaPlaylist(run, plan.assets, cacheDir);
    _throwIfCancelled(cancelToken);
    await File(manifestPath).writeAsString(plan.localContent);
    final video = await remuxHls(
      cacheDir,
      plan,
      () => _throwIfCancelled(cancelToken),
    );
    _throwIfCancelled(cancelToken);
    task.filePath = video ?? manifestPath;
    final length = video == null ? total : await File(video).length();
    task.progress.value = (bytes: length, total: length, fraction: 1);
    return task.filePath!;
  }

  Future<HlsDownloadPlan> _loadHlsPlan(
    String url,
    Directory dir,
    CancelToken cancelToken,
  ) async {
    var playlistUrl = Uri.parse(url);
    final seen = <Uri>{};
    while (seen.add(playlistUrl)) {
      final response = await client.get<String>(
        playlistUrl.toString(),
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final content = response.data!;
      if (!content.trimLeft().startsWith('#EXTM3U')) {
        throw const FormatException('无效的 HLS 清单');
      }
      if (!HlsPlaylist.masterTag.hasMatch(content)) {
        // Numbered fragments are reusable only for this exact playlist and base URI.
        final stamp = File(_paths.join(dir.path, '.playlist'));
        final digest = sha256
            .convert(utf8.encode('${response.realUri}\n$content'))
            .toString();
        if (!await stamp.exists() || await stamp.readAsString() != digest) {
          await for (final entry in dir.list(followLinks: false)) {
            final name = _paths.basename(entry.path);
            if (entry is File &&
                (name.startsWith('segment_') ||
                    name.startsWith('map_') ||
                    name.startsWith('key_'))) {
              await entry.delete();
            }
          }
          await stamp.writeAsString(digest);
        }
        return planHlsDownload(response.realUri, content);
      }
      final next = HlsPlaylist.highestVariant(content, response.realUri)?.uri;
      if (next == null) throw const FormatException('HLS 主清单没有可下载的线路');
      playlistUrl = next;
    }
    throw const FormatException('HLS 清单循环引用');
  }

  Future<int> _cacheMediaPlaylist(
    _DownloadRun run,
    Iterable<HlsAsset> assets,
    Directory cacheDir,
  ) async {
    final token = run.token;
    final pending = assets.iterator;
    final totalUnits = assets.length;
    var bytes = 0;
    var units = 0.0;

    Future<void> worker() async {
      try {
        while (!token.isCancelled && pending.moveNext()) {
          var previousCount = 0;
          var previousFraction = 0.0;
          void progress(int count, int total) {
            bytes += count - previousCount;
            previousCount = count;
            final fraction = total > 0 ? count / total : 0.0;
            units += fraction - previousFraction;
            previousFraction = fraction;
            run.report(bytes, 0, (units / totalUnits).clamp(0.0, 1.0));
          }

          final count = await _downloadHlsAsset(
            pending.current,
            cacheDir,
            token,
            onProgress: progress,
          );
          bytes += count - previousCount;
          units += 1 - previousFraction;
          run.report(bytes, 0, (units / totalUnits).clamp(0.0, 1.0));
        }
      } catch (error) {
        token.cancel(error);
        rethrow;
      }
    }

    await Future.wait([for (var i = 0; i < min(4, totalUnits); i++) worker()]);
    _throwIfCancelled(token);
    return bytes;
  }

  Future<int> _downloadHlsAsset(
    HlsAsset asset,
    Directory cacheDir,
    CancelToken cancelToken, {
    required void Function(int received, int total) onProgress,
  }) async {
    final target = File(_paths.join(cacheDir.path, asset.localName));
    final partial = File('${target.path}.part');
    final range = asset.byteRange;
    final stat = await target.stat();
    if (stat.type == FileSystemEntityType.file &&
        stat.size > 0 &&
        (range == null || stat.size == range.length)) {
      return stat.size;
    }

    final length = await _downloadBytes(
      asset.url,
      partial,
      cancelToken,
      range: range,
      onProgress: onProgress,
    );

    _throwIfCancelled(cancelToken);
    await partial.rename(target.path);

    return length;
  }

  Future<void> _completeDownload(
    DownloadTask task,
    String filePath,
    CancelToken token,
  ) async {
    if (task.kind == DownloadTaskKind.file &&
        (Platform.isAndroid || Platform.isIOS)) {
      try {
        final granted = await requestGalleryWritePermission();
        _throwIfCancelled(token);
        if (granted) {
          final result = await SaverGallery.saveFile(
            filePath: filePath,
            skipIfExists: false,
            fileName: task.filename,
            androidRelativePath: 'Movies',
          );
          if (!result.isSuccess) {
            Log.w('Download', '保存到相册失败', result.errorMessage);
          }
        }
      } catch (e) {
        Log.w('Download', 'Save to gallery failed', e);
      }
    }

    _throwIfCancelled(token);
    if (task.bgmId != null && task.episodeNumber != null) {
      try {
        final danmuList = await DanmakuController.fetchDanmaku(
          subjectId: task.bgmId!,
          episodeIndex: task.episodeNumber!,
          titles: buildSearchTitles([task.title]),
          abortTrigger: token.whenCancel.then((_) {}),
        );
        _throwIfCancelled(token);
        if (danmuList.isNotEmpty) {
          final path = '${filePath}_danmaku.json';
          await File(
            path,
          ).writeAsString(DanmakuController.encodeDanmaku(danmuList));
          task.danmakuPath = path;
        }
      } catch (e) {
        Log.w('Download', 'Danmaku fetch failed', e);
      }
    }

    _throwIfCancelled(token);
    task.completedAt = DateTime.now();
    task.status = DownloadStatus.completed;
    Log.i('Download', 'Completed ${task.title}');

    if (!_closed) onCompleted?.call(task);
  }

  String _sanitizePathPart(String value) {
    final sanitized = value
        .replaceAll(_illegalPathCharsRe, '_')
        .replaceAll(_whitespaceRe, ' ')
        .trim();
    if (sanitized.isEmpty) return 'download';
    return sanitized.length > 80 ? sanitized.substring(0, 80) : sanitized;
  }

  void _throwIfCancelled(CancelToken token) {
    if (token.isCancelled) throw token.cancelError!;
  }
}

class _DownloadRun {
  _DownloadRun(this.task);
  final DownloadTask task;
  final token = CancelToken();
  bool? deleteFiles;
  int _reportedStep = -1;

  void report(int bytes, int total, double fraction) {
    final step = task.kind == DownloadTaskKind.file && total == 0
        ? bytes ~/ (1024 * 1024)
        : (100 * fraction).round();
    if (step == _reportedStep || token.isCancelled) return;
    _reportedStep = step;
    task.progress.value = (bytes: bytes, total: total, fraction: fraction);
  }
}

class _DownloadTasksNotifier extends ValueNotifier<List<DownloadTask>> {
  _DownloadTasksNotifier(super.value);

  void changed() => notifyListeners();
}
