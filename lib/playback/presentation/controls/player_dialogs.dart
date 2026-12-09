import 'dart:io';

import 'package:flutter/material.dart';

import 'package:baka/playback/data/playback_settings.dart';
import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';

Future<void> showSpeedDialog(
  BuildContext context,
  PlaybackController controller,
) => showPlayerSettingsPanel(
  context,
  ValueSelector<PlaybackCoreState, double>(
    valueListenable: controller.core,
    select: (state) => state.playbackRate,
    builder: (context, rate) => PanelContainer(
      title: '播放倍速',
      child: ListView(
        padding: playerPanelContentPadding(context),
        children: [
          const PanelSectionTitle('倍速'),
          PanelSettingsGroup(
            separated: true,
            children: [
              for (final speed in PlaybackSettingsService.playerSpeedOptions)
                PanelOptionTile(
                  title: '${speed}x',
                  subtitle: speed == 1.0 ? '正常速度' : null,
                  selected: rate == speed,
                  onTap: () {
                    controller.setRate(speed);
                    controller.setControlsVisible(true);
                  },
                ),
            ],
          ),
        ],
      ),
    ),
  ),
);

Future<void> showVideoSettingsPanel(
  BuildContext context,
  PlaybackController controller, {
  bool enhancementOnly = false,
}) => showPlayerSettingsPanel(
  context,
  ValueListenableBuilder<PlaybackPreferences>(
    valueListenable: controller.preferences,
    builder: (context, preferences, _) => PanelContainer(
      title: enhancementOnly ? 'Anime4K 增强' : '画面',
      child: ListView(
        padding: playerPanelContentPadding(context),
        children: [
          if (!enhancementOnly) ...[
            const PanelSectionTitle('画面比例'),
            PanelSettingsGroup(
              separated: true,
              children: [
                for (final option in videoFitOptions.entries)
                  PanelOptionTile(
                    title: option.value,
                    selected: preferences.videoFit == option.key,
                    onTap: () => controller.updatePreferences(
                      controller.preferences.value.copyWith(
                        videoFit: option.key,
                      ),
                      persist: false,
                    ),
                  ),
              ],
            ),
          ],
          if (enhancementOnly || Platform.isWindows) ...[
            if (!enhancementOnly) ...[
              SizedBox(height: isCompactPlayerPanel(context) ? 12 : 24),
              const PanelSectionTitle('Anime4K 增强'),
            ],
            PanelSettingsGroup(
              separated: true,
              children: [
                for (final mode in VideoEnhancementMode.values)
                  PanelOptionTile(
                    title: mode.label,
                    subtitle: switch (mode) {
                      VideoEnhancementMode.off => '关闭视频增强',
                      VideoEnhancementMode.low => '轻度锐化，画面更通透，性能开销小',
                      VideoEnhancementMode.medium => '线条更锐利，画面更干净，效果明显',
                      VideoEnhancementMode.high => '大幅提升清晰度，改善显著',
                      VideoEnhancementMode.ultra => '负载高，线条与细节还原最佳',
                    },
                    selected: preferences.videoEnhancementMode == mode,
                    onTap: () async {
                      try {
                        await controller.setVideoEnhancementMode(mode);
                        showSnackBar('视频增强：${mode.label}');
                      } catch (error) {
                        showSnackBar('视频增强切换失败：$error');
                      }
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
  ),
);
