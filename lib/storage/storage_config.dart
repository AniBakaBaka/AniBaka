import 'dart:convert';

import 'package:baka/core/app_logger.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:hive/hive.dart';

class StorageConfig {
  const StorageConfig({
    required this.name,
    required this.type,
    required this.path,
    this.username = '',
    this.password = '',
    this.rootPath = '/',
  });

  final String name, path, username, password, rootPath;
  final StorageProviderType type;

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type.index,
    'path': path,
    if (type == StorageProviderType.webdav) ...{
      'username': username,
      'password': password,
      'rootPath': rootPath,
    },
  };

  factory StorageConfig.fromJson(Map json) => StorageConfig(
    name: json['name'] as String,
    type: StorageProviderType.values[json['type'] as int],
    path: json['path'] as String,
    username: json['username'] as String? ?? '',
    password: json['password'] as String? ?? '',
    rootPath: json['rootPath'] as String? ?? '/',
  );
}

Future<Box<dynamic>>? _opening;

Future<Box<dynamic>> openStorageConfigs() =>
    _opening ??= _openStorageConfigs().whenComplete(() => _opening = null);

Future<Box<dynamic>> _openStorageConfigs() async {
  final box = await Hive.openBox<dynamic>('storage_configs');
  final legacy = box.get('configs');
  if (legacy != null) {
    final rows = (legacy is String ? jsonDecode(legacy) : legacy) as List;
    final records = <int, Map>{};
    for (final (index, row) in rows.indexed) {
      try {
        records[index] = StorageConfig.fromJson(row as Map).toJson();
      } catch (error) {
        Log.w('Storage', 'Invalid legacy storage config at $index: $error');
      }
    }
    // Stable keys preserve order and make an interrupted migration repeatable.
    await box.putAll(records);
    await box.delete('configs');
  }
  return box;
}
