import 'dart:async';

import 'package:dlna_dart/dlna.dart';
import 'package:dlna_dart/xmlParser.dart' show PositionParser;
import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/domain/playback_request.dart';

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

  DLNAManager? _manager;
  StreamSubscription<Map<String, DLNADevice>>? _discovery;
  Timer? _searchTimeout;
  Timer? _poll;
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
    final manager = _manager = DLNAManager();
    devices = const [];
    searching = true;
    notifyListeners();
    _searchTimeout = Timer(const Duration(seconds: 20), _stopSearch);
    try {
      final found = (await manager.start()).devices.stream;
      if (!identical(_manager, manager)) {
        // Stopped while the sockets were binding.
        manager.stop();
        return;
      }
      _discovery = found.listen((map) {
        devices = map.values.toList(growable: false);
        notifyListeners();
      });
    } catch (error) {
      Log.w('Dlna', 'DLNA 搜索失败: $error');
      if (identical(_manager, manager)) _stopSearch();
    }
  }

  void _stopSearch({bool notify = true}) {
    _searchTimeout?.cancel();
    _discovery?.cancel();
    _discovery = null;
    _manager?.stop();
    _manager = null;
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
