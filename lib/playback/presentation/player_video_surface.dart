import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_video_output.dart';
import 'package:baka/widgets/common/value_selector.dart';

class PlayerVideoSurface extends StatelessWidget {
  const PlayerVideoSurface({
    required this.controller,
    required this.size,
    super.key,
  });

  final PlaybackController controller;
  final Size size;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlaybackVideoOutput?>(
      valueListenable: controller.videoOutput,
      builder: (context, output, _) {
        if (output == null) {
          return const Center(
            child: SizedBox.square(
              dimension: 32,
              child: CircularProgressIndicator(color: Colors.white),
            ),
          );
        }
        return Stack(
          key: ObjectKey(output),
          fit: StackFit.expand,
          children: [
            ValueSelector<PlaybackPreferences, BoxFit>(
              valueListenable: controller.preferences,
              select: (state) => state.videoFit,
              builder: (context, fit) =>
                  ValueSelector<VideoEnhancementMode, FilterQuality>(
                    valueListenable: controller.enhancement,
                    select: (mode) =>
                        Platform.isAndroid && mode != VideoEnhancementMode.off
                        ? FilterQuality.medium
                        : FilterQuality.low,
                    builder: (context, quality) => Video(
                      controller: output.video,
                      fit: fit,
                      controls: NoVideoControls,
                      pauseUponEnteringBackgroundMode: false,
                      resumeUponEnteringForegroundMode: false,
                      filterQuality: quality,
                      subtitleViewConfiguration:
                          const SubtitleViewConfiguration(visible: false),
                    ),
                  ),
            ),
            ValueSelector<PlaybackPreferences, SubtitleConfig?>(
              valueListenable: controller.preferences,
              select: (state) =>
                  state.showSubtitle ? state.subtitleConfig : null,
              builder: (context, cfg) {
                if (cfg == null) return const SizedBox.shrink();
                final scaler = TextScaler.linear(
                  math.sqrt(
                    (size.width * size.height / (1920 * 1080)).clamp(0, 1),
                  ),
                );
                final style = TextStyle(
                  height: 1.5,
                  fontSize: cfg.fontSize,
                  fontFamily: cfg.fontFamily.isEmpty ? null : cfg.fontFamily,
                  letterSpacing: 0.5,
                  color: cfg.fontColor.withValues(
                    alpha: cfg.fontColor.a * cfg.opacity,
                  ),
                  fontWeight: cfg.bold ? FontWeight.w700 : FontWeight.w500,
                  backgroundColor: cfg.backgroundColor,
                  shadows: [
                    if (cfg.borderWidth > 0)
                      Shadow(
                        blurRadius: cfg.borderWidth * 2,
                        color: cfg.borderColor,
                        offset: const Offset(0, 1),
                      ),
                  ],
                );
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: Align(
                    alignment: Alignment(0, cfg.position / 50 - 1),
                    child: StreamBuilder<List<String>>(
                      stream: output.subtitleChanges,
                      initialData: output.subtitleLines,
                      builder: (context, snapshot) => Text(
                        snapshot.requireData
                            .where((line) => line.trim().isNotEmpty)
                            .join('\n'),
                        textAlign: TextAlign.center,
                        textScaler: scaler,
                        style: style,
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}
