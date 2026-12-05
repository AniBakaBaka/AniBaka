import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:baka/core/app_logger.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';

/// Hive boxes and the on-disk image/temporary cache.
abstract final class AppStorage {
  static const videoProgressBoxName = 'video_progress_box';
  static const customSourcesBoxName = 'custom_sources_box';
  static const downloadTasksBoxName = 'download_tasks_box';
  static const playHistoryBoxName = 'play_history_box';
  static const collectionsBoxName = 'local_collections_box';
  static const threadCommentsBoxName = 'thread_comments_box';
  static const bgmCacheBoxName = 'bgm_cache_box';
  static const homeCacheBoxName = 'home_cache_box';

  static const boxNames = [
    videoProgressBoxName,
    customSourcesBoxName,
    downloadTasksBoxName,
    playHistoryBoxName,
    collectionsBoxName,
    threadCommentsBoxName,
    bgmCacheBoxName,
    homeCacheBoxName,
  ];

  /// Opened before the first frame; feature boxes open on first use.
  static const startupBoxes = {
    homeCacheBoxName,
    bgmCacheBoxName,
    playHistoryBoxName,
    videoProgressBoxName,
  };

  static Directory? _directory;
  static final _opening = <String, Future<void>>{};

  static Box<Map> get videoProgressBox => Hive.box<Map>(videoProgressBoxName);
  static Box<List> get customSourcesBox => Hive.box<List>(customSourcesBoxName);
  // The download box also accepts the legacy single-list entry during migration.
  static Box<dynamic> get downloadTasksBox => Hive.box(downloadTasksBoxName);
  static Box<List> get playHistoryBox => Hive.box<List>(playHistoryBoxName);
  static Box<Map> get collectionsBox => Hive.box<Map>(collectionsBoxName);
  static const threadComments = TtlCache._(
    threadCommentsBoxName,
    Duration(hours: 1),
  );
  static const bgmCache = TtlCache._(bgmCacheBoxName, Duration(days: 7));
  static const homeCache = TtlCache._(homeCacheBoxName, Duration(days: 1));

  /// [hiveDirectory] enables backups of boxes rebuilt during recovery.
  static Future<void> init({
    Directory? hiveDirectory,
    Iterable<String> boxes = boxNames,
  }) async {
    _directory = hiveDirectory;
    await Future.wait(boxes.map(open));
  }

  /// Concurrent callers share one open.
  static Future<void> open(String name) {
    if (Hive.isBoxOpen(name)) return Future.value();
    return _opening.putIfAbsent(
      name,
      () =>
          (switch (name) {
            downloadTasksBoxName => _open<dynamic>(name),
            customSourcesBoxName || playHistoryBoxName => _open<List>(name),
            _ => _open<Map>(name),
          }).whenComplete(() {
            _opening.remove(name);
          }),
    );
  }

  /// A box written with a since-removed adapter cannot be read; it is backed
  /// up and rebuilt empty rather than blocking startup.
  static Future<void> _open<T>(String name) async {
    try {
      await _openHiveBox<T>(name);
    } on HiveError catch (error) {
      if (!error.message.contains('Cannot read, unknown typeId:')) rethrow;
      final backup = await _backup(name);
      await Hive.deleteBoxFromDisk(name);
      await _openHiveBox<T>(name);
      Log.w('Storage', 'Rebuilt box $name; backup: $backup', error.message);
    }
  }

  /// Hive 2.2 also fails its internal completer when an open fails. Keep that
  /// duplicate error inside this zone and expose one catchable Future.
  static Future<void> _openHiveBox<T>(String name) {
    final result = Completer<void>();
    runZonedGuarded(
      () => Hive.openBox<T>(name).then(
        (_) {
          if (!result.isCompleted) result.complete();
        },
        onError: (Object e, StackTrace s) {
          if (!result.isCompleted) result.completeError(e, s);
        },
      ),
      (error, stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future;
  }

  static Future<String?> _backup(String name) async {
    final directory = _directory;
    if (directory == null) return null;
    final separator = Platform.pathSeparator;
    final source = File('${directory.path}$separator$name.hive');
    if (!await source.exists()) return null;
    final recovery = await Directory(
      '${directory.path}${separator}recovery',
    ).create(recursive: true);
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(
      RegExp('[:.]'),
      '-',
    );
    return (await source.copy(
      '${recovery.path}$separator$name-$stamp.hive',
    )).path;
  }

  static final _cacheSize = RequestCache<Null, int>(limit: 0);

  /// Bytes in the image and application caches, scanned off the UI isolate.
  static Future<int> getCacheSize() => _cacheSize.get(null, () async {
    final paths = await _cacheDirectories();
    return Isolate.run(() => _sizeOf(paths));
  });

  static Future<bool> clearAllCache() async {
    try {
      await CachedNetworkImageProvider.defaultCacheManager.emptyCache();
      final paths = await _cacheDirectories();
      await Isolate.run(() => _clear(paths));
      Log.i('Storage', 'Cache cleared');
      return true;
    } catch (error, stack) {
      Log.w('Storage', 'Cache clear failed', error, stack);
      return false;
    } finally {
      _cacheSize.clear();
    }
  }

  static Future<List<String>> _cacheDirectories() async {
    final paths = const LocalFileSystem().path;
    final temp = (await getTemporaryDirectory()).path;
    final images = paths.join(temp, DefaultCacheManager.key);
    final app = (await getApplicationCacheDirectory()).path;
    // The Windows temporary directory is shared system-wide; never scan or
    // clear it as a whole.
    if (paths.equals(app, temp) || paths.isWithin(app, temp)) return [images];
    return [
      images,
      if (!paths.equals(app, images) && !paths.isWithin(images, app)) app,
    ];
  }

  static Future<int> _sizeOf(List<String> paths) async {
    var total = 0;
    for (final path in paths) {
      try {
        await for (final entity in Directory(
          path,
        ).list(recursive: true, followLinks: false)) {
          if (entity is File) {
            final size = entity.statSync().size;
            if (size > 0) total += size;
          }
        }
      } on FileSystemException {
        // Missing or unreadable directory.
      }
    }
    return total;
  }

  static Future<void> _clear(List<String> paths) async {
    for (final path in paths) {
      final directory = Directory(path);
      if (!directory.existsSync()) continue;
      await for (final entity in directory.list(followLinks: false)) {
        try {
          entity.deleteSync(recursive: true);
        } on PathNotFoundException {
          // Another cache user already removed this entry.
        }
      }
    }
  }
}

/// Hive entries stored as `{data, timestamp}` and read back within [ttl].
class TtlCache {
  const TtlCache._(this._name, this.ttl);

  final String _name;
  Box<Map> get _box => Hive.box<Map>(_name);
  final Duration ttl;

  /// Unexpired data, or any data when [allowExpired] (stale-first display).
  dynamic read(String key, {bool allowExpired = false}) {
    if (_box.get(key) case {'timestamp': final int at, 'data': final data}
        when allowExpired ||
            DateTime.now().millisecondsSinceEpoch - at < ttl.inMilliseconds) {
      return data;
    }
    return null;
  }

  Future<void> write(String key, dynamic data) => _box.put(key, {
    'data': data,
    'timestamp': DateTime.now().millisecondsSinceEpoch,
  });
}

/// Bounded in-memory LRU for shared asynchronous requests.
///
/// The cached value is the Future itself, so concurrent callers share one
/// request and one parse. Failed requests are removed immediately.
final class RequestCache<K, V> {
  RequestCache({required this.limit, this.ttl, this.shouldCache})
    : assert(limit >= 0);

  /// Zero shares pending requests without retaining completed values.
  final int limit;
  final Duration? ttl;
  final bool Function(V value)? shouldCache;
  final _entries = <K, ({Future<V> future, V value, int? expiresAt})>{};
  // Capacity/TTL apply to completed values. Evicting a running request would
  // start duplicate I/O and parsing when callers outnumber cache slots.
  final Map<K, Future<V>> _pending = {};

  static final _clock = Stopwatch()..start();

  Future<V> get(K key, Future<V> Function() load, {bool refresh = false}) {
    final active = _pending[key];
    if (active != null) return active;
    final cached = refresh ? null : _fresh(key);
    if (cached != null) return cached.future;

    final result = Completer<V>();
    _pending[key] = result.future;
    Future<V> loadValue() async {
      try {
        final value = await load();
        if (identical(_pending[key], result.future)) {
          _store(key, value, result.future, ttl);
        }
        return value;
      } finally {
        if (identical(_pending[key], result.future)) _pending.remove(key);
      }
    }

    result.complete(loadValue());
    return result.future;
  }

  /// A completed, unexpired value for first-frame UI initialization.
  V? peek(K key) => _fresh(key)?.value;

  /// Stores a value computed elsewhere; [ttl] overrides the cache default.
  void put(K key, V value, {Duration? ttl}) {
    _pending.remove(key);
    _store(key, value, Future.value(value), ttl ?? this.ttl);
  }

  /// Invalidates retained/pending references; it does not cancel the loader.
  /// Existing callers still complete, but the old result cannot repopulate us.
  void remove(K key) {
    _entries.remove(key);
    _pending.remove(key);
  }

  void clear() {
    _entries.clear();
    _pending.clear();
  }

  ({Future<V> future, V value, int? expiresAt})? _fresh(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (entry.expiresAt case final at? when _clock.elapsedMicroseconds >= at) {
      return null;
    }
    _entries[key] = entry;
    return entry;
  }

  void _store(K key, V value, Future<V> future, Duration? ttl) {
    _entries.remove(key);
    if (limit == 0 || shouldCache?.call(value) == false) return;
    if (_entries.length == limit) _entries.remove(_entries.keys.first);
    _entries[key] = (
      future: future,
      value: value,
      expiresAt: ttl == null
          ? null
          : _clock.elapsedMicroseconds + ttl.inMicroseconds,
    );
  }
}
