import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';

const _palette = <Color>[
  Colors.white,
  Colors.black,
  Color(0xFFFFFF00),
  Color(0xFF00FF00),
  Color(0xFF00FFFF),
  Color(0xFFFF0000),
  Color(0xFFFF69B4),
  Color(0xFFFFA500),
  Color(0xFF8B5CF6),
  Color(0xFF3B82F6),
];

class SubtitleSettingsPage extends StatelessWidget {
  const SubtitleSettingsPage({required this.controller, super.key});

  final PlaybackController controller;

  static Future<void> show(
    BuildContext context,
    PlaybackController controller,
  ) => showPlayerSettingsPanel(
    context,
    SubtitleSettingsPage(controller: controller),
  );

  static String _label(SubtitleTrack track) {
    if (track.id == 'no') return '关闭';
    if (track.id == 'auto') return '自动';
    final name = [?track.title, ?track.language].join(' · ');
    return name.isEmpty ? '轨道 ${track.id}' : name;
  }

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: isCompactPlayerPanel(context) ? 12 : 24);
    return ValueSelector<PlaybackPreferences, SubtitleConfig>(
      valueListenable: controller.preferences,
      select: (p) => p.subtitleConfig,
      builder: (context, c) {
        final update = controller.updateSubtitleConfig;

        return PanelContainer.list(
          title: '字幕设置',
          children: [
            const PanelSectionTitle('字幕轨道'),
            ValueListenableBuilder(
              valueListenable: controller.videoOutput,
              builder: (context, video, _) {
                if (video == null) return const SizedBox.shrink();
                final player = video.video.player;
                return StreamBuilder(
                  key: ObjectKey(video),
                  stream: player.stream.tracks,
                  initialData: player.state.tracks,
                  builder: (context, tracks) => StreamBuilder(
                    stream: player.stream.track,
                    initialData: player.state.track,
                    builder: (context, selected) => PanelSettingsGroup.options(
                      context,
                      options: {
                        for (final track in tracks.requireData.subtitle)
                          track: _label(track),
                      },
                      selected: selected.requireData.subtitle,
                      onSelected: (track) {
                        if (video == controller.videoOutput.value &&
                            track != selected.requireData.subtitle) {
                          player.setSubtitleTrack(track);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
            gap,
            const PanelSectionTitle('字幕外观'),
            PanelSettingsGroup(
              separated: true,
              children: [
                PanelSelectTile(
                  title: '字体',
                  value: c.fontFamily,
                  options: subtitleFonts,
                  onChanged: (v) => update(c.copyWith(fontFamily: v)),
                ),
                SettingsSliderTile(
                  title: '字体大小',
                  value: c.fontSize,
                  formatLabel: (v) => '${v.round()}',
                  min: 12,
                  max: 60,
                  divisions: 24,
                  onChanged: (v) => update(c.copyWith(fontSize: v)),
                ),
                SettingsSliderTile(
                  title: '字幕位置',
                  value: c.position,
                  formatLabel: (v) => '${v.round()}%',
                  max: 100,
                  divisions: 20,
                  onChanged: (v) => update(c.copyWith(position: v)),
                ),
                SettingsSliderTile(
                  title: '透明度',
                  value: c.opacity,
                  formatLabel: formatPercent,
                  min: .1,
                  divisions: 9,
                  onChanged: (v) => update(c.copyWith(opacity: v)),
                ),
                SettingsSliderTile(
                  title: '描边宽度',
                  value: c.borderWidth,
                  formatLabel: (v) => v.toStringAsFixed(1),
                  max: 6,
                  divisions: 12,
                  onChanged: (v) => update(c.copyWith(borderWidth: v)),
                ),
                PanelSwitchTile(
                  title: '粗体',
                  value: c.bold,
                  onChanged: (v) => update(c.copyWith(bold: v)),
                ),
                _ColorRow(
                  title: '字体颜色',
                  value: c.fontColor,
                  onChanged: (v) => update(c.copyWith(fontColor: v)),
                ),
                _ColorRow(
                  title: '描边颜色',
                  value: c.borderColor,
                  onChanged: (v) => update(c.copyWith(borderColor: v)),
                ),
                _ColorRow(
                  title: '背景颜色',
                  value: c.backgroundColor,
                  transparent: true,
                  onChanged: (v) => update(c.copyWith(backgroundColor: v)),
                ),
              ],
            ),
            gap,
            PanelResetButton(
              onPressed: () {
                update(defaultSubtitleConfig);
                showSnackBar('已恢复默认字幕设置');
              },
            ),
          ],
        );
      },
    );
  }
}

class _ColorRow extends StatelessWidget {
  const _ColorRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.transparent = false,
  });

  final String title;
  final Color value;
  final ValueChanged<Color> onChanged;
  final bool transparent;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final color in [
                if (transparent) Colors.transparent,
                ..._palette,
              ])
                GestureDetector(
                  onTap: () => onChanged(color),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color == value ? primary : Colors.white30,
                        width: color == value ? 3 : 1,
                      ),
                    ),
                    child: color == Colors.transparent
                        ? const Icon(
                            Icons.block_rounded,
                            size: 16,
                            color: Colors.white54,
                          )
                        : null,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
