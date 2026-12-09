import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/source/runtime/source_operation.dart';

typedef PreparedPlaybackMedia = ({
  String url,
  Map<String, String>? headers,
  String castUrl,
  String timeline,
  int? keepAlive,
});

/// Resolves the selected line. Casting uses the upstream URL while the local
/// player may need a proxy URL, headers and a filtered timeline.
Future<PreparedPlaybackMedia> resolvePlaybackMedia(
  PlaybackContent content, {
  required void Function(String) onNotice,
  bool? filterHlsAds,
}) async {
  if (!content.isAdapter) {
    final local = content.isLocalSource;
    final url = local
        ? content.localFilePath
        : await content.resolveEpisodeUrl(content.currPlayIndex);
    SourceOperation.check();
    if (url == null || url.isEmpty) throw Exception('无法获取视频播放地址');
    return (
      url: url,
      headers: local ? content.localHttpHeaders : null,
      castUrl: local ? '' : url,
      timeline: 'original',
      keepAlive: null,
    );
  }

  final adapter = await content.prepareAdapterSource();
  SourceOperation.check();
  content.stopAdapterPlaybackKeepAlive();
  final media = await content.resolveAdapterPlaybackMedia(adapter);
  SourceOperation.check();
  if (media.url.isEmpty) throw Exception('无法获取视频播放地址');
  final keepAlive = await content.startAdapterPlaybackKeepAlive(
    adapter,
    media.url,
  );
  try {
    SourceOperation.check();
    var timeline = 'original';
    final playable = await adapter.preparePlaybackMedia(
      media,
      filterHlsAds: filterHlsAds,
      onTimelinePrepared: (key) => timeline = key,
      onHlsAdFilterStatus: onNotice,
    );
    SourceOperation.check();
    return (
      url: playable.url,
      headers: playable.httpHeaders,
      castUrl: media.url,
      timeline: timeline,
      keepAlive: keepAlive,
    );
  } catch (_) {
    content.stopAdapterPlaybackKeepAlive(keepAlive);
    rethrow;
  }
}
