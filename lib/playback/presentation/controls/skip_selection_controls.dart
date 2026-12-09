import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/domain/skip_segment.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/utils/format_utils.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/value_selector.dart';

import 'skip_segment_track.dart';

/// The normal player seekbar becomes a range selector while editing.
class SkipSelectionControls extends StatelessWidget {
  const SkipSelectionControls({
    required this.controller,
    this.onFullscreen,
    this.isFullScreen = false,
    super.key,
  });
  final PlaybackController controller;
  final VoidCallback? onFullscreen;
  final bool isFullScreen;

  Future<void> _save({bool allEpisodes = false}) async {
    try {
      if (await controller.finishSkipSelection(allEpisodes: allEpisodes)) {
        showSnackBar(allEpisodes ? '区间已应用到同片源线路的全集' : '区间已保存到本机');
      }
    } catch (error) {
      showSnackBar('保存失败：$error', isError: true);
    }
  }

  @override
  Widget build(
    BuildContext context,
  ) => ValueSelector<SkipSelection?, ({String type, bool saving, int durationMs})?>(
    valueListenable: controller.skipSelection,
    select: (selection) => selection == null
        ? null
        : (
            type: selection.type,
            saving: selection.saving,
            durationMs: selection.durationMs,
          ),
    builder: (context, selection) {
      if (selection == null) return const SizedBox.shrink();
      final color = SkipSegmentColors.forType(selection.type);
      final colors = Theme.of(context).colorScheme;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !selection.saving) controller.cancelSkipSelection();
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (!selection.saving) controller.cancelSkipSelection();
            },
          },
          child: Material(
            color: Colors.black.withValues(alpha: 0.58),
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final narrow =
                      constraints.maxWidth < 520 ||
                      MediaQuery.textScalerOf(context).scale(1) > 1.3;
                  final selector = SegmentedButton<String>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      selectedForegroundColor: Colors.black,
                      selectedBackgroundColor: color,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    segments: const [
                      ButtonSegment(value: 'op', label: Text('片头')),
                      ButtonSegment(value: 'ed', label: Text('片尾')),
                    ],
                    selected: {selection.type},
                    onSelectionChanged: selection.saving
                        ? null
                        : (value) =>
                              controller.beginSkipSelection(value.single),
                  );
                  final actions = Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        key: const ValueKey('cancel-skip-selection'),
                        onPressed: selection.saving
                            ? null
                            : controller.cancelSkipSelection,
                        child: const Text(
                          '取消',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      FilledButton(
                        key: const ValueKey('save-skip-selection'),
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                        ),
                        onPressed: selection.saving ? null : () => _save(),
                        child: Text(selection.saving ? '保存中' : '完成'),
                      ),
                      PopupMenuButton<bool>(
                        key: const ValueKey('save-skip-selection-scope'),
                        tooltip: '保存范围',
                        enabled:
                            !selection.saving &&
                            controller.skipContext?.seriesLocalKey != null,
                        iconColor: Colors.white,
                        onSelected: (allEpisodes) =>
                            _save(allEpisodes: allEpisodes),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: true,
                            child: Text(
                              '${selection.type == 'op' ? '片头' : '片尾'}应用到全集',
                            ),
                          ),
                        ],
                      ),
                    ],
                  );
                  return SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          children: [
                            selector,
                            if (!narrow)
                              Text(
                                '拖动两端选择${selection.type == 'op' ? '片头' : '片尾'}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                            actions,
                          ],
                        ),
                        Row(
                          children: [
                            ValueSelector<PlaybackCoreState, bool>(
                              valueListenable: controller.core,
                              select: (state) => state.playing,
                              builder: (context, playing) => IconButton(
                                tooltip: playing ? '暂停' : '播放',
                                onPressed: selection.saving
                                    ? null
                                    : controller.togglePlayback,
                                color: Colors.white,
                                icon: Icon(
                                  playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                              ),
                            ),
                            if (!narrow)
                              Padding(
                                padding: const EdgeInsets.only(right: 12),
                                child: ValueSelector<PlaybackTimelineState, int>(
                                  valueListenable: controller.timeline,
                                  select: (state) => state.position.inSeconds,
                                  builder: (context, seconds) => Text(
                                    '${Duration(seconds: seconds).toTimeString()} / ${Duration(milliseconds: selection.durationMs).toTimeString()}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            Expanded(child: _rangeSlider(color)),
                            if (onFullscreen != null)
                              IconButton(
                                tooltip: isFullScreen ? '退出全屏' : '全屏',
                                onPressed: selection.saving
                                    ? null
                                    : onFullscreen,
                                color: Colors.white,
                                icon: Icon(
                                  isFullScreen
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _rangeSlider(Color color) => ValueListenableBuilder<SkipSelection?>(
    valueListenable: controller.skipSelection,
    builder: (context, selection, _) {
      if (selection == null) return const SizedBox.shrink();
      final range = selection.range;
      // 刻度按秒显示，未拖动的端点仍使用原始毫秒值。
      final duration = selection.durationMs;
      final steps = (duration / 1000).ceil();
      final startTick = range.startMs ~/ 1000;
      final endTick = (range.endMs / 1000).ceil();
      final start = Duration(milliseconds: range.startMs).toTimeString();
      final end = Duration(milliseconds: range.endMs).toTimeString();
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 6,
              activeTrackColor: color,
              inactiveTrackColor: Colors.white24,
              thumbColor: color,
              overlayColor: color.withValues(alpha: 0.16),
              minThumbSeparation: 0,
              showValueIndicator: ShowValueIndicator.onDrag,
              rangeThumbShape: const HandleRangeSliderThumbShape(),
              thumbSize: const WidgetStatePropertyAll(Size(8, 24)),
            ),
            child: RangeSlider(
              key: ValueKey('skip-range-${selection.type}'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              max: steps.toDouble(),
              divisions: steps,
              values: RangeValues(startTick.toDouble(), endTick.toDouble()),
              labels: RangeLabels('起点 $start', '终点 $end'),
              semanticFormatterCallback: (value) {
                final tick = value.round();
                if (tick == startTick) return start;
                if (tick == endTick) return end;
                return Duration(
                  milliseconds: (tick * 1000).clamp(0, duration),
                ).toTimeString();
              },
              onChanged: selection.saving
                  ? null
                  : (values) {
                      final start = values.start.round();
                      final end = values.end.round();
                      controller.updateSkipSelection(
                        start == startTick
                            ? range.startMs
                            : (start * 1000).clamp(0, range.endMs - 1),
                        end == endTick
                            ? range.endMs
                            : (end * 1000).clamp(range.startMs + 1, duration),
                      );
                    },
            ),
          ),
          // A single readout stays legible even when two endpoints are close together.
          Text(
            '$start – $end',
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      );
    },
  );
}
