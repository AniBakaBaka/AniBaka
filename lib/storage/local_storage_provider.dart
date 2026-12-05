import 'dart:async';
import 'dart:io';

import 'package:baka/storage/storage_provider.dart';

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
