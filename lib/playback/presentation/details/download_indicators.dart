import 'package:flutter/material.dart';

import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/models/download_task.dart';
import 'package:baka/services/torrent/torrent_engine.dart';
import 'package:baka/services/torrent/torrent_service.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';

class ActiveDownloadIndicator extends StatefulWidget {
  final String taskIdPrefix;

  const ActiveDownloadIndicator({required this.taskIdPrefix, super.key});

  @override
  State<ActiveDownloadIndicator> createState() =>
      _ActiveDownloadIndicatorState();
}

class _ActiveDownloadIndicatorState extends State<ActiveDownloadIndicator> {
  late final _downloads = AppScope.of(context).downloads;

  @override
  void initState() {
    super.initState();
    _downloads.init();
  }

  @override
  Widget build(
    BuildContext context,
  ) => ValueSelector<List<DownloadTask>, (DownloadTask?, int)>(
    valueListenable: _downloads.tasksListenable,
    select: (tasks) {
      DownloadTask? current;
      var count = 0;
      for (final task in tasks) {
        if (task.status == DownloadStatus.completed ||
            !task.id.startsWith(widget.taskIdPrefix)) {
          continue;
        }
        if (current == null || task.status == DownloadStatus.downloading) {
          current = task;
        }
        count++;
      }
      return (current, count);
    },
    builder: (context, selection) {
      final (task, count) = selection;
      if (task == null) return const SizedBox.shrink();
      final colors = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Material(
          color: colors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          child: ListTile(
            onTap: () => NavigationService.toDownloads(context),
            leading: Icon(Icons.download_rounded, color: colors.primary),
            title: Text(
              task.subtitle ?? task.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text('$count 个任务'),
            subtitle: ValueListenableBuilder<DownloadProgress>(
              valueListenable: task.progress,
              child: ValueListenableBuilder<DownloadStatus>(
                valueListenable: task.statusNotifier,
                builder: (_, status, _) => Text(status.label),
              ),
              builder: (context, progress, status) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(value: progress.fraction),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      status!,
                      Text(
                        task.kind == DownloadTaskKind.file &&
                                progress.total == 0
                            ? formatBytes(progress.bytes)
                            : '${(progress.fraction * 100).toStringAsFixed(0)}%',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class BtProgressIndicator extends StatelessWidget {
  const BtProgressIndicator({
    required this.torrent,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 12),
    super.key,
  });
  final TorrentService torrent;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TorrentStats?>(
      valueListenable: torrent.statsNotifier,
      builder: (context, stats, _) {
        if (stats == null) {
          return const SizedBox.shrink();
        }
        return _buildIndicator(context, stats);
      },
    );
  }

  Widget _buildIndicator(BuildContext context, TorrentStats stats) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final bodyColor = theme.textTheme.bodyMedium?.color;
    const readyColor = Color(0xFF34C759);

    final String stateText;
    final Color stateColor;
    switch (stats.state) {
      case TorrentState.resolving:
        stateText = '解析中';
        stateColor = theme.colorScheme.secondary;
      case TorrentState.connecting:
        stateText = '连接 Peers';
        stateColor = theme.colorScheme.secondary;
      case TorrentState.downloading:
        stateText = '${(stats.progress * 100).toStringAsFixed(1)}%';
        stateColor = primary;
      case TorrentState.seeding:
        stateText = '做种中';
        stateColor = readyColor;
      case TorrentState.error:
        stateText = stats.errorMessage ?? '错误';
        stateColor = theme.colorScheme.error;
      case TorrentState.idle:
        return const SizedBox.shrink();
    }

    final readyToPlay = stats.readyToPlay;
    final speed = stats.downloadSpeed;
    final uploadSpeed = stats.uploadSpeed;
    final uploadedBytes = stats.uploadedBytes;
    final peers = stats.peers;
    final total = stats.totalBytes;
    final contiguous = stats.contiguousBytes;
    final required = stats.bufferRequiredBytes;
    final remaining = (required - contiguous).clamp(0, required);

    return Padding(
      padding: padding,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: stateColor.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: stateColor.withValues(alpha: 0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'BT $stateText',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: stateColor,
                  ),
                ),
                if (speed > 0 || uploadSpeed > 0) ...[
                  Text(
                    '↓ ${formatBytesPerSecond(speed)}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: primary,
                    ),
                  ),
                  Text(
                    '↑ ${formatBytesPerSecond(uploadSpeed)}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.orange,
                    ),
                  ),
                ],
                if (stats.state != TorrentState.error)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: readyToPlay
                          ? readyColor.withValues(alpha: 0.1)
                          : bodyColor?.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      readyToPlay ? '可播放' : '缓冲中',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: readyToPlay
                            ? readyColor
                            : bodyColor?.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                if (peers > 0) ...[
                  Text(
                    '$peers peers',
                    style: TextStyle(
                      fontSize: 10,
                      color: bodyColor?.withValues(alpha: 0.4),
                    ),
                  ),
                ],
                if (uploadedBytes > 0) ...[
                  Text(
                    '↑${formatBytes(uploadedBytes)}',
                    style: TextStyle(
                      fontSize: 10,
                      color: Colors.orange.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value:
                    stats.state == TorrentState.resolving ||
                        stats.state == TorrentState.connecting
                    ? null
                    : stats.progress.clamp(0.0, 1.0),
                minHeight: 3,
                backgroundColor: stateColor.withValues(alpha: 0.1),
                valueColor: AlwaysStoppedAnimation<Color>(stateColor),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                if (stats.state != TorrentState.error && total > 0)
                  Text(
                    readyToPlay
                        ? '缓冲 ${formatBytes(contiguous)}/${formatBytes(required)}'
                        : '待缓冲 ${formatBytes(remaining)}',
                    style: TextStyle(
                      fontSize: 10,
                      color: bodyColor?.withValues(alpha: 0.45),
                    ),
                  ),
                if (total > 0)
                  Text(
                    '${formatBytes(stats.downloadedBytes)} / ${formatBytes(total)}',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      color: bodyColor?.withValues(alpha: 0.5),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
