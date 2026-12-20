import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:baka/playback/integrations/dlna_cast_controller.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/utils/format_utils.dart';

/// 投屏面板（与弹幕/播放器设置共用侧边浮层）
class DlnaCastPanel extends StatelessWidget {
  const DlnaCastPanel({required this.controller, required this.url, super.key});

  final DlnaCastController controller;

  /// Cast when a device is picked; ignored while already connected.
  final String Function() url;

  static Future<void> show(
    BuildContext context,
    DlnaCastController controller, {
    required String Function() url,
  }) {
    if (!controller.connected) unawaited(controller.startSearch());
    return showPlayerSettingsPanel(
      context,
      DlnaCastPanel(controller: controller, url: url),
    ).whenComplete(controller.stopSearch);
  }

  @override
  Widget build(BuildContext context) => PanelContainer(
    title: '投屏',
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        return controller.connected
            ? _buildControls(theme)
            : _buildDevices(theme);
      },
    ),
  );

  Widget _buildDevices(ThemeData theme) {
    final colors = theme.colorScheme;
    final searching = controller.searching;
    final devices = controller.devices;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 12),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    searching ? '正在搜索设备' : '可用设备',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '重新搜索设备',
                  onPressed: searching ? null : controller.startSearch,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
        ),
        if (devices.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (searching)
                    const CircularProgressIndicator()
                  else
                    Icon(Icons.tv_off_rounded, size: 48, color: colors.primary),
                  const SizedBox(height: 20),
                  Text(
                    searching ? '寻找附近的投屏设备' : '未找到可用设备',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    Platform.isIOS
                        ? '请确保手机与电视连接同一网络，并允许访问本地网络'
                        : '请确保手机与电视连接同一网络',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (!searching) ...[
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        if (Platform.isIOS)
                          OutlinedButton.icon(
                            onPressed: openAppSettings,
                            icon: const Icon(Icons.settings_outlined),
                            label: const Text('系统设置'),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: controller.startSearch,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('重新搜索'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            sliver: SliverList.builder(
              itemCount: devices.length,
              itemBuilder: (context, index) {
                final device = devices[index];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(24),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      minTileHeight: 76,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      leading: Icon(Icons.cast_rounded, color: colors.primary),
                      title: Text(
                        device.info.friendlyName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        HapticFeedback.mediumImpact();
                        controller.select(device, url());
                      },
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildControls(ThemeData theme) {
    final c = controller;
    final colors = theme.colorScheme;
    final groupShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(24),
    );
    final busy = c.busy;
    final playing = c.state == DlnaCastState.playing;
    final canToggle = playing || c.state == DlnaCastState.paused;
    final sectionStyle = theme.textTheme.titleSmall?.copyWith(
      color: colors.primary,
    );
    final mutedSmall = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final stepStyle = IconButton.styleFrom(
      minimumSize: const Size(48, 48),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    );

    final previous = c.previousIndex;
    final next = c.nextIndex;
    void step(int index) {
      HapticFeedback.lightImpact();
      c.switchEpisode(index);
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: colors.surfaceContainerHigh,
            shape: groupShape,
            child: ListTile(
              minTileHeight: 76,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: CircleAvatar(
                radius: 24,
                backgroundColor: colors.primaryContainer,
                foregroundColor: colors.onPrimaryContainer,
                child: const Icon(Icons.cast_connected_rounded),
              ),
              title: Text(
                c.device!.info.friendlyName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                '已连接',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
            child: Text('正在播放', style: sectionStyle),
          ),
          Material(
            color: colors.surfaceContainerHigh,
            shape: groupShape,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${c.title} · ${c.episodeTitle}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(switch (c.state) {
                    DlnaCastState.loading => '正在加载…',
                    DlnaCastState.error => '投屏失败，请重试',
                    DlnaCastState.paused => '已暂停',
                    DlnaCastState.stopped => '已停止',
                    DlnaCastState.finished => '已播放完全部剧集',
                    DlnaCastState.playing => '当前剧集',
                  }, style: mutedSmall),
                  _CastSeekBar(c),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 12,
                    children: [
                      IconButton.filledTonal(
                        tooltip: '上一集',
                        iconSize: 28,
                        style: stepStyle,
                        onPressed: !busy && previous != null
                            ? () => step(previous)
                            : null,
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                      IconButton.filled(
                        tooltip: playing ? '暂停投屏' : '继续投屏',
                        iconSize: 40,
                        style: IconButton.styleFrom(
                          minimumSize: const Size(72, 72),
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(24),
                          ),
                        ),
                        onPressed: !busy && canToggle
                            ? () {
                                HapticFeedback.mediumImpact();
                                c.togglePlayPause();
                              }
                            : null,
                        icon: busy
                            ? const SizedBox(
                                width: 28,
                                height: 28,
                                child: CircularProgressIndicator(
                                  strokeWidth: 3,
                                ),
                              )
                            : Icon(
                                playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                      ),
                      IconButton.filledTonal(
                        tooltip: '下一集',
                        iconSize: 28,
                        style: stepStyle,
                        onPressed: !busy && next != null
                            ? () => step(next)
                            : null,
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
            child: Text('播放设置', style: sectionStyle),
          ),
          Material(
            color: colors.surfaceContainerHigh,
            shape: groupShape,
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              title: Text('自动播放下一集', style: theme.textTheme.bodyLarge),
              subtitle: Text(
                next != null ? '剩余 ${c.remainingEpisodes} 集' : '已是最后一集',
                style: mutedSmall,
              ),
              value: c.autoNext,
              onChanged: (value) {
                HapticFeedback.selectionClick();
                c.setAutoNext(value);
              },
            ),
          ),
          const SizedBox(height: 18),
          Material(
            color: colors.surfaceContainerHigh,
            shape: groupShape,
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              minTileHeight: 56,
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              leading: Icon(Icons.tv_off_rounded, color: colors.primary),
              title: Text(
                '断开投屏',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary,
                ),
              ),
              onTap: c.disconnect,
            ),
          ),
        ],
      ),
    );
  }
}

class _CastSeekBar extends StatefulWidget {
  const _CastSeekBar(this.controller);

  final DlnaCastController controller;

  @override
  State<_CastSeekBar> createState() => _CastSeekBarState();
}

class _CastSeekBarState extends State<_CastSeekBar> {
  /// Drag fraction; shown instead of polled progress until released.
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return ValueListenableBuilder<(Duration, Duration)>(
      valueListenable: widget.controller.progress,
      builder: (context, progress, _) {
        final (position, duration) = progress;
        final total = duration.inMilliseconds;
        final drag = _drag;
        final shown = drag == null
            ? position
            : Duration(milliseconds: (drag * total).round());
        final seekable = total > 0 && !widget.controller.busy;
        return Column(
          children: [
            Slider(
              value:
                  drag ??
                  (total > 0
                      ? (position.inMilliseconds / total).clamp(0.0, 1.0)
                      : 0.0),
              semanticFormatterCallback: (_) =>
                  '${shown.toTimeString()} / ${duration.toTimeString()}',
              onChanged: seekable ? (v) => setState(() => _drag = v) : null,
              onChangeEnd: seekable
                  ? (v) {
                      setState(() => _drag = null);
                      widget.controller.seek(
                        Duration(milliseconds: (v * total).round()),
                      );
                    }
                  : null,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(shown.toTimeString(), style: timeStyle),
                Text(duration.toTimeString(), style: timeStyle),
              ],
            ),
          ],
        );
      },
    );
  }
}
