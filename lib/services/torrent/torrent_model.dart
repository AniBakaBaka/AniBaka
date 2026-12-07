import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:baka/services/torrent/bencode.dart';

const _videoTypes = {
  'mkv': 'video/x-matroska',
  'mp4': 'video/mp4',
  'avi': 'video/x-msvideo',
  'wmv': 'video/x-ms-wmv',
  'flv': 'video/x-flv',
  'webm': 'video/webm',
  'ts': 'video/mp2t',
};

final RegExp _torrentUrlPattern = RegExp(
  r'^magnet:|\.torrent(?:[?#&]|$)',
  caseSensitive: false,
);

bool isTorrentLink(String value) => _torrentUrlPattern.hasMatch(value.trim());

/// Torrent 元数据模型
class TorrentMetadata {
  /// Info hash (20 字节 SHA1)
  final Uint8List infoHash;

  /// 原始 info 字典字节，用于 BEP 9 metadata 上传。
  final Uint8List rawInfoBytes;

  /// 种子名称
  final String name;

  /// 单个分片大小（字节）
  final int pieceLength;

  /// 所有分片的 SHA1 哈希值拼接（每 20 字节一个）
  final Uint8List pieces;

  /// 分片数量
  int get pieceCount => pieces.length ~/ 20;

  /// 文件列表（单文件种子也统一为列表）
  final List<TorrentFile> files;

  /// 总大小（字节）
  final int totalSize;

  /// Tracker URL 列表（去重合并 announce + announce-list）
  final List<String> trackers;

  const TorrentMetadata({
    required this.infoHash,
    required this.rawInfoBytes,
    required this.name,
    required this.pieceLength,
    required this.pieces,
    required this.files,
    required this.totalSize,
    required this.trackers,
  });

  /// 从 .torrent 文件字节解析
  factory TorrentMetadata.fromBytes(
    Uint8List data, {
    Iterable<String> trackers = const [],
  }) {
    final decoded = Bencode.decodeWithRange(data, 'info');
    final root = decoded.root;
    final info = root['info'] as Map<String, dynamic>;
    final rawInfoBytes = Uint8List.sublistView(
      data,
      decoded.start,
      decoded.end,
    );

    final trackerUrls = <String>{...trackers};
    final announce = root['announce'];
    if (announce != null) trackerUrls.add(bencodeString(announce));
    final announceList = root['announce-list'];
    if (announceList is List) {
      for (final tier in announceList) {
        if (tier is! List) continue;
        for (final url in tier) {
          trackerUrls.add(bencodeString(url));
        }
      }
    }

    return _fromInfo(
      info: info,
      rawInfoBytes: rawInfoBytes,
      trackers: trackerUrls,
    );
  }

  /// 从 BEP 9 获取到的 info 字典字节构建 metadata。
  factory TorrentMetadata.fromInfoBytes(
    Uint8List infoBytes, {
    Iterable<String> trackers = const <String>[],
  }) {
    final decoded = Bencode.decode(infoBytes);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('BEP 9 metadata 不是有效的 info 字典');
    }
    return _fromInfo(
      info: decoded,
      rawInfoBytes: infoBytes,
      trackers: trackers,
    );
  }

  static TorrentMetadata _fromInfo({
    required Map<String, dynamic> info,
    required Uint8List rawInfoBytes,
    required Iterable<String> trackers,
  }) {
    final name = bencodeString(info['name']);
    final pieceLength = (info['piece length'] as int);
    final pieces = info['pieces'] as Uint8List;

    final files = <TorrentFile>[];
    var totalSize = 0;
    final rawFiles = info['files'];
    if (rawFiles is List) {
      for (final entry in rawFiles) {
        final f = entry as Map<String, dynamic>;
        final path = (f['path'] as List).map(bencodeString).join('/');
        final length = (f['length'] as int);
        files.add(TorrentFile(path: path, length: length, offset: totalSize));
        totalSize += length;
      }
    } else {
      final length = (info['length'] as int);
      files.add(TorrentFile(path: name, length: length, offset: 0));
      totalSize = length;
    }

    if (pieceLength <= 0 ||
        files.any((f) => f.length < 0) ||
        pieces.length != ((totalSize + pieceLength - 1) ~/ pieceLength) * 20) {
      throw const FormatException('种子的文件长度与分片哈希数量不匹配');
    }
    return TorrentMetadata(
      infoHash: Uint8List.fromList(sha1.convert(rawInfoBytes).bytes),
      rawInfoBytes: rawInfoBytes,
      name: name,
      pieceLength: pieceLength,
      pieces: pieces,
      files: files,
      totalSize: totalSize,
      trackers: {
        for (final tracker in trackers)
          if (tracker.trim().isNotEmpty) tracker.trim(),
      }.toList(growable: false),
    );
  }

  /// 获取第 pieceIndex 个分片的期望 SHA1 哈希值（20 字节）
  Uint8List pieceHash(int pieceIndex) =>
      Uint8List.sublistView(pieces, pieceIndex * 20, pieceIndex * 20 + 20);

  /// 获取第 pieceIndex 个分片的实际大小（最后一片可能较小）
  int pieceSize(int pieceIndex) {
    final tail = totalSize % pieceLength;
    return pieceIndex == pieceCount - 1 && tail != 0 ? tail : pieceLength;
  }

  /// Select the largest video; non-media files are not playback candidates.
  TorrentFile? get videoFile {
    TorrentFile? largest;
    for (final file in files) {
      if (file.length > (largest?.length ?? 0) && file.mimeType != null) {
        largest = file;
      }
    }
    return largest;
  }

  @override
  String toString() =>
      'TorrentMetadata(name: $name, files: ${files.length}, '
      'size: ${(totalSize / 1024 / 1024).toStringAsFixed(1)}MB, '
      'pieces: $pieceCount)';
}

/// 种子内的单个文件
class TorrentFile {
  final String path;
  final int length;

  /// 在整个种子数据中的字节偏移量
  final int offset;

  const TorrentFile({
    required this.path,
    required this.length,
    required this.offset,
  });

  /// 文件结束的字节偏移量
  int get end => offset + length;

  String? get mimeType {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? null : _videoTypes[path.substring(dot + 1).toLowerCase()];
  }

  @override
  String toString() =>
      'TorrentFile(path: $path, size: ${(length / 1024 / 1024).toStringAsFixed(1)}MB)';
}

/// Magnet 链接
class MagnetLink {
  final Uint8List infoHash;

  /// Tracker 列表
  final List<String> trackers;

  /// Magnet `xs` HTTP sources for the original .torrent file.
  final List<String> exactSources;

  const MagnetLink({
    required this.infoHash,
    required this.trackers,
    this.exactSources = const <String>[],
  });

  factory MagnetLink.parse(String uri) {
    final parsed = Uri.parse(uri.trim());
    final xt = parsed.queryParametersAll['xt']
        ?.where((value) => value.startsWith('urn:btih:'))
        .firstOrNull;
    if (parsed.scheme != 'magnet' || xt == null) {
      throw const FormatException('magnet 链接缺少 xt=urn:btih: 参数');
    }
    final hash = xt.substring(9);
    final infoHash = Uint8List(20);
    if (hash.length == 40 && RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(hash)) {
      for (var i = 0; i < infoHash.length; i++) {
        infoHash[i] = int.parse(hash.substring(i * 2, i * 2 + 2), radix: 16);
      }
    } else if (hash.length == 32) {
      const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
      var buffer = 0, bits = 0, index = 0;
      for (final char in hash.toUpperCase().codeUnits) {
        final digit = alphabet.indexOf(String.fromCharCode(char));
        if (digit < 0) throw FormatException('无效的 base32 info hash: $hash');
        buffer = (buffer << 5) | digit;
        bits += 5;
        if (bits >= 8) {
          bits -= 8;
          infoHash[index++] = buffer >> bits;
        }
      }
    } else {
      throw FormatException('无效的 info hash: $hash');
    }

    final trackers = [
      for (final t in parsed.queryParametersAll['tr'] ?? const <String>[])
        if (t.isNotEmpty) t,
    ];
    final exactSources = [
      for (final source in parsed.queryParametersAll['xs'] ?? const <String>[])
        if (source.startsWith('http://') || source.startsWith('https://'))
          source,
    ];

    return MagnetLink(
      infoHash: infoHash,
      trackers: trackers,
      exactSources: exactSources,
    );
  }
}
