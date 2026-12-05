import 'dart:io';

import 'package:baka/app/navigation.dart';
import 'package:baka/pages/media_library/storage_browser_page.dart';
import 'package:baka/pages/media_library/storage_config_page.dart';
import 'package:baka/storage/local_storage_provider.dart';
import 'package:baka/storage/storage_config.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/storage/webdav_storage_provider.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/dialog/input_dialog.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:permission_handler/permission_handler.dart';

/// 媒体库主页：展示所有存储源
class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({super.key});

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  late Future<Box<dynamic>> _storage = openStorageConfigs();

  Future<bool> _allowLocalAccess() async {
    if (!Platform.isAndroid) return true;
    final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    final permission = sdk >= 33 ? Permission.videos : Permission.storage;
    if ((await permission.request()).isGranted) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('需要视频访问权限才能读取本地媒体文件'),
          action: SnackBarAction(label: '去开启', onPressed: openAppSettings),
        ),
      );
    }
    return false;
  }

  Future<void> _open(StorageConfig config) async {
    try {
      if (config.type == StorageProviderType.local &&
          !await _allowLocalAccess()) {
        return;
      }
      if (!mounted) return;
      final provider = switch (config.type) {
        StorageProviderType.local => LocalStorageProvider(
          rootPath: config.path,
          displayName: config.name,
        ),
        StorageProviderType.webdav => WebDavStorageProvider(config),
        StorageProviderType.smb => throw UnsupportedError('SMB 暂不支持'),
      };
      await NavigationService.push<void>(
        context,
        StorageBrowserPage(provider: provider),
      );
    } catch (error) {
      if (mounted) showSnackBar('打开失败：$error', isError: true);
    }
  }

  Future<void> _configure(
    Box box,
    StorageProviderType type, {
    int? key,
    StorageConfig? existing,
  }) async {
    try {
      final StorageConfig? config;
      if (type == StorageProviderType.local) {
        if (!await _allowLocalAccess() || !mounted) return;
        final path = await FilePicker.getDirectoryPath();
        if (path == null) return;
        final name = StoragePath.name(path);
        config = StorageConfig(
          name: name.isEmpty ? path : name,
          type: type,
          path: path,
        );
      } else {
        config = await NavigationService.push<StorageConfig>(
          context,
          StorageConfigPage(existingConfig: existing),
        );
        if (config == null) return;
      }
      if (key == null) {
        await box.add(config.toJson());
      } else if (box.containsKey(key)) {
        await box.put(key, config.toJson());
      }
    } catch (error) {
      if (mounted) showSnackBar('保存存储源失败：$error', isError: true);
    }
  }

  Future<void> _delete(Box box, int key, String name) async {
    if (!await showAppConfirmDialog(
      context,
      title: '删除存储源',
      content: '确定删除「$name」吗？',
      confirmText: '删除',
      isDestructive: true,
    )) {
      return;
    }
    try {
      await box.delete(key);
    } catch (error) {
      if (mounted) showSnackBar('删除失败：$error', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Box>(
    future: _storage,
    builder: (context, snapshot) {
      final box = snapshot.data;
      return Scaffold(
        appBar: AppBar(
          title: const Text('媒体库'),
          actions: [
            PopupMenuButton<StorageProviderType>(
              icon: const Icon(Icons.add_rounded),
              tooltip: '添加存储源',
              enabled: box != null,
              onSelected: (type) => _configure(box!, type),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: StorageProviderType.local,
                  child: Text('本地文件夹'),
                ),
                PopupMenuItem(
                  value: StorageProviderType.webdav,
                  child: Text('WebDAV 服务器'),
                ),
              ],
            ),
          ],
        ),
        body: snapshot.hasError
            ? Center(
                child: TextButton(
                  onPressed: () =>
                      setState(() => _storage = openStorageConfigs()),
                  child: Text('存储源读取失败，点击重试\n${snapshot.error}'),
                ),
              )
            : box == null
            ? const Center(child: CircularProgressIndicator())
            : ValueListenableBuilder<Box>(
                valueListenable: box.listenable(),
                builder: (context, box, _) {
                  if (box.isEmpty) return _buildEmptyState(Theme.of(context));
                  return ListView.builder(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    itemCount: box.length,
                    itemBuilder: (context, index) {
                      final key = box.keyAt(index) as int;
                      final config = StorageConfig.fromJson(
                        box.get(key) as Map,
                      );
                      return _StorageTile(
                        config: config,
                        onTap: () => _open(config),
                        onEdit: () => _configure(
                          box,
                          config.type,
                          key: key,
                          existing: config,
                        ),
                        onDelete: () => _delete(box, key, config.name),
                      );
                    },
                  );
                },
              ),
      );
    },
  );

  Widget _buildEmptyState(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.folder_open_rounded,
            size: 64,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
          ),
          const SizedBox(height: 16),
          Text(
            '还没有添加存储源',
            style: TextStyle(
              fontSize: 15,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '点击右上角 + 添加本地文件夹或 WebDAV 服务器',
            style: TextStyle(
              fontSize: 13,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }
}

class _StorageTile extends StatelessWidget {
  final StorageConfig config;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _StorageTile({
    required this.config,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  IconData get _icon {
    switch (config.type) {
      case StorageProviderType.local:
        return Icons.folder_rounded;
      case StorageProviderType.webdav:
        return Icons.cloud_rounded;
      case StorageProviderType.smb:
        return Icons.lan_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      onTap: onTap,
      leading: Icon(_icon, color: theme.colorScheme.primary, size: 28),
      title: Text(
        config.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        config.path,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: PopupMenuButton<String>(
        icon: Icon(
          Icons.more_vert_rounded,
          size: 20,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        onSelected: (value) {
          if (value == 'edit') onEdit();
          if (value == 'delete') onDelete();
        },
        itemBuilder: (_) => [
          if (config.type == StorageProviderType.webdav)
            const PopupMenuItem(value: 'edit', child: Text('编辑')),
          PopupMenuItem(
            value: 'delete',
            child: Text('删除', style: TextStyle(color: theme.colorScheme.error)),
          ),
        ],
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }
}
