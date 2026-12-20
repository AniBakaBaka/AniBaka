import 'package:flutter/material.dart';

import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/playback/presentation/panels/danmaku_list_sheet.dart';
import 'package:baka/playback/presentation/panels/settings_panel.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';

class DanmakuSettingsPage extends StatefulWidget {
  const DanmakuSettingsPage({
    required this.controller,
    this.defaultTitle,
    this.defaultEpisode,
    super.key,
  });

  final DanmakuController controller;
  final String? defaultTitle;
  final int? defaultEpisode;

  static Future<void> show(
    BuildContext context,
    DanmakuController controller, {
    String? defaultTitle,
    int? defaultEpisode,
  }) => showPlayerSettingsPanel(
    context,
    DanmakuSettingsPage(
      controller: controller,
      defaultTitle: defaultTitle,
      defaultEpisode: defaultEpisode,
    ),
  );

  @override
  State<DanmakuSettingsPage> createState() => _DanmakuSettingsPageState();
}

class _DanmakuSettingsPageState extends State<DanmakuSettingsPage> {
  final _word = TextEditingController();

  DanmakuController get _controller => widget.controller;

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  void _edit(VoidCallback change) {
    _controller.editSettings(() => setState(change));
  }

  void _addWord() {
    final word = _word.text.trim();
    _word.clear();
    if (word.isEmpty) return;
    _edit(() => _controller.addBlockWord(word));
  }

  void _reset() {
    _controller.resetSettings();
    setState(() {});
    showSnackBar('已恢复默认设置');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final gap = SizedBox(height: isCompactPlayerPanel(context) ? 12 : 24);
    final o = _controller.option;
    void update(DanmakuOption option) =>
        _edit(() => _controller.updateOption(option));

    return PanelContainer.list(
      title: '弹幕设置',
      children: [
        const PanelSectionTitle('弹幕匹配'),
        PanelSettingsGroup(
          children: [
            PanelNavigationTile(
              title: '搜索弹幕',
              onTap: () => DanmakuListSheet.show(
                context,
                _controller,
                defaultTitle: widget.defaultTitle,
                defaultEpisode: widget.defaultEpisode,
                initialShowSearch: true,
              ),
            ),
          ],
        ),
        gap,
        const PanelSectionTitle('弹幕类型'),
        SegmentedButton<int>(
          multiSelectionEnabled: true,
          emptySelectionAllowed: true,
          expandedInsets: EdgeInsets.zero,
          segments: const [
            ButtonSegment(value: 0, label: Text('滚动')),
            ButtonSegment(value: 1, label: Text('顶部')),
            ButtonSegment(value: 2, label: Text('底部')),
          ],
          selected: {
            if (!o.hideScroll) 0,
            if (!o.hideTop) 1,
            if (!o.hideBottom) 2,
          },
          onSelectionChanged: (shown) => update(
            o.copyWith(
              hideScroll: !shown.contains(0),
              hideTop: !shown.contains(1),
              hideBottom: !shown.contains(2),
            ),
          ),
        ),
        gap,
        const PanelSectionTitle('弹幕外观'),
        PanelSettingsGroup(
          separated: true,
          children: [
            SettingsSliderTile(
              title: '显示区域',
              value: o.area,
              formatLabel: formatPercent,
              min: DanmakuSettingBounds.minArea,
              max: DanmakuSettingBounds.maxArea,
              divisions: 9,
              onChanged: (v) => update(o.copyWith(area: v)),
            ),
            SettingsSliderTile(
              title: '透明度',
              value: o.opacity,
              formatLabel: formatPercent,
              min: DanmakuSettingBounds.minOpacity,
              max: DanmakuSettingBounds.maxOpacity,
              divisions: 9,
              onChanged: (v) => update(o.copyWith(opacity: v)),
            ),
            SettingsSliderTile(
              title: '字体大小',
              value: o.fontSize,
              formatLabel: (v) => '${v.round()}',
              min: 12,
              max: DanmakuSettingBounds.maxFontSize,
              divisions: 12,
              onChanged: (v) => update(o.copyWith(fontSize: v)),
            ),
            SettingsSliderTile(
              title: '弹幕速度',
              value: 20 - o.duration,
              formatLabel: (v) => '${(20 - v).toStringAsFixed(1)}s',
              min: DanmakuSettingBounds.minDuration,
              max: DanmakuSettingBounds.maxDuration,
              divisions: 10,
              onChanged: (v) => update(o.copyWith(duration: 20 - v)),
            ),
            SettingsSliderTile(
              title: '描边宽度',
              value: o.strokeWidth,
              formatLabel: (v) => v.toStringAsFixed(1),
              min: DanmakuSettingBounds.minStrokeWidth,
              max: DanmakuSettingBounds.maxStrokeWidth,
              divisions: 10,
              onChanged: (v) => update(o.copyWith(strokeWidth: v)),
            ),
            PanelSelectTile(
              title: '字体',
              value: o.fontFamily,
              options: AppFonts.fontOptions,
              onChanged: (v) => update(o.copyWith(fontFamily: v)),
            ),
          ],
        ),
        gap,
        const PanelSectionTitle('屏蔽管理'),
        PanelSwitchTile(
          title: '屏蔽重复弹幕',
          value: _controller.blockRepeat,
          onChanged: (v) => _edit(() => _controller.blockRepeat = v),
        ),
        PanelSwitchTile(
          title: '屏蔽彩色弹幕',
          value: _controller.blockColor,
          onChanged: (v) => _edit(() => _controller.blockColor = v),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _word,
          onSubmitted: (_) => _addWord(),
          decoration: InputDecoration(
            hintText: '输入关键词屏蔽',
            hintStyle: const TextStyle(color: Colors.white70),
            filled: true,
            fillColor: colors.secondaryContainer.withValues(alpha: .66),
            border: const OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(28)),
              borderSide: BorderSide.none,
            ),
            suffixIcon: IconButton(
              tooltip: '添加屏蔽词',
              onPressed: _addWord,
              icon: const Icon(Icons.add_rounded),
            ),
          ),
        ),
        if (_controller.blockWords.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final word in _controller.blockWords)
                InputChip(
                  label: Text(word),
                  deleteButtonTooltipMessage: '移除屏蔽词',
                  onDeleted: () =>
                      _edit(() => _controller.removeBlockWord(word)),
                ),
            ],
          ),
        ],
        gap,
        PanelResetButton(onPressed: _reset),
      ],
    );
  }
}
