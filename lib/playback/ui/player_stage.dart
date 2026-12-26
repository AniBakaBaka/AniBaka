import 'package:flutter/material.dart';

import 'package:baka/features/danmaku/danmaku_controller.dart';
import 'package:baka/features/danmaku/danmaku_view.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/playback/ui/player_video_surface.dart';
import 'package:baka/widgets/common/value_selector.dart';

/// Platform-neutral video viewport shared across mobile, desktop and TV
/// layouts: renders the decoded video texture + subtitles, loading indicator,
/// and optional danmaku layer without coupling to any input or control chrome.
class PlayerStage extends StatelessWidget {
  const PlayerStage({
    required this.controller,
    required this.overlay,
    required this.danmaku,
    required this.size,
    this.showDanmakuLayer = true,
    this.captureKey,
    this.loadingIndicatorSize = 20,
    super.key,
  });

  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final DanmakuController danmaku;
  final Size size;
  final bool showDanmakuLayer;
  final GlobalKey? captureKey;
  final double loadingIndicatorSize;

  @override
  Widget build(BuildContext context) {
    final surface = PlayerVideoSurface(controller: controller, size: size);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        captureKey == null
            ? surface
            : RepaintBoundary(key: captureKey, child: surface),
        ValueSelector<PlaybackCoreState, bool>(
          valueListenable: controller.core,
          select: (state) =>
              (state.loading || state.buffering) && !state.failed,
          builder: (context, loading) => loading
              ? Center(
                  child: SizedBox.square(
                    dimension: loadingIndicatorSize,
                    child: const CircularProgressIndicator(color: Colors.white),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (showDanmakuLayer)
          ValueSelector<PlayerOverlayState, bool>(
            valueListenable: overlay.state,
            select: (state) => state.showDanmaku,
            builder: (context, visible) => visible
                ? Positioned.fill(
                    top: 10,
                    child: DanmakuView(controller: danmaku),
                  )
                : const SizedBox.shrink(),
          ),
      ],
    );
  }
}
