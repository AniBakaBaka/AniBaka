import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/services/torrent/torrent_model.dart';

/// 线路 token / 媒体 URL 的就绪分类。
enum MediaTokenKind {
  /// m3u8 / mp4 / 签名 CDN / 对象存储等，可直接交给播放器。
  directMedia,

  /// magnet / torrent。
  torrent,

  /// 需要走源适配器 `resolvePlaybackMedia` 再取真实地址。
  needsResolve,

  empty,
}

class MediaReadiness {
  MediaReadiness._();

  /// 分类单条线路 token。
  static MediaTokenKind classify(String? token) {
    final value = token?.trim() ?? '';
    if (value.isEmpty) return MediaTokenKind.empty;
    if (isTorrentLink(value)) return MediaTokenKind.torrent;
    if (VideoUrlExtractor.classify(value)
        case VideoUrlKind.video || VideoUrlKind.playlist) {
      return MediaTokenKind.directMedia;
    }
    return MediaTokenKind.needsResolve;
  }
}
