import 'package:flutter/material.dart';

import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/features/skip/skip_segment.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/widgets/common/value_selector.dart';

/// Skip actions and episode-two opt-in share one anchored surface.
class PlayerPrompts extends StatelessWidget {
  const PlayerPrompts({
    required this.controller,
    required this.overlay,
    required this.skips,
    required this.onNextEpisode,
    this.isWideLayout = false,
    this.isTvLayout = false,
    super.key,
  });

  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final SkipCoordinator skips;
  final VoidCallback? onNextEpisode;
  final bool isWideLayout;
  final bool isTvLayout;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 8, isWideLayout ? 32 : 16, 4),
        child: Align(
          alignment: Alignment.topRight,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              skips.prompt,
              overlay.state,
              controller.controlPolicy,
            ]),
            builder: (context, _) {
              final prompt = skips.prompt.value;
              final overlayState = overlay.value;
              final hidden =
                  overlayState.controlsLocked || overlayState.showDanmakuInput;
              if (hidden || !controller.canControlPlayback) {
                return const SizedBox.shrink();
              }
              if (prompt.showSuggestion) {
                void dismiss() => skips.answerSuggestion(false);
                return _notice(
                  context,
                  key: const ValueKey('skip-suggestion'),
                  icon: Icons.fast_forward_rounded,
                  text: '自动跳过片头片尾？',
                  compact: true,
                  onClose: dismiss,
                  actions: [
                    _button(context, '暂不', dismiss),
                    _button(
                      context,
                      '开启',
                      () => skips.answerSuggestion(true),
                      filled: true,
                    ),
                  ],
                );
              }
              final skip = prompt.state;
              if (skip == SkipState.idle) {
                return const SizedBox.shrink();
              }
              final label = prompt.label;
              final automatic = prompt.automatic;
              final waiting = skip == SkipState.waiting;
              final canUndo = skip == SkipState.showingCancel;
              return ValueSelector<PlaybackPreferences, bool>(
                valueListenable: controller.preferences,
                select: (preferences) => preferences.showNextEpisodeButton,
                builder: (context, showNext) {
                  final next =
                      label == '片尾' && showNext && onNextEpisode != null;
                  if (skip == SkipState.ending && !next) {
                    return const SizedBox.shrink();
                  }
                  return _notice(
                    context,
                    key: const ValueKey('skip-notice'),
                    icon: Icons.skip_next_rounded,
                    text: waiting
                        ? '$label播放中'
                        : '${automatic ? '已自动跳过' : '已跳过'}$label',
                    onClose: skips.dismiss,
                    actions: [
                      if (waiting) _button(context, '跳过', skips.jump),
                      if (canUndo) _button(context, '撤销', skips.undo),
                      if (next)
                        _button(context, '下一集', () {
                          skips.dismiss();
                          onNextEpisode!();
                        }, leading: _endingCountdown()),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  double get _fontSize => isTvLayout ? 15 : (isWideLayout ? 13 : 12);
  double get _buttonSize => isTvLayout ? 48 : (isWideLayout ? 32 : 40);

  TextStyle _textStyle(BuildContext context) =>
      Theme.of(context).textTheme.labelLarge!.copyWith(
        color: Colors.white,
        fontSize: _fontSize,
        fontWeight: FontWeight.w500,
      );

  Widget _notice(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String text,
    required List<Widget> actions,
    required VoidCallback onClose,
    bool compact = false,
  }) => ConstrainedBox(
    key: key,
    constraints: BoxConstraints(
      maxWidth: isTvLayout ? 420 : (compact ? 310 : 340),
    ),
    child: Material(
      color: Colors.black.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(isWideLayout ? 16 : 12),
        side: BorderSide(
          color: Colors.white.withValues(alpha: 0.08),
          width: 0.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        liveRegion: true,
        container: true,
        child: SingleChildScrollView(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              10,
              isWideLayout ? 4 : 2,
              2,
              isWideLayout ? 4 : 2,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: OverflowBar(
                    alignment: MainAxisAlignment.start,
                    overflowAlignment: OverflowBarAlignment.end,
                    spacing: 4,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, color: Colors.white, size: 18),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(text, style: _textStyle(context)),
                          ),
                        ],
                      ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 4,
                        children: actions,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  constraints: BoxConstraints.tightFor(
                    width: _buttonSize,
                    height: _buttonSize,
                  ),
                  onPressed: onClose,
                  icon: const Icon(
                    Icons.close_rounded,
                    semanticLabel: '关闭提示',
                    size: 16,
                    color: Color(0xFFD4DCE5),
                  ),
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.standard,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _button(
    BuildContext context,
    String label,
    VoidCallback onPressed, {
    bool filled = false,
    Widget? leading,
  }) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: const Color(0xFFACD5F2),
      backgroundColor: filled ? const Color(0xFF30465F) : null,
      minimumSize: Size(_buttonSize, _buttonSize),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      textStyle: _textStyle(context),
      shape: const StadiumBorder(),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (leading != null) ...[leading, const SizedBox(width: 4)],
        Text(label),
      ],
    ),
  );

  /// Uses playback time, so pausing, buffering and seeking also update the ring.
  Widget _endingCountdown() => ValueSelector<PlaybackTimelineState, (int, int)>(
    valueListenable: controller.timeline,
    select: (state) => (
      ((state.duration - state.position).inMilliseconds + 999) ~/ 1000,
      state.duration.inMilliseconds,
    ),
    builder: (context, time) {
      final seconds = time.$1 < 0 ? 0 : time.$1;
      final ending = skips.data.value.segments
          .where((segment) => segment.type == 'ed' && segment.fits(time.$2))
          .firstOrNull;
      final total = time.$2 - (ending?.startMs ?? 0);
      return Semantics(
        label: '距离下一集还有 $seconds 秒',
        child: ExcludeSemantics(
          child: SizedBox.square(
            dimension: 26,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: CircularProgressIndicator(
                    value: total > 0
                        ? (seconds * 1000 / total).clamp(0.0, 1.0)
                        : 0,
                    strokeWidth: 2,
                    backgroundColor: Colors.white.withValues(alpha: 0.16),
                    color: const Color(0xFFACD5F2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$seconds',
                      style: const TextStyle(fontSize: 10),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
