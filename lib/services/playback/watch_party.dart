import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;

import 'package:baka/api/anibaka_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/models/watch_party.dart';
import 'package:baka/services/playback/playback_content.dart';
import 'package:baka/widgets/baka_player/controller.dart';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/status.dart' as ws_status;

class WatchPartyViewState {
  const WatchPartyViewState({
    this.status = WatchPartyConnectionStatus.disconnected,
    this.invite,
    this.snapshot,
    this.error = '',
  });

  final WatchPartyConnectionStatus status;
  final WatchPartyInvite? invite;
  final WatchPartySnapshot? snapshot;
  final String error;

  bool get connected => status == WatchPartyConnectionStatus.connected;

  WatchPartyViewState copyWith({
    WatchPartyConnectionStatus? status,
    WatchPartyInvite? invite,
    WatchPartySnapshot? snapshot,
    String? error,
  }) => WatchPartyViewState(
    status: status ?? this.status,
    invite: invite ?? this.invite,
    snapshot: snapshot ?? this.snapshot,
    error: error ?? this.error,
  );
}

class WatchPartyService {
  WatchPartyService({
    required this.session,
    Future<WatchPartyInvite> Function(WatchPartyMedia media)? createRoomRequest,
    Future<WatchPartyInvite> Function(String code)? getInviteRequest,
    Future<String> Function(String code, String nickname)? joinRoomRequest,
  }) : _createRoomRequest = createRoomRequest ?? AniBakaApi.createWatchRoom,
       _getInviteRequest = getInviteRequest ?? AniBakaApi.getWatchInvite,
       _joinRoomRequest = joinRoomRequest ?? AniBakaApi.joinWatchRoom;

  final AccountSession session;

  final state = ValueNotifier<WatchPartyViewState>(const WatchPartyViewState());
  final Future<WatchPartyInvite> Function(WatchPartyMedia media)
  _createRoomRequest;
  final Future<WatchPartyInvite> Function(String code) _getInviteRequest;
  final Future<String> Function(String code, String nickname) _joinRoomRequest;

  IOWebSocketChannel? _channel;
  StreamSubscription<dynamic>? _channelSubscription;
  StreamSubscription<Duration>? _seekSubscription;
  Timer? _heartbeat;
  Timer? _reconnectTimer;
  PlaybackController? _controller;
  PlaybackContent? _content;
  Future<void> Function(int episodeIndex)? _onEpisodeRequested;
  (WatchPartyMedia, WatchPartyPlayback)? _pendingRemote;
  Object? _activeApply;
  String _nickname = '';
  bool? _lastPlaying;
  int _reconnectAttempt = 0;
  int _connectionGeneration = 0;
  Completer<void>? _initialSnapshot;
  bool _resyncPending = false;

  WatchPartyMedia? get currentMedia {
    final content = _content;
    if (content == null) return null;
    return WatchPartyMedia(
      bgmSubjectId: content.bgmInfo.subjectId,
      episodeIndex: content.currPlayIndex,
      title: content.title,
      episodeTitle: content.currentEpisodeTitle,
      duration: _controller!.timeline.value.duration.inMilliseconds / 1000,
    );
  }

  String? get currentCoverImageUrl => _content?.coverImageUrl;

  bool matchesAttachedMedia(WatchPartyMedia media) {
    final content = _content;
    return content != null &&
        media.bgmSubjectId != null &&
        content.bgmInfo.subjectId == media.bgmSubjectId;
  }

  Future<void> createRoom() => _enter();

  Future<void> joinInvite(String code, {String? nickname}) =>
      _enter(code: code.trim(), nickname: nickname);

  Future<void> _enter({String? code, String? nickname}) async {
    if (_disposed) throw StateError('WatchPartyService is disposed');
    if (code != null && code.isEmpty) throw StateError('请输入邀请码');
    final media = code == null ? currentMedia : null;
    if (code == null) {
      if (media == null) throw StateError('请先打开要观看的视频');
      if (session.token.isEmpty) throw StateError('创建房间需要先登录 AniBaka');
    }
    final generation = ++_connectionGeneration;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    unawaited(_disconnect());
    if (state.value.snapshot != null) {
      unawaited(
        _controller?.configureWatchParty(connected: false, canControl: true),
      );
    }
    state.value = const WatchPartyViewState(
      status: WatchPartyConnectionStatus.connecting,
    );
    _nickname = nickname?.trim() ?? '';
    if (_nickname.isEmpty) _nickname = currentNickname();
    try {
      final invite = code == null
          ? await _createRoomRequest(media!)
          : await _getInviteRequest(code);
      if (generation != _connectionGeneration) return;
      final url = code == null
          ? invite.webSocketUrl
          : await _joinRoomRequest(code, _nickname);
      if (generation != _connectionGeneration) return;
      state.value = state.value.copyWith(invite: invite);
      await _connect(url, generation);
    } catch (error) {
      if (generation != _connectionGeneration) return;
      state.value = WatchPartyViewState(
        status: WatchPartyConnectionStatus.failed,
        error: error is StateError ? error.message : error.toString(),
      );
      rethrow;
    }
  }

  Future<void> _connect(String webSocketUrl, int generation) async {
    final channel = _channel = IOWebSocketChannel.connect(
      Uri.parse(webSocketUrl),
      connectTimeout: const Duration(seconds: 10),
      pingInterval: const Duration(seconds: 20),
    );
    try {
      try {
        await channel.ready;
      } catch (_) {
        throw StateError('无法连接一起看房间');
      }
      if (_channel != channel) return;
      final first = _initialSnapshot = Completer<void>();
      void disconnected() {
        if (_channel != channel) return;
        if (!first.isCompleted) {
          final reason = channel.closeReason;
          first.completeError(
            StateError(
              reason == null || reason.isEmpty ? '收到房间状态前连接已断开' : reason,
            ),
          );
        } else {
          unawaited(_disconnect());
          _scheduleReconnect(generation);
        }
      }

      _channelSubscription = channel.stream.listen(
        (raw) {
          if (_channel == channel) _onMessage(raw);
        },
        onError: (Object error, StackTrace stackTrace) {
          Log.w('WatchParty', 'Watch-party socket error', error, stackTrace);
          disconnected();
        },
        onDone: disconnected,
        cancelOnError: true,
      );
      await first.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw StateError('连接成功，但未收到房间状态'),
      );
      if (_channel != channel) return;
      _reconnectAttempt = 0;
      _send('ready.set', const {'ready': true});
      // The gateway requires a data frame within its 45-second read deadline.
      _heartbeat = Timer.periodic(
        const Duration(seconds: 15),
        (_) => _send('ping', const {}),
      );
    } catch (_) {
      if (_channel == channel) await _disconnect();
      rethrow;
    }
  }

  void attachPlayer(
    PlaybackController controller,
    PlaybackContent content, {
    required Future<void> Function(int episodeIndex) onEpisodeRequested,
  }) {
    detachPlayer();
    _controller = controller;
    _content = content;
    _onEpisodeRequested = onEpisodeRequested;
    _lastPlaying = controller.core.value.playing;
    controller.core.addListener(_onCoreChanged);
    _seekSubscription = controller.seekEvents.listen(_sendPlayback);
    final snapshot = state.value.snapshot;
    if (snapshot != null) {
      unawaited(
        controller.configureWatchParty(
          connected: true,
          canControl: state.value.connected && snapshot.canControl,
        ),
      );
      if (state.value.connected) {
        _queueRemoteApply(snapshot.media, snapshot.playback);
      }
    }
  }

  void detachPlayer([PlaybackController? owner]) {
    if (owner != null && !identical(_controller, owner)) return;
    _activeApply = null;
    _pendingRemote = null;
    final controller = _controller;
    if (controller != null) {
      controller.core.removeListener(_onCoreChanged);
      unawaited(
        controller.configureWatchParty(connected: false, canControl: true),
      );
    }
    unawaited(_seekSubscription?.cancel());
    _seekSubscription = null;
    _controller = null;
    _content = null;
    _onEpisodeRequested = null;
    _lastPlaying = null;
  }

  void publishCurrentMedia() {
    if (!state.value.connected ||
        _activeApply != null ||
        !(state.value.snapshot?.canControl ?? false)) {
      return;
    }
    final media = currentMedia;
    if (media != null) _send('media.update', media.toJson());
  }

  void sendChat(String message) {
    final text = message.trim();
    if (!state.value.connected || text.isEmpty) return;
    _send('chat.send', {'message': text});
  }

  void setController(String memberId, bool controller) {
    if (!state.value.connected || !state.value.snapshot!.isOwner) return;
    _send('controller.set', {'memberId': memberId, 'controller': controller});
  }

  Future<void> leave({bool roomClosed = false}) async {
    if (!roomClosed) ++_connectionGeneration;
    _reconnectTimer?.cancel();
    const closed = WatchPartyViewState(
      status: WatchPartyConnectionStatus.failed,
      error: '房间已结束',
    );
    final initial = _initialSnapshot;
    if (roomClosed && initial != null && !initial.isCompleted) {
      initial.completeError(StateError(closed.error));
    }
    final disconnect = _disconnect();
    state.value = roomClosed ? closed : const WatchPartyViewState();
    await _controller?.configureWatchParty(connected: false, canControl: true);
    await disconnect;
  }

  Future<void> _disconnect() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    final initial = _initialSnapshot;
    _initialSnapshot = null;
    _resyncPending = false;
    if (initial != null && !initial.isCompleted) initial.complete();
    _activeApply = null;
    _pendingRemote = null;
    final subscription = _channelSubscription;
    final channel = _channel;
    _channelSubscription = null;
    _channel = null;
    await subscription?.cancel();
    await channel?.sink.close(ws_status.normalClosure);
  }

  Future<void> closeRoom() async {
    final generation = _connectionGeneration;
    final roomId = state.value.snapshot?.roomId ?? state.value.invite?.roomId;
    if (roomId == null || roomId.isEmpty) return;
    await AniBakaApi.closeWatchRoom(roomId);
    if (generation != _connectionGeneration) return;
    await leave();
  }

  void _onMessage(dynamic raw) {
    final initial = _initialSnapshot!;
    try {
      final envelope = jsonDecode(raw as String) as Map<String, dynamic>;
      final type = envelope['type'] as String;
      switch (type) {
        case 'error':
          final message = envelope['payload']['message'] as String;
          if (initial.isCompleted) {
            state.value = state.value.copyWith(error: message);
          } else {
            initial.completeError(StateError(message));
          }
          return;
        case 'room.closed':
          unawaited(leave(roomClosed: true));
          return;
        case 'room.snapshot' ||
            'playback.updated' ||
            'media.updated' ||
            'member.updated' ||
            'chat.message':
          break;
        default:
          return;
      }
      final previous = initial.isCompleted ? state.value.snapshot : null;
      final revision = envelope['revision'] as int;
      final payload = envelope['payload'] as Map<String, dynamic>;
      if (type == 'room.snapshot') _resyncPending = false;
      if (previous != null && revision <= previous.revision) {
        // A heartbeat samples playback again without changing membership or chat.
        if (revision == previous.revision &&
            type == 'room.snapshot' &&
            _controller != null &&
            _activeApply == null) {
          _queueRemoteApply(
            previous.media,
            WatchPartyPlayback.fromJson(
              payload['playback'] as Map<String, dynamic>,
            ),
          );
        }
        return;
      }
      final consecutive = previous != null && revision == previous.revision + 1;
      if (type == 'chat.message') {
        if (consecutive) {
          state.value = state.value.copyWith(
            snapshot: previous.appendChat(
              WatchPartyChatMessage.fromJson(payload),
              revision,
            ),
            error: '',
          );
        } else if (!_resyncPending) {
          _resyncPending = true;
          _send('ping', const {});
        }
        return;
      }
      final snapshot = WatchPartySnapshot.fromJson(
        payload,
        previous: previous,
        event: type,
      );
      state.value = state.value.copyWith(
        status: WatchPartyConnectionStatus.connected,
        snapshot: snapshot,
        error: '',
      );
      if (!initial.isCompleted) initial.complete();
      if (previous == null || previous.canControl != snapshot.canControl) {
        unawaited(
          _controller?.configureWatchParty(
            connected: true,
            canControl: snapshot.canControl,
          ),
        );
      }
      if (previous == null ||
          type != 'playback.updated' ||
          snapshot.playback.setBy != snapshot.self?.name) {
        _queueRemoteApply(snapshot.media, snapshot.playback);
      }
    } catch (error, stackTrace) {
      Log.w('WatchParty', 'Invalid watch-party message', error, stackTrace);
      if (!initial.isCompleted) {
        initial.completeError(StateError('无法解析一起看房间状态'), stackTrace);
      }
    }
  }

  void _queueRemoteApply(
    WatchPartyMedia media,
    WatchPartyPlayback playback,
  ) async {
    if (_controller == null) return;
    _pendingRemote = (media, playback);
    if (_activeApply != null) return;
    final active = _activeApply = Object();
    while (_activeApply == active && _pendingRemote != null) {
      final pending = _pendingRemote!;
      _pendingRemote = null;
      try {
        await _applySnapshot(pending.$1, pending.$2, active);
      } catch (error, stackTrace) {
        Log.w(
          'WatchParty',
          'Unable to apply watch-party snapshot',
          error,
          stackTrace,
        );
      }
    }
    if (_activeApply == active) {
      _activeApply = null;
      _lastPlaying = _controller?.core.value.playing;
    }
  }

  Future<void> _applySnapshot(
    WatchPartyMedia media,
    WatchPartyPlayback playback,
    Object active,
  ) async {
    final controller = _controller;
    final content = _content;
    if (controller == null || content == null) return;
    final localSubject = content.bgmInfo.subjectId;
    if (localSubject != null && media.bgmSubjectId != null) {
      if (localSubject != media.bgmSubjectId) return;
      final episode = media.episodeIndex;
      if (episode != content.currPlayIndex) {
        if (episode < 0 || episode >= content.videoList.length) return;
        await _onEpisodeRequested!.call(episode);
        if (_activeApply != active ||
            _pendingRemote != null ||
            content.currPlayIndex != episode) {
          return;
        }
      }
    }
    final position = playback.currentPosition;
    final targetSeconds = media.duration > 0
        ? min(position, media.duration)
        : position;
    final currentSeconds =
        controller.timeline.value.position.inMilliseconds / 1000;
    final delta = targetSeconds - currentSeconds;
    final shouldSeek =
        playback.doSeek ||
        (playback.paused ? delta.abs() > 0.25 : delta.abs() >= 4);
    if (shouldSeek) {
      await controller.seek(
        Duration(milliseconds: (targetSeconds * 1000).round()),
        remote: true,
      );
      if (_activeApply != active || _pendingRemote != null) return;
    }
    if (playback.paused == controller.core.value.playing) {
      await (playback.paused
          ? controller.pause(remote: true)
          : controller.play(remote: true));
      if (_activeApply != active || _pendingRemote != null) return;
    }
    // 已精确跳转后无需再按跳转前的误差调速。
    final rate = playback.paused || shouldSeek || delta.abs() <= 1.5
        ? 1.0
        : delta < 0
        ? 0.95
        : 1.05;
    if (controller.core.value.playbackRate != rate) {
      await controller.setRate(rate, roomCorrection: true);
    }
  }

  void _onCoreChanged() {
    final playing = _controller!.core.value.playing;
    if (_lastPlaying == playing) return;
    _lastPlaying = playing;
    _sendPlayback();
  }

  void _sendPlayback([Duration? seek]) {
    if (_activeApply != null ||
        !state.value.connected ||
        !state.value.snapshot!.canControl) {
      return;
    }
    final controller = _controller!;
    _send('playback.update', {
      'position':
          (seek ?? controller.timeline.value.position).inMilliseconds / 1000,
      'paused': !controller.core.value.playing,
      'doSeek': seek != null,
    });
  }

  void _send(String type, Map<String, dynamic> payload) {
    final channel = _channel;
    if (channel == null) return;
    channel.sink.add(jsonEncode({'v': 1, 'type': type, 'payload': payload}));
  }

  void _scheduleReconnect(int generation) {
    final invite = state.value.invite;
    if (invite == null || state.value.snapshot == null) return;
    if (state.value.connected) {
      state.value = state.value.copyWith(
        status: WatchPartyConnectionStatus.reconnecting,
        error: '',
      );
      unawaited(
        _controller?.configureWatchParty(connected: true, canControl: false),
      );
    }
    _reconnectTimer?.cancel();
    final delaySeconds = 1 << _reconnectAttempt.clamp(0, 5);
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
      try {
        final webSocketUrl = await _joinRoomRequest(
          invite.inviteCode,
          _nickname,
        );
        if (generation != _connectionGeneration) return;
        await _connect(webSocketUrl, generation);
      } catch (error, stackTrace) {
        if (generation != _connectionGeneration) return;
        Log.w(
          'WatchParty',
          'Unable to reconnect watch party',
          error,
          stackTrace,
        );
        _scheduleReconnect(generation);
      }
    });
  }

  String currentNickname() {
    final user = session.user.value;
    return user.isLoggedIn && user.name.isNotEmpty ? user.name : 'AniBaka';
  }

  bool _disposed = false;
  Future<void>? _closing;
  Future<void> dispose() => _closing ??= _close();
  Future<void> _close() async {
    _disposed = true;
    await leave();
    detachPlayer();
    state.dispose();
  }
}
