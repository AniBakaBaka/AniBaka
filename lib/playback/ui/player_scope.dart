import 'package:flutter/widgets.dart';

import 'package:baka/features/danmaku/danmaku_controller.dart';
import 'package:baka/features/skip/skip_coordinator.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/session/playback_session.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';

/// Exposes the active playback collaborators down the player widget tree so
/// individual controls and sheets can consume only the pieces they need.
class PlayerScope extends InheritedWidget {
  const PlayerScope({
    required this.session,
    required super.child,
    super.key,
  });

  final PlaybackSession session;

  PlaybackController get controller => session.controller;
  PlayerOverlayController get overlay => session.overlay;
  DanmakuController get danmaku => session.danmaku;
  SkipCoordinator get skips => session.skips;

  static PlayerScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<PlayerScope>();
    assert(scope != null, 'PlayerScope not found in widget tree');
    return scope!;
  }

  static PlayerScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PlayerScope>();

  @override
  bool updateShouldNotify(PlayerScope oldWidget) =>
      !identical(session, oldWidget.session);
}
