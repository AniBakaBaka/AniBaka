import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/utils/format_utils.dart';

enum PlayerLevel { volume, brightness }

const _animation = Duration(milliseconds: 200);
const _toastWidth = 112.0;
const _toastGap = 8.0;
const _textStyle = TextStyle(
  color: Colors.white,
  fontSize: 13,
  fontWeight: FontWeight.w500,
  letterSpacing: 0.5,
);

final _decoration = BoxDecoration(
  color: Colors.black.withValues(alpha: 0.7),
  borderRadius: BorderRadius.circular(32),
  border: Border.all(color: Colors.white.withValues(alpha: 0.1), width: 0.5),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: 0.15),
      blurRadius: 4,
      offset: const Offset(0, 2),
    ),
  ],
);

class PlayerGestureFeedback extends StatelessWidget {
  const PlayerGestureFeedback({
    required this.controller,
    required this.feedback,
    super.key,
  });

  final PlaybackController controller;
  final ValueListenable<({PlayerLevel? control, int seekSeconds})> feedback;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller.overlay,
      controller.seekPreview,
      feedback,
    ]),
    builder: (context, _) {
      final overlay = controller.overlay.value;
      final preview = controller.seekPreview.value;
      final total = controller.timeline.value.duration;
      final (:control, :seekSeconds) = feedback.value;
      final both = overlay.doubleSpeed && preview != null;
      final rate = overlay.doubleSpeed ? overlay.longPressRate : 0.0;
      final (direction, icon) = switch (rate) {
        < 0 => ('快退', Icons.fast_rewind_rounded),
        0 => ('暂停', Icons.pause_rounded),
        _ => ('快进', Icons.fast_forward_rounded),
      };
      final speed = rate.abs().toStringAsFixed(rate % 1 == 0 ? 0 : 1);
      final bold = _textStyle.copyWith(fontWeight: FontWeight.bold);
      Widget label(IconData icon, String text) => Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Icon(icon, color: Colors.white, size: 16),
          Text(text, style: bold),
        ],
      );

      return Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: FractionalTranslation(
                translation: const Offset(0, 0.3),
                child: SizedBox(
                  width: _toastWidth * 2 + _toastGap,
                  height: 36,
                  child: Stack(
                    children: [
                      _toast(
                        overlay.doubleSpeed,
                        both ? -1 : 0,
                        label(icon, '$direction ${speed}x'),
                      ),
                      _toast(
                        preview != null,
                        both ? 1 : 0,
                        preview == null
                            ? const SizedBox.shrink()
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    preview.toTimeString(
                                      reference: total,
                                      includeDays: true,
                                    ),
                                    style: bold,
                                  ),
                                  Text(
                                    ' / ',
                                    style: _textStyle.copyWith(
                                      color: Colors.white54,
                                    ),
                                  ),
                                  Text(
                                    total.toTimeString(includeDays: true),
                                    style: _textStyle.copyWith(
                                      color: Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          for (final level in PlayerLevel.values)
            Align(
              alignment: level == PlayerLevel.volume
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: AnimatedOpacity(
                opacity: control == level ? 1 : 0,
                duration: _animation,
                curve: Curves.easeOutCubic,
                child: Container(
                  width: 28,
                  height: 170,
                  margin: level == PlayerLevel.volume
                      ? const EdgeInsets.only(right: 24)
                      : const EdgeInsets.only(left: 24),
                  child: Column(
                    children: [
                      Icon(
                        level == PlayerLevel.volume
                            ? Icons.volume_up_rounded
                            : Icons.brightness_6_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: RotatedBox(
                          quarterTurns: 3,
                          child: LinearProgressIndicator(
                            value:
                                (level == PlayerLevel.volume
                                        ? overlay.volume
                                        : overlay.brightness)
                                    .clamp(0, 1),
                            minHeight: 6,
                            color: Colors.white,
                            backgroundColor: Colors.black38,
                            borderRadius: BorderRadius.circular(3),
                            stopIndicatorRadius: 0,
                            trackGap: 0,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (seekSeconds != 0)
            IgnorePointer(
              child: Align(
                alignment: seekSeconds < 0
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: FractionallySizedBox(
                  widthFactor: 0.5,
                  child: Center(
                    child: Container(
                      decoration: _decoration,
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: label(
                        seekSeconds < 0
                            ? Icons.fast_rewind_rounded
                            : Icons.fast_forward_rounded,
                        '${seekSeconds < 0 ? '快退' : '快进'} ${seekSeconds.abs()} 秒',
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _toast(bool visible, double x, Widget child) => AnimatedAlign(
    alignment: Alignment(x, 0),
    curve: Curves.easeOutCubic,
    duration: _animation,
    child: AnimatedOpacity(
      curve: Curves.easeInOut,
      opacity: visible ? 1 : 0,
      duration: _animation,
      child: Container(
        decoration: _decoration,
        height: 36,
        width: _toastWidth,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        child: FittedBox(fit: BoxFit.scaleDown, child: child),
      ),
    ),
  );
}

class PlayerErrorIndicator extends StatelessWidget {
  const PlayerErrorIndicator({
    required this.controller,
    required this.showError,
    this.onSearch,
    this.onAiRepair,
    super.key,
  });

  final PlaybackController controller;
  final bool showError;
  final VoidCallback? onSearch;
  final VoidCallback? onAiRepair;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<PlaybackCoreState>(
        valueListenable: controller.core,
        builder: (context, core, _) {
          if (!core.failed || !showError) return const SizedBox.shrink();
          final style = OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.white10,
            side: const BorderSide(color: Colors.white24),
          );
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  onAiRepair == null
                      ? '播放失败，请换源或到 BAKA 报错'
                      : '播放失败，请换源或使用 AI 修复',
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    if (onSearch != null &&
                        controller.mediaInfo.value.title.isNotEmpty)
                      OutlinedButton.icon(
                        style: style,
                        onPressed: onSearch,
                        icon: const Icon(Icons.search_rounded, size: 18),
                        label: const Text('搜索番剧源'),
                      ),
                    if (onAiRepair != null)
                      OutlinedButton.icon(
                        style: style,
                        onPressed: onAiRepair,
                        icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                        label: const Text('AI 修复当前源'),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      );
}
