import 'dart:convert';
import 'dart:typed_data';

final _attribute = RegExp(
  r'''[:,]\s*([A-Z0-9-]+)=(?:"([^"]*)"|'([^']*)'|([^,]*))''',
);

/// Offsets delimit the value so callers can replace it without reserializing the tag.
({int start, int end, String value})? hlsAttribute(String tag, String name) {
  for (final match in _attribute.allMatches(tag)) {
    if (match[1] == name) {
      final quoted = match[2] ?? match[3];
      final raw = quoted ?? match[4]!;
      final end = quoted == null ? match.end : match.end - 1;
      return (start: end - raw.length, end: end, value: quoted ?? raw.trim());
    }
  }
  return null;
}

class HlsPlaylist {
  HlsPlaylist.parse(this.body, this.uri) {
    if (!_header.hasMatch(body)) {
      throw const FormatException('invalid HLS manifest');
    }
  }

  final String body;
  final Uri uri;

  /// Decodes a playlist returned as bytes using the source rule's declaration.
  static String decodeManifest(
    List<int> bytes,
    Map<String, dynamic> declaration,
  ) {
    if (declaration['scheme'] != 'xor') {
      throw const FormatException('unsupported HLS manifest decoder');
    }
    final prefixBytes = utf8.encode(declaration['prefix'] as String);
    var matchesPrefix = bytes.length >= prefixBytes.length;
    for (var index = 0; matchesPrefix && index < prefixBytes.length; index++) {
      matchesPrefix = bytes[index] == prefixBytes[index];
    }
    // Plain playlists remain valid when a site changes a line back to normal HLS.
    // Unknown or corrupt responses are left for the playlist validation to reject.
    if (!matchesPrefix) return utf8.decode(bytes);
    final skipBytes = declaration['skipBytes'] as int;
    if (bytes.length <= skipBytes) {
      throw const FormatException('truncated encrypted HLS manifest');
    }

    final key = declaration['key'] as List;
    final period = declaration['period'] as int;
    final fallbackIndex = declaration['fallbackIndex'] as int;
    final xor = declaration['xor'] as int;
    final mask = List<int>.generate(
      period,
      (position) =>
          (key[position < key.length ? position : fallbackIndex] as int) ^ xor,
      growable: false,
    );
    final decoded = Uint8List(bytes.length - skipBytes);
    var position = skipBytes % period;
    for (var index = skipBytes; index < bytes.length; index++) {
      decoded[index - skipBytes] = bytes[index] ^ mask[position];
      if (++position == period) position = 0;
    }
    var manifest = utf8.decode(decoded);
    if (declaration['trimPrefixBeforeM3u8'] == true) {
      final start = manifest.indexOf('#EXTM3U');
      if (start > 0) manifest = manifest.substring(start);
    }
    return manifest;
  }

  /// A fetched play response must contain a complete media playlist.
  static HlsPlaylist? tryParseVod(String body, String base) {
    try {
      final playlist = HlsPlaylist.parse(body.trim(), Uri.parse(base));
      if (!playlist.isVod || playlist.isMaster) return null;
      for (final row in playlist.lines) {
        final line = row.text.trim();
        if (line.isNotEmpty && !line.startsWith('#')) return playlist;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  late final isMaster = masterTag.hasMatch(body);
  late final isVod = _endTag.hasMatch(body);
  late final variant = isMaster && !_renditionTag.hasMatch(body)
      ? highestVariant(body, uri)
      : null;

  static final _header = RegExp(r'^#EXTM3U(?:\r?\n|$)');
  static final masterTag = RegExp(
    r'^[ \t]*#EXT-X-(?:STREAM-INF|I-FRAME-STREAM-INF|MEDIA):',
    multiLine: true,
  );
  static final _renditionTag = RegExp(r'^[ \t]*#EXT-X-MEDIA:', multiLine: true);
  static final _endTag = RegExp(
    r'^[ \t]*#EXT-X-ENDLIST[ \t]*\r?$',
    multiLine: true,
  );
  static final _resourceTag = RegExp(
    r'^#EXT-X-(?:KEY|MAP|PART|PRELOAD-HINT|RENDITION-REPORT|MEDIA|I-FRAME-STREAM-INF|SESSION-KEY|SESSION-DATA):',
  );
  static final _segmentTag = RegExp(
    r'^#(?:EXTINF:|EXT-X-(?:PROGRAM-DATE-TIME:|BITRATE:|CUE|GAP$))',
  );

  Iterable<({int start, int end, String text})> get lines sync* {
    for (var start = 0; start < body.length;) {
      final lf = body.indexOf('\n', start);
      final end = lf < 0 ? body.length : lf + 1;
      var stop = lf < 0 ? end : lf;
      if (stop > start && body.codeUnitAt(stop - 1) == 13) stop--;
      if (stop > start) {
        yield (start: start, end: end, text: body.substring(start, stop));
      }
      start = end;
    }
  }

  static ({Uri uri, int bandwidth, String? resolution})? highestVariant(
    String body,
    Uri uri,
  ) {
    String? tag;
    ({Uri uri, int bandwidth, String? resolution})? best;
    for (final raw in LineSplitter.split(body)) {
      final line = raw.trim();
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        tag = line;
      } else if (tag != null && line.isNotEmpty && !line.startsWith('#')) {
        final bandwidth = int.tryParse(
          hlsAttribute(tag, 'BANDWIDTH')?.value ?? '',
          radix: 10,
        );
        if (bandwidth != null && bandwidth > (best?.bandwidth ?? -1)) {
          best = (
            uri: uri.resolve(line),
            bandwidth: bandwidth,
            resolution: hlsAttribute(tag, 'RESOLUTION')?.value,
          );
        }
        tag = null;
      }
    }
    return best;
  }

  /// Splices only edited spans; tags, comments and line endings keep their order.
  String render({
    Uint8List? removed,
    String Function(Uri, bool wholeSegment)? rewrite,
    bool requireHttpResources = false,
  }) {
    if (removed == null && rewrite == null) return body;
    final output = StringBuffer();
    var cursor = 0;
    void replace(int start, int end, String text) {
      output.write(body.substring(cursor, start));
      output.write(text);
      cursor = end;
    }

    var index = 0;
    var ranged = false;
    String? boundary;
    var firstTag = -1;
    for (final row in lines) {
      final raw = row.text;
      final line = raw.trim();
      if (line.isEmpty) continue;
      final drop =
          removed != null && index < removed.length && removed[index] != 0;
      var start = row.start, end = start + raw.length;
      var resource = line;
      var wholeSegment = false;
      if (line.startsWith('#')) {
        if (line.startsWith('#EXT-X-BYTERANGE:')) ranged = true;
        if (removed != null) {
          final discontinuity = line == '#EXT-X-DISCONTINUITY';
          if (discontinuity || _segmentTag.hasMatch(line)) {
            if (discontinuity) {
              boundary = drop ? body.substring(start, row.end) : null;
            }
            if (drop) {
              replace(start, row.end, '');
            } else if (firstTag < 0) {
              firstTag = start;
            }
            continue;
          }
        }
        if (rewrite == null || !_resourceTag.hasMatch(line)) continue;
        final attr = hlsAttribute(raw, 'URI');
        if (attr == null) continue;
        resource = attr.value;
        end = start + attr.end;
        start += attr.start;
      } else {
        wholeSegment = !ranged && !isMaster;
        ranged = false;
        index++;
        if (drop) {
          replace(start, row.end, '');
          continue;
        }
        if (boundary != null) {
          final at = firstTag >= cursor ? firstTag : start;
          replace(at, at, boundary);
          boundary = null;
        }
        firstTag = -1;
      }
      if (rewrite != null) {
        final target = uri.resolve(resource);
        if ((target.isScheme('http') || target.isScheme('https')) &&
            target.host.isNotEmpty) {
          replace(start, end, rewrite(target, wholeSegment));
        } else if (requireHttpResources) {
          throw const FormatException('Unsupported HLS resource URI');
        }
      }
    }
    if (cursor == 0) return body;
    output.write(body.substring(cursor));
    return output.toString();
  }
}
