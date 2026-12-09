import 'package:async/async.dart' show StreamGroup;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

export 'package:media_kit/media_kit.dart' show SubtitleTrack;

/// The video texture and subtitles belong to the same renderer instance.
class PlaybackVideoOutput {
  PlaybackVideoOutput(this._player, VideoControllerConfiguration configuration)
    : video = VideoController(_player, configuration: configuration);

  final Player _player;
  final VideoController video;
  List<String> get subtitleLines => _player.state.subtitle;
  Stream<List<String>> get subtitleChanges => _player.stream.subtitle;
  ({List<SubtitleTrack> available, String selected}) get subtitleTracks => (
    available: _player.state.tracks.subtitle,
    selected: _player.state.track.subtitle.id,
  );

  late final trackChanges = StreamGroup.mergeBroadcast<Object>([
    _player.stream.tracks,
    _player.stream.track.map((track) => track.subtitle.id).distinct(),
  ]).map((_) => subtitleTracks);
}
