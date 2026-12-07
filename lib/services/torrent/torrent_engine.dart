import 'package:baka/core/app_logger.dart';
import 'package:baka/core/network_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:baka/services/torrent/torrent_model.dart';
import 'package:baka/services/torrent/tracker_client.dart';
import 'package:baka/services/torrent/peer_protocol.dart';
import 'package:baka/services/torrent/piece_manager.dart';
import 'package:baka/services/torrent/stream_server.dart';

/// Torrent 下载状态
enum TorrentState { idle, resolving, connecting, downloading, seeding, error }

/// Value equality keeps unchanged samples from rebuilding the player overlay.
typedef TorrentStats = ({
  TorrentState state,
  int peers,
  int downloadedBytes,
  int uploadedBytes,
  int totalBytes,
  int contiguousBytes,
  int bufferRequiredBytes,
  double downloadSpeed,
  double uploadSpeed,
  String? errorMessage,
});

extension TorrentPlaybackStats on TorrentStats {
  double get progress => totalBytes == 0 ? 0 : downloadedBytes / totalBytes;
  bool get readyToPlay =>
      totalBytes > 0 && contiguousBytes >= bufferRequiredBytes;
}

/// Owns one download session. PieceManager is the source of download state.
class TorrentEngine {
  bool get _disposed => _stopped.isCompleted;
  Future<void>? _disposing;
  final _stopped = Completer<void>();
  final _buffered = Completer<void>();
  final _cancelToken = CancelToken();
  final _tracker = TrackerClient();
  final Map<PeerAddress, PeerConnection> _peers = {};
  PieceManager? _pieceManager;
  TorrentStreamServer? _streamServer;
  final _dio = NetworkService.createDio(
    BaseOptions(
      headers: {'User-Agent': 'Baka/1.0', 'Accept': 'application/x-bittorrent'},
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      responseType: ResponseType.bytes,
    ),
  );

  Timer? _announceTimer;
  ServerSocket? _peerServer;
  TorrentState _state = TorrentState.idle;
  String? _errorMessage;
  static const int _maxPeers = 30;

  int _lastSpeedBytes = 0;
  int _lastUploadBytes = 0;
  int _uploadedBytes = 0;
  final Stopwatch _speedClock = Stopwatch()..start();
  int _lastSpeedAtMs = 0;
  double _downloadSpeed = 0;
  double _uploadSpeed = 0;

  /// Completes when verified data is playable, or when the session stops.
  Future<String?> start(String url) async {
    _state = TorrentState.resolving;
    try {
      final meta = Uri.parse(url).scheme == 'magnet'
          ? await _resolveMagnetMetadata(MagnetLink.parse(url))
          : await _fetchTorrent(url);
      if (_disposed) return null;
      if (meta == null) throw const FormatException('无法获取种子元数据');
      if (meta.trackers.isEmpty) {
        throw const FormatException('种子未提供 tracker，当前未实现 DHT');
      }
      final file = meta.videoFile;
      if (file == null) throw const FormatException('种子中未找到视频文件');
      final pm = _pieceManager = PieceManager(metadata: meta, targetFile: file);
      pm.onPieceCompleted = (piece) {
        if (!_buffered.isCompleted && pm.isReadyToPlay) _buffered.complete();
        // A failed send can synchronously remove a disconnected peer.
        for (final peer in _peers.values.toList(growable: false)) {
          peer.announcePiece(piece);
        }
        if (pm.isComplete) _state = TorrentState.seeding;
      };
      final stream = await TorrentStreamServer.bind(pm);
      if (_disposed) {
        await stream.stop();
        return null;
      }
      _streamServer = stream;
      final server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      if (_disposed) {
        await server.close();
        return null;
      }
      _peerServer = server;
      server.listen((socket) {
        final address = PeerAddress(
          socket.remoteAddress.address,
          socket.remotePort,
        );
        if (_disposed ||
            _peers.length >= _maxPeers ||
            _peers.containsKey(address)) {
          socket.destroy();
          return;
        }
        final peer = _addPeer(address, pm);
        unawaited(
          peer.connect(socket).then((ok) {
            if (ok) _peerConnected();
          }),
        );
      }, onError: (Object e) => Log.w('Torrent', 'Peer listener: $e'));
      _state = TorrentState.connecting;
      unawaited(_connectToPeers(event: 'started'));
      await Future.any([_buffered.future, _stopped.future]);
      return _disposed ? null : stream.streamUrl;
    } catch (e) {
      if (!_disposed) {
        _errorMessage = e.toString();
        _state = TorrentState.error;
      }
      rethrow;
    }
  }

  Future<TorrentMetadata> _fetchTorrent(
    String url, {
    Iterable<String> trackers = const [],
  }) async {
    final response = await _dio.get<Uint8List>(url, cancelToken: _cancelToken);
    return TorrentMetadata.fromBytes(response.data!, trackers: trackers);
  }

  PeerConnection _addPeer(PeerAddress address, PieceManager pm) {
    final peer = PeerConnection(
      address: address,
      peerId: TrackerClient.peerId,
      pieceManager: pm,
      onUploaded: (bytes) => _uploadedBytes += bytes,
      onRequestsReleased: (source) {
        if (_disposed) return;
        for (final peer in _peers.values.toList(growable: false)) {
          if (peer != source) peer.fillRequestPipeline();
        }
      },
      onDisconnected: () {
        _peers.remove(address);
      },
    );
    _peers[address] = peer;
    return peer;
  }

  void _peerConnected() {
    if (_state == TorrentState.connecting) _state = TorrentState.downloading;
  }

  Future<TrackerAnnounceResult> _announce(PieceManager pm, String? event) =>
      _tracker.announce(
        infoHash: pm.metadata.infoHash,
        trackers: pm.metadata.trackers,
        downloaded: pm.torrentDownloadedBytes,
        left: pm.metadata.totalSize - pm.verifiedBytes,
        uploaded: _uploadedBytes,
        port: _peerServer!.port,
        event: event,
      );

  Future<void> _connectToPeers({String? event}) async {
    final pm = _pieceManager!;
    final announce = await _announce(pm, event);
    if (_disposed) return;
    final candidates = announce.peers.iterator;
    Future<void> worker() async {
      while (!_disposed && _peers.length < _maxPeers && candidates.moveNext()) {
        final address = candidates.current;
        if (_peers.containsKey(address)) continue;
        final peer = _addPeer(address, pm);
        if (await peer.connect()) _peerConnected();
      }
    }

    await Future.wait([
      for (var i = 0; i < min(8, announce.peers.length); i++) worker(),
    ]);
    // Reannounce according to the tracker, without a second polling loop.
    final interval = announce.interval;
    if (!_disposed && interval != null) {
      _announceTimer = Timer(interval, () => unawaited(_connectToPeers()));
    }
  }

  Future<TorrentMetadata?> _resolveMagnetMetadata(MagnetLink magnet) async {
    if (magnet.trackers.isEmpty && magnet.exactSources.isEmpty) {
      throw const FormatException('磁链未提供 tracker 或 xs，当前未实现 DHT');
    }
    final found = Completer<TorrentMetadata?>();
    final peers = <MetadataPeerConnection>{};
    final tracker = magnet.trackers.isEmpty ? null : TrackerClient();
    void accept(TorrentMetadata metadata) {
      if (!found.isCompleted &&
          listEquals(metadata.infoHash, magnet.infoHash)) {
        found.complete(metadata);
      }
    }

    Future<void> fromSources() async {
      for (final url in magnet.exactSources) {
        if (found.isCompleted || _cancelToken.isCancelled) break;
        try {
          accept(await _fetchTorrent(url, trackers: magnet.trackers));
        } catch (e) {
          if (!_cancelToken.isCancelled) Log.w('Torrent', '$url: $e');
        }
      }
    }

    Future<void> fromPeers(TrackerClient discovery) async {
      final announce = await discovery.announce(
        infoHash: magnet.infoHash,
        trackers: magnet.trackers,
        left: 1,
        event: 'started',
      );
      final candidates = announce.peers.iterator;
      Future<void> worker() async {
        while (!found.isCompleted &&
            !_cancelToken.isCancelled &&
            candidates.moveNext()) {
          final peer = MetadataPeerConnection(
            address: candidates.current,
            infoHash: magnet.infoHash,
            peerId: TrackerClient.peerId,
          );
          peers.add(peer);
          try {
            final bytes = await peer.fetch();
            if (bytes != null &&
                !found.isCompleted &&
                !_cancelToken.isCancelled) {
              accept(
                TorrentMetadata.fromInfoBytes(bytes, trackers: magnet.trackers),
              );
            }
          } catch (e) {
            Log.w('Torrent', 'Metadata: $e');
          } finally {
            peers.remove(peer);
          }
        }
      }

      await Future.wait([
        for (var i = 0; i < min(6, announce.peers.length); i++) worker(),
      ]);
    }

    try {
      return await Future.any([
        found.future,
        Future.wait([
          fromSources(),
          if (tracker != null) fromPeers(tracker),
        ]).then((_) => found.isCompleted ? found.future : null),
        _stopped.future.then((_) => null),
      ]);
    } finally {
      _cancelToken.cancel();
      tracker?.dispose();
      for (final peer in peers) {
        peer.disconnect();
      }
    }
  }

  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    _stopped.complete();
    _cancelToken.cancel();
    _dio.close(force: true);
    _announceTimer?.cancel();
    while (_peers.isNotEmpty) {
      _peers.values.first.disconnect();
    }
    final pm = _pieceManager;
    if (pm == null || _peerServer == null) {
      _tracker.dispose();
    } else {
      // Bound this network cleanup; playback switches wait only for local resources.
      final deadline = Timer(const Duration(seconds: 2), _tracker.dispose);
      unawaited(
        _announce(pm, 'stopped').whenComplete(() {
          deadline.cancel();
          _tracker.dispose();
        }),
      );
    }
    pm?.dispose();
    await _peerServer?.close();
    await _streamServer?.stop();
    _pieceManager = null;
  }

  TorrentStats getStats() {
    final pm = _pieceManager;
    final now = _speedClock.elapsedMilliseconds;
    final elapsed = now - _lastSpeedAtMs;
    if (elapsed >= 1000) {
      final downloaded = pm?.torrentDownloadedBytes ?? 0;
      _downloadSpeed = (downloaded - _lastSpeedBytes) * 1000 / elapsed;
      _uploadSpeed = (_uploadedBytes - _lastUploadBytes) * 1000 / elapsed;
      _lastSpeedBytes = downloaded;
      _lastUploadBytes = _uploadedBytes;
      _lastSpeedAtMs = now;
    }
    return (
      state: _state,
      peers: _peers.values.where((p) => p.isConnected).length,
      downloadedBytes: pm?.downloadedBytes ?? 0,
      uploadedBytes: _uploadedBytes,
      totalBytes: pm?.targetFile.length ?? 0,
      contiguousBytes: pm?.contiguousBytes ?? 0,
      bufferRequiredBytes: pm?.bufferRequiredBytes ?? 0,
      downloadSpeed: _downloadSpeed,
      uploadSpeed: _uploadSpeed,
      errorMessage: _errorMessage,
    );
  }
}
