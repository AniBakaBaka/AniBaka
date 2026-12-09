import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:baka/instance.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Debug/profile builds echo logs to the console. Info and above share one
/// writer that drains pending lines as soon as the file is available.
abstract final class Log {
  static const _maxFileBytes = 2 << 20;
  static const _maxFiles = 5;
  static const _maxStackLines = 24;
  static const _maxBufferedChars = 1 << 20;

  /// Credentials in `key=value`, JSON and Authorization header forms.
  static final _secret = RegExp(
    r'''((?:token|authorization|password|pwd|cookie|secret)['"]?\s*[:=]\s*['"]?(?:(?:Bearer|Basic)\s+)?)[^,'"}&;\s\]]+|((?:Bearer|Basic)\s+)[\w.~+/=-]+''',
    caseSensitive: false,
  );

  static String? _dir;
  static RandomAccessFile? _file;
  static int _size = 0;
  static bool _ready = false;
  static final _pending = StringBuffer();
  static Future<void>? _writing;
  static Future<void>? _initializing;

  /// Console only; never persisted.
  static void d(String tag, Object? message) {
    if (!kReleaseMode) debugPrint('D/$tag: $message');
  }

  static void i(String tag, Object? message) => _log('I', tag, message);

  static void w(
    String tag,
    Object? message, [
    Object? error,
    StackTrace? stack,
  ]) => _log('W', tag, message, error, stack);

  static void e(
    String tag,
    Object? message, [
    Object? error,
    StackTrace? stack,
  ]) => _log('E', tag, message, error, stack);

  /// Runs [body] with uncaught errors logged; release builds silence `print`.
  static Future<void> runZoned(Future<void> Function() body) async {
    await runZonedGuarded(
      body,
      (error, stack) => e('Zone', 'Uncaught error', error, stack),
      zoneSpecification: kReleaseMode
          ? ZoneSpecification(print: (_, _, _, _) {})
          : null,
    );
  }

  static Future<void> init() => _initializing ??= _open();

  static Future<void> _open() async {
    final dir = Instances.isDesktopPlatform
        ? await Instances.desktopDataDirectory('logs')
        : await Directory(
            _join((await getApplicationSupportDirectory()).path, 'logs'),
          ).create(recursive: true);
    _dir = dir.path;
    final file = File(_join(dir.path, 'app.log'));
    _size = await file.exists() ? await file.length() : 0;
    if (_size >= _maxFileBytes) {
      await _rotate();
    } else {
      _file = await file.open(mode: FileMode.append);
    }
    _ready = true;
    final flutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      e(
        'Flutter',
        details.context?.toDescription() ?? 'Framework error',
        details.exception,
        details.stack,
      );
      flutterError?.call(details);
    };
    final platformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      e('Platform', 'Uncaught error', error, stack);
      return platformError?.call(error, stack) ?? true;
    };
    await flush();
  }

  static void _log(
    String level,
    String tag,
    Object? message, [
    Object? error,
    StackTrace? stack,
  ]) {
    final line = StringBuffer()
      ..write(DateTime.now().toIso8601String())
      ..write(' $level/$tag: ')
      ..write(message);
    if (error != null) line.write('\n  $error');
    if (stack != null) {
      var count = 0;
      for (final frame in LineSplitter.split(stack.toString())) {
        if (count++ == _maxStackLines) {
          line.write('\n  …');
          break;
        }
        line.write('\n  $frame');
      }
    }
    final text = line.toString().replaceAllMapped(
      _secret,
      (m) => '${m[1] ?? m[2]}***',
    );
    if (!kReleaseMode) debugPrint(text);
    if (!_ready && _pending.length > _maxBufferedChars) _pending.clear();
    _pending.writeln(text);
    if (_ready && _writing == null) unawaited(flush());
  }

  /// Writes buffered lines; completes after all earlier writes.
  static Future<void> flush() {
    if (!_ready || _pending.isEmpty) return _writing ?? Future.value();
    return _writing ??= Future.microtask(() async {
      while (_pending.isNotEmpty) {
        final bytes = utf8.encode(_pending.toString());
        _pending.clear();
        try {
          if (_size + bytes.length > _maxFileBytes) await _rotate();
          await _file!.writeFrom(bytes);
          _size += bytes.length;
        } catch (error) {
          if (!kReleaseMode) debugPrint('Log write failed: $error');
        }
      }
      _writing = null;
    });
  }

  /// app.log → app.1.log → … → app.{_maxFiles - 1}.log (dropped).
  static Future<void> _rotate() async {
    await _file?.close();
    for (var index = _maxFiles - 1; index > 0; index--) {
      final source = File(_join(_dir!, _fileName(index - 1)));
      if (await source.exists()) {
        await source.rename(_join(_dir!, _fileName(index)));
      }
    }
    _file = await File(_join(_dir!, 'app.log')).open(mode: FileMode.write);
    _size = 0;
  }

  static String _fileName(int index) =>
      index == 0 ? 'app.log' : 'app.$index.log';

  static String _join(String parent, String child) =>
      '$parent${Platform.pathSeparator}$child';

  static String _stamp() =>
      DateTime.now().toIso8601String().replaceAll(RegExp('[:.]'), '-');

  /// Zips the current logs, newest first, into the temporary directory.
  static Future<LogArchive> createArchive() async {
    await flush();
    final files = <File>[];
    if (_dir case final dir?) {
      for (var index = 0; index < _maxFiles; index++) {
        final file = File(_join(dir, _fileName(index)));
        if (await file.exists()) files.add(file);
      }
    }
    final temp = await Directory(
      _join((await getTemporaryDirectory()).path, 'baka_logs'),
    ).create(recursive: true);
    final name = 'baka-logs-${_stamp()}.zip';
    final file = File(_join(temp.path, name));
    final zip = ZipFileEncoder()..create(file.path);
    for (final log in files) {
      await zip.addFile(log, log.uri.pathSegments.last);
    }
    if (files.isEmpty) {
      zip.addArchiveFile(ArchiveFile.string('empty.log', 'No log files.'));
    }
    await zip.close();
    return LogArchive(file, name, files.length, await file.length());
  }

  /// Saves an archive where the user picks; null when cancelled.
  static Future<LogArchive?> exportLogs() async {
    final archive = await createArchive();
    final desktop = Instances.isDesktopPlatform;
    final path = await FilePicker.saveFile(
      dialogTitle: 'Export Baka logs',
      fileName: archive.fileName,
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      lockParentWindow: true,
      bytes: desktop ? null : await archive.file.readAsBytes(),
    );
    if (path == null) return null;
    final saved = desktop
        ? await archive.file.copy(
            path.toLowerCase().endsWith('.zip') ? path : '$path.zip',
          )
        : File(path);
    return LogArchive(
      saved,
      saved.uri.pathSegments.last,
      archive.logFileCount,
      archive.sizeBytes,
    );
  }

  static Future<ShareResult> shareLogs() async {
    final archive = await createArchive();
    return SharePlus.instance.share(
      ShareParams(
        files: [
          XFile(
            archive.file.path,
            name: archive.fileName,
            mimeType: 'application/zip',
          ),
        ],
        subject: 'Baka logs',
      ),
    );
  }
}

class LogArchive {
  const LogArchive(this.file, this.fileName, this.logFileCount, this.sizeBytes);

  final File file;
  final String fileName;
  final int logFileCount;
  final int sizeBytes;
}
