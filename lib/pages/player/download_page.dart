import 'package:baka/models/playback_request.dart';
import 'package:baka/widgets/anime/post_card.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:flutter/material.dart';

import 'package:baka/models/download_task.dart';
import 'package:baka/pages/player/player_page.dart';
import 'package:baka/services/download/download_manager.dart';

class DownloadManagerPage extends StatefulWidget {
  final bool embedded;

  const DownloadManagerPage({super.key, this.embedded = false});

  static void show(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const DownloadManagerPage()));
  }

  @override
  State<DownloadManagerPage> createState() => _DownloadManagerPageState();
}

class _DownloadManagerPageState extends State<DownloadManagerPage> {
  final _service = downloads;

  @override
  void initState() {
    super.initState();
    _service.init();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: Text(widget.embedded ? '下载管理' : '缓存'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (val) {
              if (val == 'pause_all') _service.pause();
              if (val == 'resume_all') _service.resume();
              if (val == 'clear_completed') {
                _service.deleteWhere(
                  (task) => task.status == DownloadStatus.completed,
                  deleteFiles: false,
                );
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'pause_all', child: Text('全部暂停')),
              PopupMenuItem(value: 'resume_all', child: Text('全部继续')),
              PopupMenuItem(value: 'clear_completed', child: Text('清除已完成记录')),
            ],
          ),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: _service.tasksListenable,
        builder: (context, tasks, _) => _buildTasks(context, tasks),
      ),
    );
  }

  Widget _buildTasks(BuildContext context, List<DownloadTask> tasks) {
    final theme = Theme.of(context);
    if (tasks.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.download_done_rounded,
              size: 48,
              color: theme.disabledColor,
            ),
            const SizedBox(height: 12),
            Text(
              '暂时没有任何下载',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    final active = <DownloadTask>[];
    final activeIndex = <String, int>{};
    final completed = <_DownloadGroup>[];
    final groupIndex = <String, int>{};
    for (final task in tasks.reversed) {
      if (task.status != DownloadStatus.completed) {
        activeIndex[task.id] = active.length;
        active.add(task);
      } else {
        final index = groupIndex.putIfAbsent(task.title, () {
          completed.add(_DownloadGroup(task.title, task.thumbnail));
          return completed.length - 1;
        });
        final group = completed[index];
        group.count++;
        group.bytes += task.progress.value.total;
      }
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          sliver: SliverMainAxisGroup(
            slivers: [
              if (active.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: _sectionTitle(theme, '下载中 · ${active.length}'),
                ),
                SliverList.builder(
                  itemCount: active.length,
                  findChildIndexCallback: (key) =>
                      activeIndex[(key as ValueKey<String>).value],
                  itemBuilder: (_, i) =>
                      _TaskCard(key: ValueKey(active[i].id), task: active[i]),
                ),
              ],
              if (completed.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: _sectionTitle(theme, '已完成 · ${completed.length}'),
                ),
                SliverList.builder(
                  itemCount: completed.length,
                  findChildIndexCallback: (key) =>
                      groupIndex[(key as ValueKey<String>).value],
                  itemBuilder: (_, i) => _AnimeGroupCard(
                    key: ValueKey(completed[i].title),
                    group: completed[i],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

Widget _dismissBackground(ThemeData theme) {
  return Container(
    margin: const EdgeInsets.only(bottom: 8),
    decoration: BoxDecoration(
      color: theme.colorScheme.error,
      borderRadius: BorderRadius.circular(12),
    ),
    alignment: Alignment.centerRight,
    padding: const EdgeInsets.only(right: 24),
    child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
  );
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fallback = ColoredBox(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
      child: Icon(Icons.movie_outlined, color: theme.disabledColor),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 96,
        height: 60,
        child: (url == null || url!.isEmpty)
            ? fallback
            : buildNetworkImage(url!, 96, 60, cacheWidth: 192),
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  final DownloadTask task;

  const _TaskCard({required this.task, super.key});

  void _onTap(BuildContext context) {
    final service = downloads;
    switch (task.status) {
      case DownloadStatus.downloading:
      case DownloadStatus.waiting:
        service.pause(task);
      case DownloadStatus.paused:
      case DownloadStatus.failed:
        service.resume(task);
      case DownloadStatus.completed:
        if (task.filePath != null) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => PlayerPage(
                request: PlaybackRequest.fromMap({
                  'source': '_local',
                  'title': task.title,
                  'episodeTitle': task.subtitle,
                  'localFilePath': task.filePath!,
                  'danmakuPath': task.danmakuPath,
                  'id': 0,
                }),
              ),
            ),
          );
        }
    }
  }

  (String, IconData) _statusInfo(DownloadStatus status) {
    return switch (status) {
      DownloadStatus.waiting => ('等待中', Icons.pause_rounded),
      DownloadStatus.downloading => ('下载中', Icons.pause_rounded),
      DownloadStatus.paused => ('已暂停', Icons.play_arrow_rounded),
      DownloadStatus.completed => ('已完成', Icons.play_arrow_rounded),
      DownloadStatus.failed => ('下载失败', Icons.refresh_rounded),
    };
  }

  Color _statusColor(ThemeData theme, DownloadStatus status) {
    return switch (status) {
      DownloadStatus.downloading => theme.colorScheme.primary,
      DownloadStatus.paused => const Color(0xFFF59E0B),
      DownloadStatus.failed => theme.colorScheme.error,
      _ => theme.colorScheme.onSurfaceVariant,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Dismissible(
      key: ValueKey('dismiss_${task.id}'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) =>
          downloads.deleteWhere((item) => identical(item, task)),
      background: _dismissBackground(theme),
      child: ValueListenableBuilder<DownloadStatus>(
        valueListenable: task.statusNotifier,
        builder: (context, status, _) {
          final (statusText, actionIcon) = _statusInfo(status);
          final statusColor = _statusColor(theme, status);

          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(12),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _onTap(context),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    _Thumbnail(url: task.thumbnail),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            task.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            task.subtitle ?? '未知剧集',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          if (status == DownloadStatus.completed) ...[
                            const SizedBox(height: 4),
                            Text(
                              formatBytes(task.progress.value.total),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ] else ...[
                            const SizedBox(height: 8),
                            ValueListenableBuilder<DownloadProgress>(
                              valueListenable: task.progress,
                              builder: (context, progress, _) => Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(2),
                                    child: LinearProgressIndicator(
                                      value:
                                          task.kind == DownloadTaskKind.file &&
                                              progress.total == 0 &&
                                              status ==
                                                  DownloadStatus.downloading
                                          ? null
                                          : progress.fraction,
                                      minHeight: 3,
                                      backgroundColor: theme
                                          .colorScheme
                                          .onSurface
                                          .withValues(alpha: 0.08),
                                      color: statusColor,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    progress.total > 0
                                        ? '$statusText · ${formatBytes(progress.bytes)} / ${formatBytes(progress.total)}'
                                        : task.kind == DownloadTaskKind.file
                                        ? '$statusText · ${formatBytes(progress.bytes)}'
                                        : '$statusText · ${(progress.fraction * 100).toStringAsFixed(0)}%',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: statusColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      actionIcon,
                      size: 22,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DownloadGroup {
  _DownloadGroup(this.title, this.thumbnail);
  final String title;
  final String? thumbnail;
  int count = 0;
  int bytes = 0;
}

class _AnimeGroupCard extends StatelessWidget {
  const _AnimeGroupCard({required this.group, super.key});
  final _DownloadGroup group;

  Future<bool?> _confirmDelete(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除合集'),
        content: Text('确定要删除《${group.title}》的所有已下载剧集吗？这会清除本地文件且无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              '删除',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = group.title;

    return Dismissible(
      key: ValueKey('dismiss_group_$title'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmDelete(context),
      onDismissed: (_) => downloads.deleteWhere(
        (task) =>
            task.status == DownloadStatus.completed && task.title == title,
      ),
      background: _dismissBackground(theme),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => _AnimeGroupPage(title: title)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                _Thumbnail(url: group.thumbnail),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '共 ${group.count} 集 · ${formatBytes(group.bytes)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 22,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AnimeGroupPage extends StatefulWidget {
  final String title;

  const _AnimeGroupPage({required this.title});

  @override
  State<_AnimeGroupPage> createState() => _AnimeGroupPageState();
}

class _AnimeGroupPageState extends State<_AnimeGroupPage> {
  final _service = downloads;
  List<DownloadTask> _tasks = [];

  @override
  void initState() {
    super.initState();
    _readTasks();
    _service.tasksListenable.addListener(_onTasksChanged);
  }

  @override
  void dispose() {
    _service.tasksListenable.removeListener(_onTasksChanged);
    super.dispose();
  }

  void _readTasks() {
    _tasks = [
      for (final task in _service.tasks.reversed)
        if (task.status == DownloadStatus.completed &&
            task.title == widget.title)
          task,
    ];
  }

  void _onTasksChanged() => setState(_readTasks);

  @override
  Widget build(BuildContext context) {
    if (_tasks.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            _tasks.isEmpty &&
            Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _tasks.length,
        itemBuilder: (context, i) =>
            _TaskCard(key: ValueKey(_tasks[i].id), task: _tasks[i]),
      ),
    );
  }
}
