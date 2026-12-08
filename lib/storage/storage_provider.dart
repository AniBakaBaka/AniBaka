import 'dart:async';
import 'dart:io';

class StorageItem {
  StorageItem({
    required this.name,
    required this.path,
    this.isDirectory = false,
    this.size,
    this.modified,
  }) : _sortName = name.toLowerCase();

  final String name;

  /// Local filesystem path or a playback-ready WebDAV URL.
  final String path;
  final bool isDirectory;
  final int? size;
  final DateTime? modified;
  final String _sortName;

  static const _videoExtensions = {
    '.mp4',
    '.mkv',
    '.avi',
    '.flv',
    '.wmv',
    '.mov',
    '.webm',
    '.m4v',
    '.ts',
    '.rmvb',
    '.rm',
    '.3gp',
    '.mpg',
    '.mpeg',
  };

  static bool isVideoName(String name) {
    final dot = name.lastIndexOf('.');
    return dot >= 0 &&
        _videoExtensions.contains(name.substring(dot).toLowerCase());
  }
}

class StorageDirectory {
  StorageDirectory(this.items, {required this.hasOtherFiles}) {
    items.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a._sortName.compareTo(b._sortName);
    });
  }

  final List<StorageItem> items;
  final bool hasOtherFiles;
}

enum StorageProviderType { local, webdav, smb }

abstract class StorageProvider {
  String get displayName;
  String get rootPath;
  Map<String, String>? get httpHeaders => null;

  /// A browser owns its provider. A new read supersedes the previous one.
  Future<StorageDirectory> listDirectory(String path);
  void dispose() {}
}

class LocalStorageProvider extends StorageProvider {
  LocalStorageProvider({required this.rootPath, required this.displayName});

  @override
  final String displayName;
  @override
  final String rootPath;
  StreamIterator<FileSystemEntity>? _scan;

  @override
  Future<StorageDirectory> listDirectory(String path) async {
    _scan?.cancel();
    final scan = _scan = StreamIterator(
      Directory(path).list(followLinks: false),
    );
    final items = <StorageItem>[];
    var hasOtherFiles = false;
    try {
      while (await scan.moveNext()) {
        final entity = scan.current;
        final name = StoragePath.name(entity.path);
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          items.add(
            StorageItem(name: name, path: entity.path, isDirectory: true),
          );
        } else if (StorageItem.isVideoName(name)) {
          final stat = await entity.stat();
          items.add(
            StorageItem(
              name: name,
              path: entity.path,
              size: stat.size,
              modified: stat.modified,
            ),
          );
        } else {
          hasOtherFiles = true;
        }
      }
      if (_scan != scan) throw StateError('目录扫描已取消');
      return StorageDirectory(items, hasOtherFiles: hasOtherFiles);
    } finally {
      if (_scan == scan) _scan = null;
      await scan.cancel();
    }
  }

  @override
  void dispose() {
    _scan?.cancel();
    _scan = null;
  }
}

abstract final class StoragePath {
  static String name(String path) {
    var end = path.length;
    while (end > 0 && _isSeparator(path.codeUnitAt(end - 1))) {
      end--;
    }
    if (end == 0) return '';

    var start = end - 1;
    while (start >= 0 && !_isSeparator(path.codeUnitAt(start))) {
      start--;
    }
    return path.substring(start + 1, end);
  }

  static bool _isSeparator(int codeUnit) =>
      codeUnit == 0x2f || (Platform.isWindows && codeUnit == 0x5c);
}
