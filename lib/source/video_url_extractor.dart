/// Video URL extraction and validation utilities.
abstract final class VideoUrlExtractor {
  /// Literal HTTP(S) and protocol-relative URLs in page content.
  static final _linkPattern = RegExp(
    r'''(?:https?:)?(?:/|\\/|\\u002f){2}(?:[^\s"'<>\\&]|&(?!(?:quot|apos|#34|#39|#x22|#x27);)|\\(?:/|u0026|u002f))+''',
    caseSensitive: false,
  );

  // The WebView observer uses the same path and query patterns on browser URLs.
  static final videoFilePath = RegExp(
    r'\.(?:mp4|flv|mkv|avi|ts|mknvideo)$',
    caseSensitive: false,
  );

  static final nonMediaPath = RegExp(
    r'advertisement|/ads?/|(?:^|[/_.-])ad\.(?:mp4|m3u8)(?:/|$)|poster|thumbnail|tplv-|~tplv|loading\.|ploading|(?:pre|mid|post)roll|commercial|promo\.|banner|\.(?:jpe?g|png|webp|gif|bmp|svg|ico)(?:/|$)',
    caseSensitive: false,
  );

  static final _cdnHost = RegExp(
    r'(?:^|\.)(?:xhscdn\.com|douyinvod\.com|photo\.qq\.com|ctyunxs\.cn)$'
    r'|sign\.byte(?:tos|img)|bytefcdn|bytedance',
  );
  static final _signatureQuery = RegExp(
    r'(?:^|&)(?:(?:x-amz-(?:signature|algorithm|credential)|dis_[kt]|AWSAccessKeyId)=[^&]+'
    r'|verify=\d{9,}|sign=[^&]+(?::|%3a)\d{9,}(?:&|$))',
    caseSensitive: false,
  );

  static final mimeQuery = RegExp(
    r'(?:^|&)mime(?:_type)?=(image|video)(?:/|%2f|&|$)',
    caseSensitive: false,
  );

  static final playlistQuery = RegExp(
    r'(?:^|&)(?:type=m3u8|mode=playlist)(?:&|$)',
    caseSensitive: false,
  );

  static bool _isPlaylist(Uri uri, String path) =>
      path.endsWith('.m3u8') ||
      path.contains('/index/listres/') ||
      playlistQuery.hasMatch(uri.query) ||
      path.contains('/hls/') &&
          path.indexOf('.', path.lastIndexOf('/') + 1) < 0;

  static bool isHlsUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && _isPlaylist(uri, uri.path.toLowerCase());
  }

  static bool isSignedCdnUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && _isSignedCdn(uri, uri.path.toLowerCase());
  }

  static bool _isSignedCdn(Uri uri, String path) =>
      _cdnHost.hasMatch(uri.host) ||
      path.contains('/video/tos/') ||
      path.contains('/tos-cn-v-') ||
      (uri.host == 'byteimg.com' || uri.host.endsWith('.byteimg.com')) &&
          (path.startsWith('/tos-') || path.startsWith('/x-signature')) ||
      _signatureQuery.hasMatch(uri.query);

  /// 按需生成 / 临时缓存形态的媒体路径：`/temp/2607/01.mp4`、`/cache/...`、
  /// `/dlink/...` 等。
  ///
  /// 这类地址常常在首次播放时才落盘、过一段时间又被回收：首包 404 只说明
  /// 「现在还没有」，不足以判定死链——等几秒同一地址就能播。
  static final _onDemandPathRegex = RegExp(
    r'/(?:temp|tmp|cache|cached|dlink|transcode|hls_tmp|tmpfile)(?:/|$)',
    caseSensitive: false,
  );

  static bool isOnDemandMediaPath(String url) {
    return _onDemandPathRegex.hasMatch(Uri.tryParse(url)?.path ?? '');
  }

  static VideoUrlKind classify(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      return VideoUrlKind.nonMedia;
    }
    final path = uri.path.toLowerCase();
    final mime = mimeQuery.firstMatch(uri.query)?[1]?.toLowerCase();
    if (mime == 'image' || path.contains('/image/')) {
      return VideoUrlKind.nonMedia;
    }
    if (path.contains('/index/listres/')) return VideoUrlKind.playlist;
    final signed = _isSignedCdn(uri, path);
    if (!signed &&
        (nonMediaPath.hasMatch(path) ||
            uri.host == 'byteimg.com' ||
            uri.host.endsWith('.byteimg.com'))) {
      return VideoUrlKind.nonMedia;
    }
    if (_isPlaylist(uri, path)) return VideoUrlKind.playlist;
    if (signed ||
        videoFilePath.hasMatch(path) ||
        mime == 'video' ||
        _storageHost.hasMatch(uri.host)) {
      return VideoUrlKind.video;
    }
    return _pagePath.hasMatch(path)
        ? VideoUrlKind.nonMedia
        : VideoUrlKind.unknown;
  }

  static final _storageHost = RegExp(
    r'(?:\.(?:aliyuncs|myqcloud)\.com$|cloudflarestorage|objstorage)',
    caseSensitive: false,
  );

  /// 网页/播放页形态：`/play/`、`/vod/`、`detail`、`*.html` 等。
  static final _pagePath = RegExp(
    r'/(?:play|video|vod|bangumi|detail|ep|episode|watch)/|'
    r'\.(?:html?|php|aspx?|jsp)(?:/|$)',
    caseSensitive: false,
  );

  /// 单趟反转义常见的 JS/HTML 转义序列。
  static final _escapePattern = RegExp(
    r'''\\u002[fF]|\\u0026|\\"|\\'|\\/|\\\\|&amp;|&quot;''',
  );

  static const _escapeMap = {
    r'\u002F': '/',
    r'\u002f': '/',
    r'\u0026': '&',
    r'\"': '"',
    r"\'": "'",
    r'\/': '/',
    r'\\': r'\',
    '&amp;': '&',
    '&quot;': '"',
  };

  static String _normalizeUrlText(String text) {
    if (!text.contains(r'\') && !text.contains('&')) return text;
    return text.replaceAllMapped(_escapePattern, (m) => _escapeMap[m[0]]!);
  }

  /// Extract literal media links; HLS is preferred over the first other link.
  /// Encoded values and player query parameters must be handled by the rule.
  static String extractBest(String content, String pageUrl) {
    String? first;
    for (final match in _linkPattern.allMatches(content)) {
      final raw = _normalizeUrlText(match[0]!);
      final url = raw.startsWith('//') ? toAbsolute(raw, pageUrl) : raw;
      switch (classify(url)) {
        case VideoUrlKind.playlist:
          return url;
        case VideoUrlKind.video:
          first ??= url;
        case VideoUrlKind.unknown:
          // A rule may supply a whole extensionless media endpoint.
          if (match.start == 0 && match.end == content.length) return url;
        case VideoUrlKind.nonMedia:
          break;
      }
    }
    return first ?? '';
  }

  /// Batch callers can reuse the parsed form of [baseUrl] across relative links.
  static String toAbsolute(String url, String baseUrl, {Uri? parsedBase}) {
    url = url.trim();
    if (url.isEmpty) return url;
    try {
      final uri = Uri.parse(url);
      if (uri.hasScheme) return url;
      return (parsedBase ?? Uri.parse(baseUrl)).resolveUri(uri).toString();
    } on FormatException {
      return '';
    }
  }

  static String normalizeResolvedUrl(String url, String pageUrl) {
    if (url.isEmpty) return '';
    var text = _normalizeUrlText(url).trim();
    if (text.length > 1 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      text = text.substring(1, text.length - 1);
    }

    return text.trimLeft().toLowerCase().startsWith('blob:')
        ? ''
        : toAbsolute(text, pageUrl);
  }
}

enum VideoUrlKind { playlist, video, nonMedia, unknown }

bool isTorrentLink(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.isScheme('magnet') || uri.path.toLowerCase().endsWith('.torrent'));
}

/// 线路 token / 媒体 URL 的就绪分类。
enum MediaTokenKind {
  /// m3u8 / mp4 / 签名 CDN / 对象存储等，可直接交给播放器。
  directMedia,

  /// magnet / torrent。
  torrent,

  /// 需要走源适配器 `resolvePlaybackMedia` 再取真实地址。
  needsResolve,

  empty;

  /// 分类单条线路 token。
  static MediaTokenKind classify(String? token) {
    final value = token?.trim() ?? '';
    if (value.isEmpty) return empty;
    if (isTorrentLink(value)) return torrent;
    if (VideoUrlExtractor.classify(value)
        case VideoUrlKind.video || VideoUrlKind.playlist) {
      return directMedia;
    }
    return needsResolve;
  }
}
