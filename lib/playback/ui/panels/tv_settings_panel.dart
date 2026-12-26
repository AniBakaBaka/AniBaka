import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/features/danmaku/danmaku_controller.dart';
import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/features/skip/skip_segments_panel.dart';
import 'package:baka/playback/engine/mpv_configuration.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_settings.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/controls/player_info_hud.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/theme.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';

class TvSettingsPanel extends StatefulWidget {
  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final DanmakuController danmaku;
  final SkipCoordinator skips;
  final VoidCallback onClose;

  const TvSettingsPanel({
    required this.controller,
    required this.overlay,
    required this.danmaku,
    required this.skips,
    required this.onClose,
    super.key,
  });

  @override
  State<TvSettingsPanel> createState() => _TvSettingsPanelState();
}

class _TvSettingsPanelState extends State<TvSettingsPanel> {
  final _fontOptions = AppFonts.fontOptions;
  final _hwdecOptions = PlaybackSettingsService.hwdecModeLabelsForPlatform;
  PlaybackController get _ctrl => widget.controller;
  PlayerOverlayController get _overlay => widget.overlay;
  DanmakuController get _danmaku => widget.danmaku;
  SkipCoordinator get _skips => widget.skips;

  DanmakuController? _editedOptions;

  void _setDanmakuOption(DanmakuOption option) {
    _editedOptions = _danmaku..updateOption(option);
  }

  @override
  void didUpdateWidget(covariant TvSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != _ctrl) {
      _editedOptions?.saveOption();
      _editedOptions = null;
    }
  }

  @override
  void dispose() {
    _editedOptions?.saveOption();
    super.dispose();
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
                    _overlay.state,
                    (o) => o.showDanmaku,
                    (_, next) => _overlay.setDanmakuVisible(next),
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
                    min: DanmakuSettingBounds.minFontSize,
                    max: DanmakuSettingBounds.maxFontSize,
                    step: 2,
                    onChanged: (o, next) =>
                        _setDanmakuOption(o.copyWith(fontSize: next)),
                  ),
                  _number(
                    Icons.opacity,
                    '弹幕透明度',
                    _danmaku.options,
                    (o) => o.opacity,
                    label: formatPercent,
                    min: DanmakuSettingBounds.minOpacity,
                    max: DanmakuSettingBounds.maxOpacity,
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
                    label: formatPercent,
                    min: 0.25,
                    max: DanmakuSettingBounds.maxArea,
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
                  _number(
                    Icons.volume_up_rounded,
                    '音量',
                    _ctrl.volume,
                    (v) => v,
                    label: formatPercent,
                    min: 0,
                    max: maxPlayerVolume,
                    step: 0.1,
                    onChanged: (current, next) => _ctrl.setVolume(
                      next == 0 && current >= maxPlayerVolume
                          ? 0.0
                          : stepPlayerVolume(
                              current,
                              increase: next > current,
                              step: 0.1,
                            ),
                    ),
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
                    (_, next) => _skips.setAuto(next),
                  ),
                  _row(
                    Icons.edit_note,
                    '查看与校正区间',
                    onPressed: () =>
                        SkipSegmentsPanel.show(context, _ctrl, skips: _skips),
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
                    PlaybackSettingsService.videoRendererLabelsForPlatform,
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
    Map<String, String> options,
    ValueListenable<T> source,
    String Function(T) select,
    void Function(T, String) onChanged, {
    String? fixedValue,
  }) {
    final keys = options.keys.toList(growable: false);
    return ValueSelector<T, String>(
      valueListenable: source,
      select: select,
      builder: (_, value) {
        if (value == fixedValue) {
          return _row(icon, title, trailing: Text(value));
        }
        final index = keys.indexOf(value);
        return _stepper(
          icon,
          title,
          options[value] ?? value,
          index > 0,
          index < options.length - 1,
          (direction, cycle) {
            final state = source.value;
            final key = select(state);
            if (key == fixedValue) return;
            final current = keys.indexOf(key);
            final next = cycle
                ? (current + 1) % options.length
                : current + direction;
            if (next >= 0 && next < options.length && next != current) {
              onChanged(state, keys[next]);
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
    Widget arrow(IconData icon, bool enabled) => Icon(
      icon,
      size: 20,
      color: enabled
          ? context.tvTextSecondaryColor
          : context.tvHighlightColor(0.15),
    );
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
          arrow(Icons.chevron_left, canDecrease),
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
          arrow(Icons.chevron_right, canIncrease),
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
    final secondary = context.tvTextSecondaryColor;
    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.tvHighlightColor(0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, color: secondary, size: 20),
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
                    style: TextStyle(color: secondary, fontSize: 12),
                  ),
              ],
            ),
          ),
          trailing ?? Icon(Icons.chevron_right_rounded, color: secondary),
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
