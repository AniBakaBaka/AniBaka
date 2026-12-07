import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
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
      if (!await File('$directory${Platform.pathSeparator}$name').exists()) {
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
      final suffix = staging.path.substring(
        staging.parent.path.length + 1 + '.install-'.length,
      );
      staging = await staging.rename('$root/video2dlssnr-1.4.1-$suffix');
      if (cancel.isCancelled) throw cancel.cancelError!;
      final runtime = DlssRuntime('${staging.path}/$relative');
      staging = null;
      return runtime;
    } finally {
      dio.close(force: true);
      if (staging != null) {
        final path = await staging.resolveSymbolicLinks();
        if (Directory(path).parent.path.toLowerCase() == root.toLowerCase()) {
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
      final target =
          '${directory.path}${Platform.pathSeparator}${parts.join(Platform.pathSeparator)}';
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
