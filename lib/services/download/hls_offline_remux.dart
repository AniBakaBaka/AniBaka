import 'dart:convert';
import 'dart:io';

import 'package:baka/core/app_logger.dart';
import 'package:baka/source/hls/mpeg_ts_fingerprint.dart';

typedef HlsByteRange = ({int length, int offset});

/// Publish the merged file by rename. Until then the local playlist is playable.
Future<String?> remuxHls(
  Directory dir,
  HlsDownloadPlan plan,
  void Function() checkCancelled,
) async {
  final parts = plan.parts;
  if (parts == null) return null;
  final partial = File('${dir.path}/video.partial');
  RandomAccessFile? writer;
  final File output;
  var extension = 'ts';
  try {
    try {
      for (final name in parts) {
        checkCancelled();
        await for (final chunk in File('${dir.path}/$name').openRead()) {
          checkCancelled();
          if (writer == null) {
            if (chunk.length >= 8 &&
                String.fromCharCodes(chunk, 4, 8) == 'ftyp') {
              extension = 'mp4';
            } else if (MpegTsFingerprint.findPacketStart(chunk) != 0) {
              return null;
            }
            writer = await partial.open(mode: FileMode.write);
          }
          await writer.writeFrom(chunk);
        }
      }
    } finally {
      await writer?.close();
    }
    checkCancelled();
    if (writer == null) return null;
    output = await partial.rename('${dir.path}/video.$extension');
  } catch (error) {
    if (await partial.exists()) await partial.delete();
    checkCancelled();
    if (error is! FileSystemException) rethrow;
    Log.w('Download', '合并分片失败', error);
    return null;
  }
  try {
    for (final asset in plan.assets) {
      await File('${dir.path}/${asset.localName}').delete();
    }
    await File('${dir.path}/index.m3u8').delete();
  } on FileSystemException catch (error) {
    Log.w('Download', '清理已合并的分片失败', error);
  }
  return output.path;
}

// Pure playlist planning: stable manifest order and URL/range deduplication.
typedef HlsAsset = ({String url, String localName, HlsByteRange? byteRange});
typedef HlsDownloadPlan = ({
  String localContent,
  Iterable<HlsAsset> assets,
  List<String>? parts,
});

HlsDownloadPlan planHlsDownload(Uri playlistUrl, String content) {
  final rewritten = StringBuffer();
  final assets = <(String, HlsByteRange?), HlsAsset>{};
  List<String>? parts = [];
  String? initFile;
  var ended = false;
  var segmentIndex = 0;
  var keyIndex = 0;
  var mapIndex = 0;
  String? pendingByteRange;
  HlsAsset? previous;

  HlsAsset addAsset(
    String rawUrl,
    String basename,
    String extension,
    String? rawRange,
  ) {
    final uri = playlistUrl.resolve(rawUrl);
    final url = uri.toString();
    HlsByteRange? range;
    if (rawRange != null) {
      final at = rawRange.indexOf('@');
      final length = int.parse(at < 0 ? rawRange : rawRange.substring(0, at));
      final prior = previous?.url == url ? previous?.byteRange : null;
      final offset = at >= 0
          ? int.parse(rawRange.substring(at + 1))
          : prior == null
          ? null
          : prior.offset + prior.length;
      if (offset == null || offset < 0 || length <= 0) {
        throw FormatException('无效的 HLS 字节区间', rawRange);
      }
      range = (length: length, offset: offset);
    }
    return assets.putIfAbsent((url, range), () {
      final suffix = _extension.firstMatch(uri.path)?[0] ?? extension;
      return (url: url, localName: '$basename$suffix', byteRange: range);
    });
  }

  for (final line in LineSplitter.split(content)) {
    final trimmed = line.trim();
    if (trimmed.startsWith('#EXT-X-BYTERANGE:')) {
      pendingByteRange = trimmed.substring('#EXT-X-BYTERANGE:'.length).trim();
      // 离线文件是完整分片，清单里不再保留 BYTERANGE。
      continue;
    }

    final isKey = trimmed.startsWith('#EXT-X-KEY:');
    if (isKey || trimmed.startsWith('#EXT-X-MAP:')) {
      if (isKey && _m3u8Attribute(line, 'METHOD')?.value != 'NONE') {
        parts = null;
      }
      final uri = _m3u8Attribute(line, 'URI');
      if (uri == null || uri.value.isEmpty) {
        rewritten.writeln(line);
        continue;
      }
      final mapRange = isKey ? null : _m3u8Attribute(line, 'BYTERANGE');
      final asset = addAsset(
        uri.value,
        isKey
            ? 'key_${(keyIndex++).toString().padLeft(3, '0')}'
            : 'map_${(mapIndex++).toString().padLeft(3, '0')}',
        isKey ? '.key' : '.mp4',
        mapRange?.value,
      );
      final localName = asset.localName;
      if (!isKey && initFile != localName) {
        if (segmentIndex == 0 && initFile == null) {
          parts?.add(localName);
        } else {
          parts = null;
        }
        initFile = localName;
      }
      // 去掉 MAP 上的 BYTERANGE，URI 换成本地名。
      rewritten.writeln(
        isKey
            ? line.replaceRange(uri.start, uri.end, 'URI="$localName"')
            : '#EXT-X-MAP:URI="$localName"',
      );
    } else if (trimmed.isEmpty || trimmed.startsWith('#')) {
      if (trimmed == '#EXT-X-DISCONTINUITY') parts = null;
      if (trimmed == '#EXT-X-ENDLIST') ended = true;
      rewritten.writeln(line);
    } else {
      final range = pendingByteRange;
      pendingByteRange = null;
      final asset = addAsset(
        trimmed,
        'segment_${(segmentIndex++).toString().padLeft(5, '0')}',
        '.ts',
        range,
      );
      previous = asset;
      parts?.add(asset.localName);
      rewritten.writeln(asset.localName);
    }
  }

  if (segmentIndex == 0) {
    throw StateError('m3u8 playlist has no segments');
  }

  if (!ended) rewritten.writeln('#EXT-X-ENDLIST');
  return (
    localContent: rewritten.toString(),
    assets: assets.values,
    parts: parts,
  );
}

final _attribute = RegExp(
  r'''[:,]\s*([A-Z0-9-]+)=(?:"([^"]*)"|'([^']*)'|([^,]*))''',
);

({int start, int end, String value})? _m3u8Attribute(String line, String name) {
  for (final match in _attribute.allMatches(line)) {
    if (match[1] == name) {
      return (
        start: match.start + 1,
        end: match.end,
        value: match[2] ?? match[3] ?? match[4]!.trim(),
      );
    }
  }
  return null;
}

final _extension = RegExp(r'\.[a-zA-Z0-9]{1,7}$');
