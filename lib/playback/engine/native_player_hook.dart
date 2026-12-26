import 'package:media_kit/media_kit.dart';

/// Backend extension hook attached to a [PlaybackController] (such as Windows
/// AI upscaling / frame-interpolation pipelines) without coupling the media
/// engine to a concrete enhancement feature.
abstract interface class NativePlayerHook {
  String? get hwdecOverride => null;
  void onAttach(Player player) {}
  Future<void> onConfigure() async {}
  void onBeginMedia() {}
  void onPlayingChanged(bool playing) {}
  void onUserPause() {}
  void onNativeLog(String prefix, String level, String text) {}
  bool ownsError(String error) => false;
  Future<void> dispose() async {}
}
