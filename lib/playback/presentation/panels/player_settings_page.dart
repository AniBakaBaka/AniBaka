import 'package:flutter/material.dart';

import 'package:baka/instance.dart';
import 'package:baka/playback/data/playback_settings.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/playback/presentation/panels/skip_segments_panel.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';

class PlayerSettingsPage extends StatelessWidget {
  const PlayerSettingsPage({required this.controller, super.key});

  final PlaybackController controller;

  static Future<void> show(
    BuildContext context,
    PlaybackController controller,
  ) => showPlayerSettingsPanel(
    context,
    PlayerSettingsPage(controller: controller),
  );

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
      builder: (context, p, _) => PanelContainer(
        title: '播放器设置',
        child: ListView(
          padding: playerPanelContentPadding(context),
          children: [
            const PanelSectionTitle('播放'),
            PanelSettingsGroup(
              separated: true,
              children: [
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
                toggle(
                  '自动跳过',
                  p.enableSkipOpEd,
                  (v) => p.copyWith(enableSkipOpEd: v),
                ),
                FilledButton.tonal(
                  onPressed: () => SkipSegmentsPanel.show(context, controller),
                  child: const Row(
                    children: [
                      Expanded(child: Text('校正区间')),
                      Icon(Icons.chevron_right_rounded),
                    ],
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
                  options:
                      PlaybackSettingsService.videoRendererLabelsForPlatform,
                  onChanged: (v) => update(p.copyWith(videoRenderer: v)),
                ),
              ],
            ),
            gap,
            PanelResetButton(
              onPressed: () async {
                await controller.resetPreferences();
                showSnackBar('已恢复默认设置');
              },
            ),
          ],
        ),
      ),
    );
  }
}
