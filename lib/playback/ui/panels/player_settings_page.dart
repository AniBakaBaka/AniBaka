import 'dart:io';

import 'package:flutter/material.dart';

import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/features/skip/skip_segments_panel.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_settings.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/settings/player_panel.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';

class PlayerSettingsPage extends StatelessWidget {
  const PlayerSettingsPage({
    required this.controller,
    required this.overlay,
    required this.skips,
    super.key,
  });

  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final SkipCoordinator skips;

  static Future<void> show(
    BuildContext context,
    PlaybackController controller, {
    required PlayerOverlayController overlay,
    required SkipCoordinator skips,
  }) => showPlayerSettingsPanel(
    context,
    PlayerSettingsPage(
      controller: controller,
      overlay: overlay,
      skips: skips,
    ),
  );

  static final _enhancementOptions = {
    for (final mode in VideoEnhancementMode.values) mode: mode.label,
  };

  static Future<void> showSpeed(
    BuildContext context,
    PlaybackController controller, {
    required PlayerOverlayController overlay,
  }) => showPlayerSettingsPanel(
    context,
    ValueSelector<PlaybackCoreState, double>(
      valueListenable: controller.core,
      select: (state) => state.playbackRate,
      builder: (context, rate) => PanelContainer.list(
        title: '播放倍速',
        children: [
          const PanelSectionTitle('倍速'),
          PanelSettingsGroup.options(
            context,
            options: PlaybackSettingsService.playerSpeedOptionLabels,
            selected: rate,
            subtitle: (speed) => speed == 1 ? '正常速度' : null,
            onSelected: (speed) {
              controller.setRate(speed);
              overlay.setControlsVisible(true);
            },
          ),
        ],
      ),
    ),
  );

  static Future<void> showVideo(
    BuildContext context,
    PlaybackController controller, {
    bool enhancementOnly = false,
  }) => showPlayerSettingsPanel(
    context,
    ValueListenableBuilder<PlaybackPreferences>(
      valueListenable: controller.preferences,
      builder: (context, preferences, _) => PanelContainer.list(
        title: enhancementOnly ? 'Anime4K 增强' : '画面',
        children: [
          if (!enhancementOnly) ...[
            const PanelSectionTitle('画面比例'),
            PanelSettingsGroup.options(
              context,
              options: videoFitOptions,
              selected: preferences.videoFit,
              onSelected: (fit) => controller.updatePreferences(
                controller.preferences.value.copyWith(videoFit: fit),
                persist: false,
              ),
            ),
          ],
          if (enhancementOnly || Platform.isWindows) ...[
            if (!enhancementOnly) ...[
              SizedBox(height: isCompactPlayerPanel(context) ? 12 : 24),
              const PanelSectionTitle('Anime4K 增强'),
            ],
            PanelSettingsGroup.options(
              context,
              options: _enhancementOptions,
              selected: preferences.videoEnhancementMode,
              subtitle: (mode) => switch (mode) {
                VideoEnhancementMode.off => '关闭视频增强',
                VideoEnhancementMode.low => '轻度锐化，画面更通透，性能开销小',
                VideoEnhancementMode.medium => '线条更锐利，画面更干净，效果明显',
                VideoEnhancementMode.high => '大幅提升清晰度，改善显著',
                VideoEnhancementMode.ultra => '负载高，线条与细节还原最佳',
              },
              onSelected: (mode) => changeEnhancement(controller, mode),
            ),
          ],
        ],
      ),
    ),
  );

  static Future<void> changeEnhancement(
    PlaybackController controller, [
    VideoEnhancementMode? mode,
  ]) async {
    try {
      if (mode != null) {
        await controller.setVideoEnhancementMode(mode);
        showSnackBar('视频增强：${mode.label}');
      } else {
        final enabled = await controller.toggleVideoEnhancement();
        showSnackBar(
          enabled ? '视频增强：${controller.enhancement.value.label}' : '视频增强已关闭',
        );
      }
    } catch (error) {
      showSnackBar('视频增强切换失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: isCompactPlayerPanel(context) ? 12 : 24);
    final update = controller.updatePreferences;
    Widget toggle(
      String title,
      bool value,
      PlaybackPreferences Function(bool) change, {
      String? subtitle,
    }) => PanelSwitchTile(
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: (enabled) => update(change(enabled)),
    );

    return ValueListenableBuilder<PlaybackPreferences>(
      valueListenable: controller.preferences,
      builder: (context, p, _) => PanelContainer.list(
        title: '播放器设置',
        children: [
          const PanelSectionTitle('播放'),
          PanelSettingsGroup(
            separated: true,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: controller.volume,
                builder: (_, volume, _) => SettingsSliderTile(
                  title: '音量',
                  value: volume,
                  formatLabel: formatPercent,
                  min: 0,
                  max: maxPlayerVolume,
                  divisions: 40,
                  live: true,
                  onChanged: (v) =>
                      controller.setVolume((v * 100).round() / 100),
                ),
              ),
              toggle(
                '记住播放位置',
                p.rememberLastPosition,
                (v) => p.copyWith(rememberLastPosition: v),
              ),
              toggle(
                '切到后台时暂停播放',
                p.pauseInBackground,
                (v) => p.copyWith(pauseInBackground: v),
              ),
              toggle(
                '自动全屏',
                p.autoFullscreen,
                (v) => p.copyWith(autoFullscreen: v),
              ),
              toggle(
                '显示系统时间',
                p.showSystemTime,
                (v) => p.copyWith(showSystemTime: v),
              ),
              toggle(
                '显示下一集按钮',
                p.showNextEpisodeButton,
                (v) => p.copyWith(showNextEpisodeButton: v),
              ),
              if (Instances.isDesktopPlatform && !Instances.isTV)
                toggle(
                  '滚轮调节音量',
                  p.wheelVolume,
                  (v) => p.copyWith(wheelVolume: v),
                  subtitle: '在画面上滚动滚轮增减音量',
                ),
            ],
          ),
          gap,
          const PanelSectionTitle('片头片尾'),
          PanelSettingsGroup(
            separated: true,
            children: [
              PanelSwitchTile(
                title: '自动跳过',
                value: p.enableSkipOpEd,
                onChanged: skips.setAuto,
              ),
              PanelNavigationTile(
                title: '校正区间',
                onTap: () => SkipSegmentsPanel.show(
                  context,
                  controller,
                  skips: skips,
                ),
              ),
            ],
          ),
          gap,
          const PanelSectionTitle('手势'),
          PanelSettingsGroup(
            separated: true,
            children: [
              SettingsSliderTile(
                title: '长按倍速',
                value: p.longPressSpeed,
                formatLabel: (v) => '${v}x',
                min: 1.5,
                max: 5,
                divisions: 7,
                onChanged: (v) => update(p.copyWith(longPressSpeed: v)),
              ),
              toggle(
                '双击',
                p.enableDoubleTap,
                (v) => p.copyWith(enableDoubleTap: v),
              ),
              if (p.enableDoubleTap) ...[
                PanelSelectTile(
                  title: '双击动作',
                  value: p.doubleTapAction,
                  options: PlaybackSettingsService.doubleTapActionLabels,
                  onChanged: (v) => update(p.copyWith(doubleTapAction: v)),
                ),
                SettingsSliderTile(
                  title: '快进时长',
                  value: p.doubleTapSeekDuration.toDouble(),
                  formatLabel: (v) => '${v.round()}秒',
                  min: 5,
                  max: 60,
                  divisions: 11,
                  onChanged: (v) =>
                      update(p.copyWith(doubleTapSeekDuration: v.round())),
                ),
              ],
            ],
          ),
          gap,
          const PanelSectionTitle('解码'),
          PanelSettingsGroup(
            separated: true,
            children: [
              toggle(
                'HLS 视频去广告',
                p.filterHlsAds,
                (v) => p.copyWith(filterHlsAds: v),
              ),
              PanelSelectTile(
                title: '硬件解码',
                value: p.hwdecMode,
                options: PlaybackSettingsService.hwdecModeLabelsForPlatform,
                onChanged: (v) => update(p.copyWith(hwdecMode: v)),
              ),
              PanelSelectTile(
                title: '视频渲染器',
                value: p.videoRenderer,
                options: PlaybackSettingsService.videoRendererLabelsForPlatform,
                onChanged: (v) => update(p.copyWith(videoRenderer: v)),
              ),
            ],
          ),
          gap,
          PanelResetButton(
            onPressed: () async {
              overlay.resetUiDefaults();
              await controller.resetPreferences();
              showSnackBar('已恢复默认设置');
            },
          ),
        ],
      ),
    );
  }
}
