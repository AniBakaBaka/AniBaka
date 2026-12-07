import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:baka/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:baka/widgets/baka_player/controller.dart';
import 'package:baka/widgets/baka_player/widgets/player_info_hud.dart';
import 'package:baka/services/playback/danmaku_controller.dart';
import 'package:baka/services/playback/playback_settings.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/player/skip_segments_panel.dart';

class TvSettingsPanel extends StatefulWidget {
  final PlaybackController controller;
  final DanmakuController danmakuController;
  final VoidCallback onClose;

  const TvSettingsPanel({
    required this.controller,
    required this.danmakuController,
    required this.onClose,
    super.key,
  });

  @override
  State<TvSettingsPanel> createState() => _TvSettingsPanelState();
}

class _TvSettingsPanelState extends State<TvSettingsPanel> {
  final _hwdecOptions = PlaybackSettingsService
      .hwdecModeLabelsForPlatform
      .entries
      .toList(growable: false);
  final _rendererOptions = PlaybackSettingsService
      .videoRendererLabelsForPlatform
      .entries
      .toList(growable: false);
  final _fontOptions = AppFonts.fontOptions.entries.toList(growable: false);

  PlaybackController get _ctrl => widget.controller;
  DanmakuController get _danmaku => widget.danmakuController;

  bool _optionChanged = false;

  @override
  void didUpdateWidget(covariant TvSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.danmakuController != _danmaku) {
      if (_optionChanged) {
        oldWidget.danmakuController.saveOption();
      }
      _optionChanged = false;
    }
  }

  @override
  void dispose() {
    if (_optionChanged) _danmaku.saveOption();
    super.dispose();
  }

  void _setDanmakuOption(DanmakuOption option) {
    _danmaku.updateOption(option);
    _optionChanged = true;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.arrowRight) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return FocusScope(
      autofocus: true,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleKeyEvent,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            width: 380,
            height: double.infinity,
            decoration: BoxDecoration(
              color: context.tvShadowColor(0.88),
              border: Border(
                right: BorderSide(color: context.tvHighlightColor(0.08)),
              ),
            ),
            child: FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 32,
                ),
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.settings,
                        color: context.tvTextSecondaryColor,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '播放设置',
                        style: TextStyle(
                          color: context.tvTextColor,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),

                  _buildSectionTitle('弹幕'),
                  const SizedBox(height: 12),

                  _toggle(
                    Icons.subtitles,
                    '显示弹幕',
                    _ctrl.overlay,
                    (o) => o.showDanmaku,
                    (_, next) => _ctrl.setDanmakuVisible(next),
                    autofocus: true,
                  ),
                  _choice(
                    Icons.font_download_outlined,
                    '弹幕字体',
                    _fontOptions,
                    _danmaku.options,
                    (o) => o.fontFamily,
                    (o, next) =>
                        _setDanmakuOption(o.copyWith(fontFamily: next)),
                  ),
                  _number(
                    Icons.format_size,
                    '弹幕字号',
                    _danmaku.options,
                    (o) => o.fontSize,
                    label: (n) => n.toInt().toString(),
                    min: 10,
                    max: 36,
                    step: 2,
                    onChanged: (o, next) =>
                        _setDanmakuOption(o.copyWith(fontSize: next)),
                  ),
                  _number(
                    Icons.opacity,
                    '弹幕透明度',
                    _danmaku.options,
                    (o) => o.opacity,
                    label: (n) => '${(n * 100).round()}%',
                    min: 0.1,
                    max: 1,
                    step: 0.1,
                    onChanged: (o, next) => _setDanmakuOption(
                      o.copyWith(opacity: (next * 10).round() / 10),
                    ),
                  ),
                  _number(
                    Icons.crop_free,
                    '弹幕区域',
                    _danmaku.options,
                    (o) => o.area,
                    label: (n) => '${(n * 100).round()}%',
                    min: 0.25,
                    max: 1,
                    step: 0.25,
                    onChanged: (o, next) =>
                        _setDanmakuOption(o.copyWith(area: next)),
                  ),
                  _toggle(
                    Icons.vertical_align_top,
                    '隐藏顶部弹幕',
                    _danmaku.options,
                    (s) => s.hideTop,
                    (s, next) => _setDanmakuOption(s.copyWith(hideTop: next)),
                  ),
                  _toggle(
                    Icons.vertical_align_bottom,
                    '隐藏底部弹幕',
                    _danmaku.options,
                    (s) => s.hideBottom,
                    (s, next) =>
                        _setDanmakuOption(s.copyWith(hideBottom: next)),
                  ),
                  _toggle(
                    Icons.swap_horiz,
                    '隐藏滚动弹幕',
                    _danmaku.options,
                    (s) => s.hideScroll,
                    (s, next) =>
                        _setDanmakuOption(s.copyWith(hideScroll: next)),
                  ),
                  const SizedBox(height: 20),
                  _buildSectionTitle('播放'),
                  const SizedBox(height: 12),
                  _number(
                    Icons.speed,
                    '播放速度',
                    _ctrl.core,
                    (c) => c.playbackRate,
                    label: PlaybackSettingsService.formatPlaybackSpeed,
                    min: 0.5,
                    max: 3,
                    step: 0.25,
                    onChanged: (_, next) => _ctrl.setRate(next),
                  ),
                  _toggle(
                    Icons.pause_circle_outline,
                    '切到后台时暂停播放',
                    _ctrl.preferences,
                    (p) => p.pauseInBackground,
                    (p, next) => _ctrl.updatePreferences(
                      p.copyWith(pauseInBackground: next),
                    ),
                  ),
                  _toggle(
                    Icons.skip_next,
                    '自动跳过片头片尾（首集保留）',
                    _ctrl.preferences,
                    (s) => s.enableSkipOpEd,
                    (s, next) => _ctrl.updatePreferences(
                      s.copyWith(enableSkipOpEd: next),
                    ),
                  ),
                  _row(
                    Icons.edit_note,
                    '查看与校正区间',
                    onPressed: () => SkipSegmentsPanel.show(context, _ctrl),
                  ),
                  _toggle(
                    Icons.filter_alt,
                    'HLS 视频去广告',
                    _ctrl.preferences,
                    (s) => s.filterHlsAds,
                    (s, next) =>
                        _ctrl.updatePreferences(s.copyWith(filterHlsAds: next)),
                  ),
                  _choice(
                    Icons.memory_rounded,
                    '硬件解码',
                    _hwdecOptions,
                    _ctrl.preferences,
                    (p) => p.videoRenderer == mediacodecEmbedRenderer
                        ? mediacodecEmbedRenderer
                        : p.hwdecMode,
                    (p, next) =>
                        _ctrl.updatePreferences(p.copyWith(hwdecMode: next)),
                    fixedValue: mediacodecEmbedRenderer,
                  ),
                  _choice(
                    Icons.monitor_rounded,
                    '视频渲染器',
                    _rendererOptions,
                    _ctrl.preferences,
                    (p) => p.videoRenderer,
                    (p, next) => _ctrl.updatePreferences(
                      p.copyWith(videoRenderer: next),
                    ),
                  ),
                  _row(
                    Icons.info_outline_rounded,
                    '播放器详情',
                    subtitle: '清晰度、解码与渲染信息',
                    onPressed: () => showPlayerInfoDialog(context, _ctrl),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        color: context.tvHighlightColor(0.4),
        letterSpacing: 1.5,
      ),
    );
  }

  Widget _toggle<T>(
    IconData icon,
    String title,
    ValueListenable<T> source,
    bool Function(T) select,
    void Function(T, bool) onChanged, {
    bool autofocus = false,
  }) => ValueSelector<T, bool>(
    valueListenable: source,
    select: select,
    builder: (_, value) => _row(
      icon,
      title,
      autofocus: autofocus,
      onPressed: () {
        final current = source.value;
        onChanged(current, !select(current));
      },
      trailing: Icon(
        value ? Icons.toggle_on : Icons.toggle_off,
        size: 36,
        color: value
            ? Theme.of(context).colorScheme.primary
            : context.tvTextSecondaryColor,
      ),
    ),
  );

  Widget _number<T>(
    IconData icon,
    String title,
    ValueListenable<T> source,
    double Function(T) select, {
    required String Function(double) label,
    required double min,
    required double max,
    required double step,
    required void Function(T, double) onChanged,
  }) => ValueSelector<T, double>(
    valueListenable: source,
    select: select,
    builder: (_, value) => _stepper(
      icon,
      title,
      label(value),
      value > min,
      value < max,
      (direction, cycle) {
        final state = source.value;
        final current = select(state);
        final next = cycle && current >= max
            ? min
            : (current + direction * step).clamp(min, max);
        if (next != current) onChanged(state, next);
      },
    ),
  );

  Widget _choice<T>(
    IconData icon,
    String title,
    List<MapEntry<String, String>> options,
    ValueListenable<T> source,
    String Function(T) select,
    void Function(T, String) onChanged, {
    String? fixedValue,
  }) {
    int indexOf(String key) => options.indexWhere((entry) => entry.key == key);
    return ValueSelector<T, String>(
      valueListenable: source,
      select: select,
      builder: (_, value) {
        if (value == fixedValue) {
          return _row(icon, title, trailing: Text(value));
        }
        final index = indexOf(value);
        return _stepper(
          icon,
          title,
          index < 0 ? value : options[index].value,
          index > 0,
          index < options.length - 1,
          (direction, cycle) {
            final state = source.value;
            final key = select(state);
            if (key == fixedValue) return;
            final current = indexOf(key);
            final next = cycle
                ? (current + 1) % options.length
                : current + direction;
            if (next >= 0 && next < options.length && next != current) {
              onChanged(state, options[next].key);
            }
          },
        );
      },
    );
  }

  Widget _stepper(
    IconData icon,
    String title,
    String label,
    bool canDecrease,
    bool canIncrease,
    void Function(int direction, bool cycle) change,
  ) {
    return _row(
      icon,
      title,
      onPressed: () => change(1, true),
      onKey: (event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key != LogicalKeyboardKey.arrowLeft &&
            key != LogicalKeyboardKey.arrowRight) {
          return KeyEventResult.ignored;
        }
        change(key == LogicalKeyboardKey.arrowLeft ? -1 : 1, false);
        return KeyEventResult.handled;
      },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.chevron_left,
            size: 20,
            color: canDecrease
                ? context.tvTextSecondaryColor
                : context.tvHighlightColor(0.15),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Icon(
            Icons.chevron_right,
            size: 20,
            color: canIncrease
                ? context.tvTextSecondaryColor
                : context.tvHighlightColor(0.15),
          ),
        ],
      ),
    );
  }

  Widget _row(
    IconData icon,
    String title, {
    Widget? trailing,
    String? subtitle,
    VoidCallback? onPressed,
    bool autofocus = false,
    KeyEventResult Function(KeyEvent)? onKey,
  }) {
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.tvHighlightColor(0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, color: context.tvTextSecondaryColor, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: context.tvTextColor,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: context.tvTextSecondaryColor,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
          trailing ??
              Icon(
                Icons.chevron_right_rounded,
                color: context.tvTextSecondaryColor,
              ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: onPressed == null
          ? content
          : TvFocusable(
              autofocus: autofocus,
              onPressed: onPressed,
              customKeyHandler: onKey,
              focusScale: 1,
              child: content,
            ),
    );
  }
}
