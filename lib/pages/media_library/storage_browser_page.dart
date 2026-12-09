import 'package:baka/app/navigation.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class StorageBrowserPage extends StatefulWidget {
  const StorageBrowserPage({required this.provider, super.key});
  final StorageProvider provider;

  @override
  State<StorageBrowserPage> createState() => _StorageBrowserPageState();
}

class _StorageBrowserPageState extends State<StorageBrowserPage> {
  late final _folders = [
    (path: widget.provider.rootPath, name: widget.provider.displayName),
  ];
  Future<StorageDirectory>? _listing;

  @override
  void dispose() {
    widget.provider.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _listing = null);

  void _open(StorageItem item) {
    HapticFeedback.lightImpact();
    if (item.isDirectory) {
      _folders.add((path: item.path, name: item.name));
      _reload();
      return;
    }
    final request = PlaybackRequest(
      source: '_local',
      httpHeaders: widget.provider.httpHeaders,
      metadata: {
        'title': widget.provider.displayName,
        'episodeTitle': item.name,
        'localFilePath': item.path,
        'id': 0,
      },
    );
    NavigationService.toPlayback(context, request, autoMatch: false);
  }

  @override
  Widget build(BuildContext context) {
    final listing = _listing ??= widget.provider.listDirectory(
      _folders.last.path,
    );
    return PopScope(
      canPop: _folders.length == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _folders.length > 1) {
          _folders.removeLast();
          _reload();
        }
      },
      child: FutureBuilder<StorageDirectory>(
        // FutureBuilder 默认会在等待期间保留上一个目录的快照。
        key: ObjectKey(listing),
        future: listing,
        builder: (context, snapshot) => Scaffold(
          appBar: AppBar(
            title: Text(_folders.last.name),
            leading: BackButton(onPressed: () => Navigator.maybePop(context)),
            actions: [
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新',
                onPressed: snapshot.connectionState == ConnectionState.done
                    ? _reload
                    : null,
              ),
            ],
          ),
          body: _buildListing(snapshot),
        ),
      ),
    );
  }

  Widget _buildListing(AsyncSnapshot<StorageDirectory> snapshot) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    if (snapshot.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${snapshot.error}', textAlign: TextAlign.center),
              TextButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final directory = snapshot.requireData;
    if (directory.items.isEmpty) {
      return Center(
        child: Text(directory.hasOtherFiles ? '没有可播放的媒体文件' : '此目录为空'),
      );
    }
    return ListView.builder(
      key: PageStorageKey(_folders.last.path),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: directory.items.length,
      itemBuilder: (context, index) {
        final item = directory.items[index];
        return _ListItemTile(item: item, onTap: () => _open(item));
      },
    );
  }
}

class _ListItemTile extends StatelessWidget {
  final StorageItem item;
  final VoidCallback onTap;

  const _ListItemTile({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(
        item.isDirectory ? Icons.folder_rounded : Icons.movie_rounded,
        size: 32,
        color: item.isDirectory
            ? const Color(0xFFFFA726)
            : const Color(0xFF42A5F5),
      ),
      title: Text(
        item.name,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: !item.isDirectory
          ? Text(
              [
                if (item.size case final bytes?) formatBytes(bytes),
                if (item.modified case final date?)
                  formatDate(date.toLocal().toIso8601String()),
              ].join(' · '),
              style: TextStyle(
                fontSize: 12,
                color: theme.textTheme.bodyMedium?.color?.withValues(
                  alpha: 0.4,
                ),
              ),
            )
          : null,
      trailing: item.isDirectory
          ? Icon(
              Icons.chevron_right_rounded,
              color: theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.3),
            )
          : null,
      onTap: onTap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    );
  }
}
