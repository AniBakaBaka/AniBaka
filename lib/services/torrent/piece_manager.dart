import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:baka/services/torrent/torrent_model.dart';
import 'package:crypto/crypto.dart';

typedef BlockRequest = ({int pieceIndex, int begin, int length});

/// Caches the selected file's pieces. Only verified pieces can be read.
class PieceManager {
  PieceManager({required this.metadata, required this.targetFile}) {
    _requestable.fillRange(0, _requestable.length, 0xff);
    _requestable[0] &= 0xff >> (_firstPiece % 8);
    _requestable.last &= 0xff << (7 - _lastPiece % 8);

    final dir = Directory.systemTemp.createTempSync('anibaka-');
    _cacheFile = File.fromUri(dir.uri.resolve('pieces'));
    _cache = _cacheFile.openSync(mode: FileMode.write);
  }

  static const int blockSize = 16 * 1024;
  static const int maxPeerRequestSize = 128 * 1024;
  static const int _bufferTarget = 2 * 1024 * 1024;

  final TorrentMetadata metadata;
  final TorrentFile targetFile;
  late final int _firstPiece = targetFile.offset ~/ metadata.pieceLength;
  late final int _lastPiece = (targetFile.end - 1) ~/ metadata.pieceLength;
  late final int _bitmapOffset = _firstPiece ~/ 8;
  late final _requestable = Uint8List(_lastPiece ~/ 8 - _bitmapOffset + 1);
  late final _completed = Uint8List(_requestable.length);
  late int _firstIncompletePiece = _firstPiece;
  int _firstRequestableByte = 0;
  late final File _cacheFile;
  late final RandomAccessFile _cache;

  final Map<int, _PieceDownload> _downloads = {};
  final Map<int, StreamController<Never>> _waiting = {};
  int _downloadedBytes = 0;
  int _torrentDownloadedBytes = 0;
  int _verifiedBytes = 0;
  bool _disposed = false;

  void Function(int pieceIndex)? onPieceCompleted;

  int get downloadedBytes => _downloadedBytes;
  int get torrentDownloadedBytes => _torrentDownloadedBytes;
  int get verifiedBytes => _verifiedBytes;
  int get bufferRequiredBytes => math.min(_bufferTarget, targetFile.length);
  bool get isReadyToPlay => contiguousBytes >= bufferRequiredBytes;
  bool get isComplete => _firstIncompletePiece > _lastPiece;
  int get contiguousBytes =>
      (_firstIncompletePiece * metadata.pieceLength - targetFile.offset).clamp(
        0,
        targetFile.length,
      );

  Uint8List? get completedBitfield => _verifiedBytes == 0
      ? null
      : (Uint8List((metadata.pieceCount + 7) ~/ 8)
          ..setAll(_bitmapOffset, _completed));

  bool hasPiece(int piece) =>
      piece >= _firstPiece &&
      piece <= _lastPiece &&
      _completed[piece ~/ 8 - _bitmapOffset] & (0x80 >> (piece % 8)) != 0;

  int? _nextPiece(Uint8List peer) {
    // A player seek already identifies the exact piece blocking the HTTP range.
    for (final piece in _waiting.keys) {
      final byte = piece ~/ 8;
      final available = peer[byte] & _requestable[byte - _bitmapOffset];
      if (available & (0x80 >> (piece % 8)) != 0) return piece;
    }
    for (var i = _firstRequestableByte; i < _requestable.length; i++) {
      final available = _requestable[i] & peer[i + _bitmapOffset];
      if (available != 0) {
        return (i + _bitmapOffset) * 8 + 8 - available.bitLength;
      }
    }
    return null;
  }

  BlockRequest? nextBlock(Uint8List peerBitfield) {
    if (_disposed) return null;
    final piece = _nextPiece(peerBitfield);
    if (piece == null) return null;
    final size = metadata.pieceSize(piece);
    final download = _downloads[piece] ??= _PieceDownload(size);
    final block = download.next;
    download.blocks[block] = _PieceDownload.requested;
    do {
      download.next++;
    } while (download.next < download.blocks.length &&
        download.blocks[download.next] != null);
    if (download.next == download.blocks.length) {
      _requestable[piece ~/ 8 - _bitmapOffset] &= ~(0x80 >> (piece % 8));
      while (_firstRequestableByte < _requestable.length &&
          _requestable[_firstRequestableByte] == 0) {
        _firstRequestableByte++;
      }
    }
    final begin = block * blockSize;
    return (
      pieceIndex: piece,
      begin: begin,
      length: math.min(blockSize, size - begin),
    );
  }

  void cancelBlockRequest(int piece, int begin) {
    final download = _downloads[piece];
    final block = begin ~/ blockSize;
    if (download == null ||
        download.blocks[block] != _PieceDownload.requested) {
      return;
    }
    download.blocks[block] = null;
    download.next = math.min(download.next, block);
    _makeRequestable(piece);
  }

  // The peer hands back only blocks it reserved through nextBlock.
  void onBlockReceived(int piece, int begin, Uint8List data) {
    final download = _downloads[piece];
    if (download == null) return;
    final size = metadata.pieceSize(piece);
    if (begin < 0 || begin >= size || begin % blockSize != 0) return;
    final block = begin ~/ blockSize;
    if (download.blocks[block] != _PieceDownload.requested) return;
    if (data.length != math.min(blockSize, size - begin)) {
      cancelBlockRequest(piece, begin);
      return;
    }
    download.blocks[block] = data;
    _torrentDownloadedBytes += data.length;
    _downloadedBytes += _overlap(piece, begin, data.length);
    if (block != download.writtenBlocks) return;
    _cache.setPositionSync(
      (piece - _firstPiece) * metadata.pieceLength + begin,
    );
    download.writeContiguous(_cache);
    if (download.writtenBlocks != download.blocks.length) return;

    _downloads.remove(piece);
    download.hash.close();
    if (download.digest != Digest(metadata.pieceHash(piece))) {
      _downloadedBytes -= _overlap(piece, 0, size);
      _makeRequestable(piece);
      return;
    }

    _completed[piece ~/ 8 - _bitmapOffset] |= 0x80 >> (piece % 8);
    _verifiedBytes += size;
    while (hasPiece(_firstIncompletePiece)) {
      _firstIncompletePiece++;
    }
    _waiting.remove(piece)?.close();
    onPieceCompleted?.call(piece);
  }

  void _makeRequestable(int piece) {
    final byte = piece ~/ 8 - _bitmapOffset;
    _requestable[byte] |= 0x80 >> (piece % 8);
    _firstRequestableByte = math.min(_firstRequestableByte, byte);
  }

  int _overlap(int piece, int begin, int length) {
    final start = piece * metadata.pieceLength + begin;
    return math.max(
      0,
      math.min(start + length, targetFile.end) -
          math.max(start, targetFile.offset),
    );
  }

  /// A cancelled HTTP range unsubscribes from the missing piece via yield*.
  Stream<Uint8List> readFile(int start, int end) async* {
    RangeError.checkValidRange(start, end, targetFile.length);
    var offset = targetFile.offset + start;
    final limit = targetFile.offset + end;
    while (!_disposed && offset < limit) {
      final piece = offset ~/ metadata.pieceLength;
      if (!hasPiece(piece)) {
        final ready = _waiting.putIfAbsent(
          piece,
          () => StreamController<Never>.broadcast(
            onCancel: () => _waiting.remove(piece),
          ),
        );
        yield* ready.stream;
        continue;
      }
      final verifiedEnd =
          math.max(_firstIncompletePiece, piece + 1) * metadata.pieceLength;
      final length = math.min(64 * 1024, math.min(limit, verifiedEnd) - offset);
      _cache.setPositionSync(offset - _firstPiece * metadata.pieceLength);
      yield _cache.readSync(length);
      offset += length;
    }
  }

  Uint8List? readPieceBlock(int piece, int begin, int length) {
    if (_disposed ||
        !hasPiece(piece) ||
        begin < 0 ||
        length <= 0 ||
        length > maxPeerRequestSize ||
        begin + length > metadata.pieceSize(piece)) {
      return null;
    }
    _cache.setPositionSync(
      (piece - _firstPiece) * metadata.pieceLength + begin,
    );
    return _cache.readSync(length);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final ready in _waiting.values) {
      ready.close();
    }
    _waiting.clear();
    _downloads.clear();
    _cache.closeSync();
    _cacheFile.deleteSync();
    _cacheFile.parent.deleteSync();
  }
}

class _PieceDownload {
  _PieceDownload(int size)
    : blocks = List.filled((size - 1) ~/ PieceManager.blockSize + 1, null);

  // From writtenBlocks onwards, slots are free, reserved, or received.
  static final requested = Uint8List(0);
  final List<Uint8List?> blocks;
  int next = 0;
  int writtenBlocks = 0;
  late final Digest digest;
  late final hash = sha1.startChunkedConversion(
    ChunkedConversionSink<Digest>.withCallback(
      (result) => digest = result.single,
    ),
  );

  void writeContiguous(RandomAccessFile cache) {
    while (writtenBlocks < blocks.length) {
      final data = blocks[writtenBlocks];
      if (data == null || data.isEmpty) break;
      hash.add(data);
      cache.writeFromSync(data);
      blocks[writtenBlocks++] = null;
    }
  }
}
