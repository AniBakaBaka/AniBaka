import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'runtime_package.dart';

/// Runtime DLL directory. Older installations remain usable without their tools.
class DlssRuntime {
  const DlssRuntime(this.directory);
  static const _settingsKey = 'dlss5_runtime_directory';
  final String directory;
  static const _dlls = {
    'nvngx_dlssnr.dll',
    'nvngx_dlss.dll',
    'nvngx.dll_dlssnr.dll',
  };
  static const _package = RuntimePackage(
    'DLSS 运行库',
    'https://github.com/DaniilSokolyuk/video2dlssnr/releases/download/v1.4.1/video2dlssnr_release.zip',
    247433416,
    'cf1e01b3715b5ee75708744a5d5e6a4f2a96b5504834dd854b4c06388f230ccf',
  );

  static DlssRuntime load(SharedPreferences preferences) =>
      DlssRuntime(preferences.getString(_settingsKey) ?? '');

  Future<void> save(SharedPreferences preferences) =>
      preferences.setString(_settingsKey, directory);
  Future<bool> isAvailable() async {
    if (!Platform.isWindows || directory.isEmpty) return false;
    for (final name in _dlls) {
      if (!await File(p.join(directory, name)).exists()) {
        return false;
      }
    }
    return true;
  }

  static Future<DlssRuntime> install(
    Directory directory,
    CancelToken cancel,
    void Function(String) onStatus,
  ) async {
    if (!Platform.isWindows) throw StateError('自动配置仅支持 Windows');
    if (cancel.isCancelled) throw cancel.cancelError!;
    await directory.create(recursive: true);
    final root = await directory.resolveSymbolicLinks();
    final dio = RuntimePackage.createClient();
    Directory? staging;
    try {
      staging = await Directory(root).createTemp('.install-');
      final archive = File('${staging.path}/runtime.zip');
      await _package.download(
        dio,
        archive,
        cancel,
        (percent) => onStatus('下载 DLSS 运行库：$percent%'),
      );
      onStatus('正在解压 DLSS 运行库…');
      await compute(extractDlssRuntimeArchive, (
        archive.path,
        '${staging.path}/package-0',
      ));
      if (cancel.isCancelled) throw cancel.cancelError!;
      await archive.delete();
      const relative = 'package-0/out';
      if (!await DlssRuntime('${staging.path}/$relative').isAvailable()) {
        throw StateError('增强包缺少 DLSS 神经渲染、超分辨率或转接运行库');
      }
      await File('${staging.path}/installation.json').writeAsString(
        jsonEncode({
          'installedAt': DateTime.now().toUtc().toIso8601String(),
          'packages': [
            {
              'url': _package.url,
              'sha256': _package.sha256sum,
              'bytes': _package.bytes,
            },
          ],
          'runtime': relative,
        }),
      );
      if (cancel.isCancelled) throw cancel.cancelError!;
      final suffix = p.basename(staging.path).substring('.install-'.length);
      staging = await staging.rename('$root/video2dlssnr-1.4.1-$suffix');
      if (cancel.isCancelled) throw cancel.cancelError!;
      final runtime = DlssRuntime('${staging.path}/$relative');
      staging = null;
      return runtime;
    } finally {
      dio.close(force: true);
      if (staging != null) {
        final path = await staging.resolveSymbolicLinks();
        if (p.equals(p.dirname(path), root)) {
          await Directory(path).delete(recursive: true);
        }
      }
    }
  }
}

@visibleForTesting
void extractDlssRuntimeArchive((String, String) paths) {
  final input = InputFileStream(paths.$1);
  final directory = Directory(paths.$2);
  final seen = <String>{};
  var totalBytes = 0;
  try {
    directory.createSync(recursive: true);
    final archive = ZipDecoder().decodeStream(input);
    if (archive.length > 10000) throw const FormatException('压缩包文件过多');
    for (final entry in archive) {
      final relative = entry.name.replaceAll('\\', '/');
      final parts = relative.split('/');
      if (entry.isDirectory && parts.last.isEmpty) parts.removeLast();
      if (parts.isEmpty ||
          entry.isSymbolicLink ||
          parts.any(
            (part) =>
                part.isEmpty ||
                part == '.' ||
                part == '..' ||
                RegExp(r'[<>:"|?*\x00-\x1f]').hasMatch(part) ||
                part.endsWith('.') ||
                part.endsWith(' ') ||
                RegExp(
                  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
                  caseSensitive: false,
                ).hasMatch(part),
          )) {
        throw FormatException('压缩包包含无效路径：${entry.name}');
      }
      if (!seen.add(parts.join('/').toLowerCase())) {
        throw FormatException('压缩包包含重复路径：${entry.name}');
      }
      totalBytes += entry.size;
      if (entry.size < 0 || totalBytes > 2 * 1024 * 1024 * 1024) {
        throw const FormatException('压缩包解压体积超出限制');
      }
      final name = parts.last.toLowerCase();
      if (entry.isDirectory ||
          (!DlssRuntime._dlls.contains(name) &&
              !name.startsWith('license') &&
              !name.startsWith('notice') &&
              !name.startsWith('readme'))) {
        continue;
      }
      final target = p.joinAll([directory.path, ...parts]);
      File(target).parent.createSync(recursive: true);
      final output = OutputFileStream(target);
      try {
        entry.writeContent(output);
      } finally {
        output.closeSync();
      }
    }
  } finally {
    input.closeSync();
  }
}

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
            p.basename(entry.path).startsWith(_version) &&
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
      final suffix = p.basename(staging.path);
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
