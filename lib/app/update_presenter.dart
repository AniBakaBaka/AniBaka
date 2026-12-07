import 'dart:io';
import 'dart:math' as math;

import 'package:baka/api/post.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/update_info.dart';
import 'package:baka/widgets/dialog/update_dialog.dart';

bool _isVersionNewer(String remote, String local) {
  if (remote == local) return false;
  final latest = remote.split('.');
  final installed = local.split('.');
  for (var i = 0; i < math.max(latest.length, installed.length); i++) {
    final r = i < latest.length ? int.tryParse(latest[i]) ?? 0 : 0;
    final l = i < installed.length ? int.tryParse(installed[i]) ?? 0 : 0;
    if (r != l) return r > l;
  }
  return false;
}

abstract final class VersionService {
  static Future<UpdateInfo> checkUpdateInfo() async {
    final localVersion = Instances.appVersion;
    try {
      final manifest = await apiTransport.getJson<Map<String, dynamic>>(
        'https://version.anibaka.com/manifest.json',
        timeout: const Duration(seconds: 8),
        notifyOnError: false,
      );
      if (manifest case {'app_update': {'platforms': final Map platforms}}) {
        final config = platforms[Platform.operatingSystem];
        if (config == null) {
          return UpdateInfo(hasUpdate: false, latestVersion: localVersion);
        }
        if (config case {
          'latest_version': final String latest,
          'force': final bool force,
          'changelog': final String changelog,
          'download_url': final String url,
        }) {
          final newer = _isVersionNewer(latest, localVersion);
          return UpdateInfo(
            hasUpdate: newer,
            forceUpdate: newer && force,
            latestVersion: latest,
            changelog: changelog,
            downloadUrl: url,
          );
        }
      }
      throw const FormatException('版本清单缺少平台更新配置');
    } catch (error) {
      if (!isTransientApiFailure(error) &&
          error is! FormatException &&
          !(error is ApiException && error.statusCode == 404))
        rethrow;
    }

    const repo = 'AniBakaBaka/AniBaka';
    final release = await apiTransport.getJson<Map<String, dynamic>>(
      'https://api.github.com/repos/$repo/releases/latest',
      timeout: const Duration(seconds: 12),
      notifyOnError: false,
    );
    final tag = release['tag_name'];
    final match = tag is String
        ? RegExp(r'^v?(\d+(?:\.\d+)+)(?:\+[\w.-]+)?$').firstMatch(tag)
        : null;
    if (match == null || release['assets'] is! List) {
      throw const FormatException('无法识别官方发布版本');
    }
    final available = (release['assets'] as List).whereType<Map>().any(
      (asset) =>
          asset['name'] is String &&
          (asset['name'] as String).contains('-${Platform.operatingSystem}-'),
    );
    if (!available) {
      return UpdateInfo(hasUpdate: false, latestVersion: localVersion);
    }
    final latestVersion = match[1]!;
    return UpdateInfo(
      hasUpdate: _isVersionNewer(latestVersion, localVersion),
      latestVersion: latestVersion,
      downloadUrl:
          'https://github.com/$repo/releases/tag/${Uri.encodeComponent(tag as String)}',
      openExternally: true,
    );
  }

  static Future<void> checkAndShowUpdate() async {
    final origin = host;
    final (update, announcement) = await (
      checkUpdateInfo().onError<Object>((error, stack) {
        Log.w('Update', '版本检查失败', error, stack);
        return UpdateInfo(
          hasUpdate: false,
          latestVersion: Instances.appVersion,
        );
      }),
      getPostDetail(1)
          .then((post) => post['content'] as String? ?? '')
          .onError<Object>((error, stack) {
            Log.w('Update', '公告获取失败', error, stack);
            return '';
          }),
    ).wait;
    final id = 'announcement_$origin';
    final content =
        origin == host &&
            announcement.isNotEmpty &&
            !contentVisibility.isDismissed(id, announcement)
        ? announcement
        : '';
    if (!update.hasUpdate && content.isEmpty) return;
    final shown = await showAnnouncementDialog(
      content: content,
      updateInfo: update,
    );
    if (shown && content.isNotEmpty) {
      await contentVisibility.dismiss(id, content);
    }
  }
}
