import 'dart:io';

import 'package:dio/dio.dart';

import 'runtime_package.dart';

/// A pinned, official NVIDIA runtime; never replaces the NR/SR toolchain.
class DlssFrameGenerationRuntime {
  // Keep only the current installation, including after its staging rename.
  static Directory? _lastDirectory;
  static const _revision = '374959484e79a640feaba44c93ac8cfb0a03f5b5';
  static const _version = '310.9.1-37495948-';
  static const _source =
      'https://raw.githubusercontent.com/NVIDIA/DLSS/$_revision';
  static const _files = [
    RuntimePackage(
      'nvngx_dlssg.dll',
      '$_source/lib/Windows_x86_64/rel/nvngx_dlssg.dll',
      7460976,
      'ff6e90eb78b827927dff5b4ecc6b1c870c2e9bca29ed9f48c7d348cc9e170b82',
    ),
    RuntimePackage(
      'LICENSE.txt',
      '$_source/LICENSE.txt',
      26620,
      'd4216e39ebef5f9b50a6712ebb37beeb5379862a67733a9999c651f21592aaf0',
    ),
  ];

  static void _check(CancelToken cancel) {
    if (cancel.isCancelled) throw cancel.cancelError!;
  }

  static Future<bool> _valid(Directory directory, CancelToken cancel) async {
    for (final file in _files) {
      if (!await file.isInstalled(
        File('${directory.path}/${file.name}'),
        cancel,
      )) {
        return false;
      }
    }
    _check(cancel);
    _lastDirectory = directory;
    return true;
  }

  static Future<Directory> ensure({
    required Directory directory,
    required CancelToken cancel,
    required void Function(String) onProgress,
    bool allowDownload = true,
  }) async {
    if (!Platform.isWindows) throw StateError('NVIDIA 帧生成仅支持 Windows');
    _check(cancel);
    directory = directory.absolute;
    onProgress('正在校验 NVIDIA 帧生成运行库…');
    final cached = _lastDirectory;
    if (cached?.parent.uri == directory.uri && await _valid(cached!, cancel)) {
      return cached;
    }
    if (await directory.exists()) {
      await for (final entry in directory.list(followLinks: false)) {
        _check(cancel);
        if (entry is Directory &&
            entry.uri != cached?.uri &&
            entry.uri.pathSegments
                .where((name) => name.isNotEmpty)
                .last
                .startsWith(_version) &&
            await _valid(entry, cancel)) {
          return entry;
        }
      }
    }
    _check(cancel);
    if (!allowDownload) throw StateError('帧生成运行库缺失或校验失败，请在实验室重新开启并配置');
    await directory.create(recursive: true);
    Directory? staging;
    final dio = RuntimePackage.createClient();
    try {
      staging = await directory.createTemp('.fg-');
      for (final entry in _files) {
        final file = File('${staging.path}/${entry.name}');
        await entry.download(
          dio,
          file,
          cancel,
          (percent) => onProgress('下载 NVIDIA 帧生成 ${entry.name}：$percent%'),
        );
      }
      _check(cancel);
      final suffix = staging.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final installed = await staging.rename(
        '${directory.path}/$_version$suffix',
      );
      _lastDirectory = installed;
      staging = null;
      return installed;
    } finally {
      dio.close(force: true);
      // Only this operation's two known files and its empty temporary directory.
      // Completed installations and an existing player's libraries stay intact.
      if (staging != null) {
        for (final entry in _files) {
          final file = File('${staging.path}/${entry.name}');
          try {
            if (await file.exists()) await file.delete();
          } on FileSystemException {
            /* Retry on next install. */
          }
        }
        try {
          await staging.delete();
        } on FileSystemException {
          /* Preserve unknown contents. */
        }
      }
    }
  }
}
