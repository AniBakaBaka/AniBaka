import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';

class Instances {
  static const String _workspaceVersionKey = 'desktop_workspace_version';
  static const int _workspaceVersion = 1;

  static final navigatorKey = GlobalKey<NavigatorState>();
  static Directory? _documentsDirectory;

  static late SharedPreferences sp;

  static String appVersion = '0.0.0';

  static bool isTV = false;

  @visibleForTesting
  static bool? desktopPlatformOverride;

  static bool get isDesktopPlatform =>
      desktopPlatformOverride ?? (Platform.isWindows || Platform.isMacOS);

  static Future<void> init() async {
    final preferences = SharedPreferences.getInstance();
    final version = PackageInfo.fromPlatform().then(
      (info) => info.version,
      onError: (Object _, StackTrace _) => '0.0.0',
    );

    sp = await preferences;
    appVersion = await version;
  }

  static Future<Directory> desktopDataDirectory(String child) async {
    final documents = _documentsDirectory ??=
        await getApplicationDocumentsDirectory();
    return Directory.fromUri(
      documents.uri.resolve('baka/$child'),
    ).create(recursive: true);
  }

  static Future<Directory> desktopHiveDirectory(
    List<String> legacyBoxes,
  ) async {
    final hive = await desktopDataDirectory('hive');
    if (sp.getInt(_workspaceVersionKey) == _workspaceVersion) return hive;
    final rootDir = hive.parent;
    final documentsDir = rootDir.parent;
    final separator = Platform.pathSeparator;
    final movedDirectories = await Future.wait([
      _moveLegacyDirectory(
        Directory('${documentsDir.path}$separator.cookies'),
        '${rootDir.path}${separator}cookies',
      ),
      _moveLegacyDirectory(
        Directory('${documentsDir.path}${separator}shaders'),
        '${rootDir.path}${separator}shaders',
      ),
    ]);
    await Future.wait(
      legacyBoxes.map((name) async {
        final target = File.fromUri(hive.uri.resolve('$name.hive'));
        if (await target.exists() ||
            await File.fromUri(hive.uri.resolve('$name.hivec')).exists()) {
          return;
        }
        // Hive prefers .hive, then recovers .hivec after interrupted compaction.
        // Let a failed rename surface before opening an empty replacement box.
        for (final extension in const ['hive', 'hivec']) {
          final source = File.fromUri(
            documentsDir.uri.resolve('$name.$extension'),
          );
          if (await source.exists()) {
            await source.rename(target.path);
            break;
          }
        }
      }),
    );
    if (movedDirectories.every((moved) => moved)) {
      await sp.setInt(_workspaceVersionKey, _workspaceVersion);
    }
    return hive;
  }

  static Future<bool> _moveLegacyDirectory(
    Directory source,
    String targetPath,
  ) async {
    if (!await source.exists() ||
        await FileSystemEntity.type(targetPath) !=
            FileSystemEntityType.notFound) {
      return true;
    }

    try {
      await source.rename(targetPath);
      return true;
    } on FileSystemException {
      return false;
    }
  }
}

extension ScreenUtils on BuildContext {
  bool get isTablet => MediaQuery.sizeOf(this).shortestSide >= 600;
}
