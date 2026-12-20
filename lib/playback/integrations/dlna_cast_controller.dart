import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dlna_dart/dlna.dart';
import 'package:dlna_dart/xmlParser.dart' show PositionParser;
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/network_service.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/utils/local_network_permission.dart';

enum DlnaCastState { loading, playing, paused, stopped, error, finished }

/// 投屏会话随播放页存在：面板收起后仍轮询设备并自动续播下一集。
/// 剧集、标题与地址解析直接读取播放页的 [PlaybackContent]，不另存副本。
class DlnaCastController extends ChangeNotifier {
  DlnaCastController(this.content, {required this.onEpisodeChanged});

  final PlaybackContent content;
  final ValueChanged<int> onEpisodeChanged;

  /// (position, duration). Polling updates it without rebuilding the panel.
  final progress = ValueNotifier<(Duration, Duration)>((
    Duration.zero,
    Duration.zero,
  ));

  VoidCallback? _stopDiscovery;
  StreamSubscription<Map<String, DLNADevice>>? _discovery;
  Timer? _searchTimeout;
  Timer? _poll;
  int _searchToken = 0;
  int _session = 0;
  bool _started = false;
  bool _seeking = false;

  List<DLNADevice> devices = const [];
  bool searching = false;
  DLNADevice? device;
  late PlaybackRequest _request = content.request;
  int get episodeIndex => _request.episodeIndex ?? 0;
  DlnaCastState state = DlnaCastState.loading;
  bool autoNext = true;

  bool get connected => device != null;
  bool get busy => state == DlnaCastState.loading;
  int? get previousIndex => _request.numbering.previousIndex(episodeIndex);
  int? get nextIndex => _request.numbering.nextIndex(episodeIndex);
  int get remainingEpisodes => _request.numbering.remainingAfter(episodeIndex);
  String get title => _request.title;
  String get episodeTitle => _request.episodes[episodeIndex].title;

  Future<void> startSearch() async {
    if (searching) return;
    final token = ++_searchToken;
    devices = const [];
    searching = true;
    notifyListeners();

    unawaited(triggerLocalNetworkPrompt());
    _searchTimeout = Timer(const Duration(seconds: 20), _stopSearch);
    try {
      final started = await _startSsdpDiscovery();
      if (token != _searchToken || !searching) {
        started.stop();
        return;
      }
      _stopDiscovery = started.stop;
      _discovery = started.devices.listen((map) {
        devices = map.values.toList(growable: false);
        notifyListeners();
      });
    } catch (error) {
      Log.w('Dlna', 'DLNA 搜索失败: $error');
      if (token == _searchToken) _stopSearch();
    }
  }

  Future<({Stream<Map<String, DLNADevice>> devices, VoidCallback stop})>
  _startSsdpDiscovery() async {
    if (Platform.isIOS) {
      final search = _ResilientSsdpSearch();
      final dm = await search.start();
      return (devices: dm.devices.stream, stop: search.stop);
    }
    final manager = DLNAManager();
    try {
      final dm = await manager.start();
      return (devices: dm.devices.stream, stop: manager.stop);
    } catch (error) {
      manager.stop();
      Log.w('Dlna', '默认 SSDP 启动失败，回退主动探测: $error');
      final search = _ResilientSsdpSearch();
      final dm = await search.start();
      return (devices: dm.devices.stream, stop: search.stop);
    }
  }

  void _stopSearch({bool notify = true}) {
    _searchToken++;
    _searchTimeout?.cancel();
    _searchTimeout = null;
    _discovery?.cancel();
    _discovery = null;
    _stopDiscovery?.call();
    _stopDiscovery = null;
    if (!searching) return;
    searching = false;
    if (notify) notifyListeners();
  }

  void stopSearch() => _stopSearch();

  Future<void> switchEpisode(int index) => _playEpisode(index);

  Future<void> select(DLNADevice target, String url) {
    _stopSearch(notify: false);
    device = target;
    _request = content.request.copyWith();
    return _playEpisode(episodeIndex, url: url);
  }

  void _setState(DlnaCastState next) {
    if (state == next) return;
    state = next;
    notifyListeners();
  }

  Future<void> _playEpisode(int index, {String? url}) async {
    final target = device;
    if (target == null || index < 0 || index >= _request.episodes.length) {
      return;
    }
    final session = ++_session;
    _poll?.cancel();
    _started = false;
    _seeking = false;
    state = DlnaCastState.loading;
    progress.value = (Duration.zero, Duration.zero);
    notifyListeners();
    try {
      final media =
          url ?? await content.sources.resolveEpisodeUrl(_request, index);
      if (session != _session) return;
      if (media == null || media.isEmpty) throw StateError('无法获取投屏地址');
      await target.setUrl(
        media,
        title: '${_request.title} · ${_request.episodes[index].title}',
      );
      if (session != _session) return;
      await target.play();
    } catch (error) {
      Log.w('Dlna', 'DLNA 投屏失败: $error');
      if (session == _session) _setState(DlnaCastState.error);
      return;
    }
    if (session != _session) return;
    _request.episodeIndex = index;
    if (url == null && identical(_request.episodes, content.videoList)) {
      onEpisodeChanged(index);
    }
    _setState(DlnaCastState.playing);
    unawaited(_pollOnce(session));
  }

  Future<void> _pollOnce(int session) async {
    final target = device;
    if (target == null || session != _session) return;
    try {
      final (info, position) = await (
        target.getTransportInfo(),
        // Some renderers implement transport state without position reporting.
        hasListeners
            ? target.position().then<String?>(
                (value) => value,
                onError: (Object _) => null,
              )
            : Future<String?>.value(),
      ).wait;
      if (session != _session) return;
      if (position != null && !_seeking) {
        final report = _readResponse(position);
        final (oldPosition, oldDuration) = progress.value;
        final duration = _parseTime(report.field('TrackDuration'));
        progress.value = (
          _parseTime(report.field('RelTime')) ?? oldPosition,
          duration != null && duration > Duration.zero ? duration : oldDuration,
        );
      }
      switch (_readResponse(info).field('CurrentTransportState')) {
        case 'PLAYING':
          _started = true;
          _setState(DlnaCastState.playing);
        case 'PAUSED_PLAYBACK':
          _setState(DlnaCastState.paused);
        // Renderers may report STOPPED while still loading; only a stop after
        // real playback means the episode ended.
        case 'STOPPED' when _started:
          _started = false;
          if (autoNext) {
            final next = nextIndex;
            if (next != null) {
              unawaited(_playEpisode(next));
            } else {
              _setState(DlnaCastState.finished);
            }
            return;
          }
          _setState(DlnaCastState.stopped);
        case 'STOPPED' || 'NO_MEDIA_PRESENT':
          _setState(DlnaCastState.stopped);
      }
    } catch (_) {
      // 渲染器偶尔丢弃轮询请求；保持连接，下一轮再取状态。
    }
    if (session == _session) {
      _poll = Timer(const Duration(seconds: 2), () => _pollOnce(session));
    }
  }

  Future<void> seek(Duration position) async {
    final target = device;
    if (target == null) return;
    final session = _session;
    _seeking = true;
    progress.value = (position, progress.value.$2);
    try {
      await target.seek(PositionParser.toStr(position.inSeconds));
    } catch (error) {
      Log.w('Dlna', 'DLNA 跳转失败: $error');
    } finally {
      if (session == _session) _seeking = false;
    }
  }

  Future<void> togglePlayPause() async {
    final target = device;
    final resume = state == DlnaCastState.paused;
    if (target == null || (!resume && state != DlnaCastState.playing)) return;
    final session = _session;
    try {
      await (resume ? target.play() : target.pause());
      if (session == _session) {
        _setState(resume ? DlnaCastState.playing : DlnaCastState.paused);
      }
    } catch (error) {
      Log.w('Dlna', 'DLNA 播放控制失败: $error');
    }
  }

  void setAutoNext(bool value) {
    autoNext = value;
    notifyListeners();
  }

  Future<void> disconnect() async {
    final target = device;
    _session++;
    _poll?.cancel();
    _seeking = false;
    device = null;
    _request = content.request;
    progress.value = (Duration.zero, Duration.zero);
    notifyListeners();
    try {
      await target?.stop();
    } catch (error) {
      Log.w('Dlna', 'DLNA 断开失败: $error');
    }
  }

  /// The renderer keeps playing after the page closes; only local work stops.
  @override
  void dispose() {
    _session++;
    _poll?.cancel();
    _stopSearch(notify: false);
    progress.dispose();
    super.dispose();
  }
}

// A renderer can return a SOAP envelope or bare response elements.
XmlDocumentFragment? _readResponse(String xml) {
  try {
    return XmlDocumentFragment.parse(xml);
  } on XmlException {
    return null;
  }
}

extension on XmlDocumentFragment? {
  String? field(String name) =>
      this?.findAllElements(name, namespace: '*').firstOrNull?.innerText.trim();
}

/// UPnP AVTransport time: `H+:MM:SS[.F+]`, or `NOT_IMPLEMENTED`.
Duration? _parseTime(String? value) {
  final parts = value?.split(':');
  if (parts == null || parts.length != 3) return null;
  final hours = int.tryParse(parts[0]);
  final minutes = int.tryParse(parts[1]);
  final seconds = double.tryParse(parts[2]);
  if (hours == null ||
      minutes == null ||
      seconds == null ||
      !seconds.isFinite) {
    return null;
  }
  return Duration(
    milliseconds: ((hours * 60 + minutes) * 60000 + seconds * 1000).round(),
  );
}

/// Fault-tolerant SSDP discovery for platforms where `dlna_dart`'s default
/// multicast join on port 1900 fails (notably iOS cellular/VPN interfaces or
/// port 1900 reuse conflicts).
class _ResilientSsdpSearch {
  static final _upnpAddress = InternetAddress(DLNAManager.UPNP_IP_V4);
  static const _upnpPort = DLNAManager.UPNP_PORT;

  DeviceManager? _deviceManager;
  Timer? _sender;
  final List<RawDatagramSocket> _sockets = [];
  final List<StreamSubscription<RawSocketEvent>> _subscriptions = [];
  final List<RawDatagramSocket> _senders = [];
  int _searchCount = 0;
  bool _stopped = false;

  Future<DeviceManager> start() async {
    stop();
    _stopped = false;
    _searchCount = 0;
    final dm = DeviceManager();
    _deviceManager = dm;
    try {
      await _bindMulticastListener(dm);
      if (_stopped) return dm;

      final client = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      if (_stopped) {
        client.close();
        return dm;
      }
      _trackSocket(client, dm, sendFrom: true);

      final lanAddrs = (await localIpv4Addresses())
          .where(NetworkService.isLanIpv4)
          .toList(growable: false);
      final ifaceSockets = await bindSearchSockets(lanAddrs);
      if (_stopped) {
        for (final socket in ifaceSockets) {
          socket.close();
        }
        return dm;
      }
      for (final socket in ifaceSockets) {
        _trackSocket(socket, dm, sendFrom: true);
      }

      unawaited(_sendSearchRequest());
      _sender = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(_sendSearchRequest());
      });
      return dm;
    } catch (_) {
      stop();
      rethrow;
    }
  }

  Future<void> _bindMulticastListener(DeviceManager dm) async {
    RawDatagramSocket? server;
    try {
      server = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _upnpPort,
        reusePort: !Platform.isWindows,
      );
      if (_stopped) {
        server.close();
        return;
      }
      await _tryJoinMulticast(server);
      if (_stopped) {
        server.close();
        return;
      }
      _trackSocket(server, dm, sendFrom: false);
    } catch (error) {
      server?.close();
      Log.w('Dlna', 'SSDP 组播监听跳过，仅使用主动探测: $error');
    }
  }

  Future<void> _tryJoinMulticast(RawDatagramSocket socket) async {
    List<NetworkInterface> interfaces;
    try {
      interfaces = await NetworkInterface.list(
        includeLinkLocal: false,
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
    } catch (_) {
      try {
        socket.joinMulticast(_upnpAddress);
      } catch (_) {}
      return;
    }

    var joined = false;
    for (final interface in interfaces) {
      final lanAddr = interface.addresses
          .where(NetworkService.isLanIpv4)
          .firstOrNull;
      if (lanAddr == null) continue;
      try {
        if (Platform.isIOS) {
          // IP_ADD_MEMBERSHIP on Darwin uses (group IPv4 + interface IPv4).
          socket.setRawOption(
            RawSocketOption(
              RawSocketOption.levelIPv4,
              12,
              Uint8List.fromList(_upnpAddress.rawAddress + lanAddr.rawAddress),
            ),
          );
        } else {
          socket.joinMulticast(_upnpAddress, interface);
        }
        joined = true;
      } catch (_) {
        // Skip interfaces that do not support multicast or lack permission.
      }
    }
    if (!joined && !Platform.isIOS) {
      try {
        socket.joinMulticast(_upnpAddress);
      } catch (_) {}
    }
  }

  void _trackSocket(
    RawDatagramSocket socket,
    DeviceManager dm, {
    required bool sendFrom,
  }) {
    _sockets.add(socket);
    if (sendFrom) _senders.add(socket);
    _subscriptions.add(
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        while (true) {
          final datagram = socket.receive();
          if (datagram == null) break;
          try {
            dm.onMessage(
              utf8.decode(datagram.data, allowMalformed: true).trim(),
            );
          } catch (_) {}
        }
      }, onError: (_) {}),
    );
  }

  Future<void> _sendSearchRequest() async {
    const renderer = 'urn:schemas-upnp-org:device:MediaRenderer:1';
    const av = 'urn:schemas-upnp-org:service:AVTransport:1';
    final List<String> stList;
    if (_searchCount == 0) {
      stList = ['ssdp:all', renderer, av];
    } else {
      stList = switch (_searchCount % 5) {
        0 => ['ssdp:all'],
        1 || 3 => [renderer],
        _ => [av],
      };
    }

    for (var i = 0; i < stList.length; i++) {
      if (_stopped) return;
      final bytes = utf8.encode(
        'M-SEARCH * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1900\r\n'
        'ST: ${stList[i]}\r\n'
        'MX: ${_searchCount == 0 ? 1 : 3}\r\n'
        'MAN: "ssdp:discover"\r\n\r\n',
      );
      for (final socket in List<RawDatagramSocket>.of(_senders)) {
        try {
          socket.send(bytes, _upnpAddress, _upnpPort);
        } catch (_) {}
      }
      if (i < stList.length - 1) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
    _searchCount++;
  }

  void stop() {
    _stopped = true;
    _sender?.cancel();
    _sender = null;
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    for (final socket in _sockets) {
      socket.close();
    }
    _sockets.clear();
    _senders.clear();
    _deviceManager?.dispose();
    _deviceManager = null;
  }
}
