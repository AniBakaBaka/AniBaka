import 'dart:io';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/material.dart';

import 'package:baka/features/enhancement/animejanai_playback.dart';
import 'package:baka/features/enhancement/video_enhancement_settings.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/engine/playback_state.dart';
import 'package:baka/playback/ui/controls/bottom_control.dart';
import 'package:baka/playback/ui/panels/player_settings_page.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/common/platform_tooltip.dart';

/// Builds the Anime4K and Windows AnimeJaNai action buttons injected into the
/// player bottom bar slot so the core player view stays enhancement-agnostic.
List<Widget> buildEnhancementPlayerButtons(
  BuildContext context, {
  required PlaybackController controller,
  required AnimeJaNaiPlayback? animeJaNai,
  required bool isWide,
  required bool isFullscreen,
  required Future<Uint8List?> Function() captureFrame,
}) {
  if (!isFullscreen && !Platform.isWindows) return const [];

  Widget button({
    required String label,
    required bool active,
    required VoidCallback onTap,
    required VoidCallback onLongPress,
    bool busy = false,
  }) {
    final color = active
        ? Theme.of(context).colorScheme.primary
        : Colors.white70;
    return PlatformTooltip(
      message: '$label：${active ? '已开启' : '已关闭'}，长按设置',
      child: Semantics(
        button: true,
        toggled: active,
        child: OutlinedButton.icon(
          onPressed: busy ? null : onTap,
          onLongPress: onLongPress,
          style: BottomControl.actionStyle(isWide, foreground: color),
          icon: busy
              ? SizedBox.square(
                  dimension: isWide ? 18 : 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              : const Icon(Icons.auto_awesome_rounded),
          label: Text(label),
        ),
      ),
    );
  }

  final anime4kButton = ValueListenableBuilder<VideoEnhancementMode>(
    valueListenable: controller.enhancement,
    builder: (context, mode, _) {
      final enabled = mode != VideoEnhancementMode.off;
      return button(
        label: enabled ? 'Anime4K · ${mode.label}' : 'Anime4K',
        active: enabled,
        onTap: () => PlayerSettingsPage.changeEnhancement(controller),
        onLongPress: () => PlayerSettingsPage.showVideo(
          context,
          controller,
          enhancementOnly: true,
        ),
      );
    },
  );
  if (!Platform.isWindows) return [anime4kButton];

  final anime = AnimeJaNaiService.instance;
  return [
    anime4kButton,
    ListenableBuilder(
      listenable: anime,
      builder: (context, _) => button(
        label: 'AnimeJaNai',
        active: anime.enabled,
        busy: anime.busy,
        onTap: () async {
          await anime.setEnabled(!anime.enabled);
          if (context.mounted && anime.error != null) showSnackBar(anime.error!);
        },
        onLongPress: () => showPlaybackEffects(
          context,
          animeJaNai,
          captureFrame: captureFrame,
        ),
      ),
    ),
  ];
}
