import 'dart:math' show max;
import 'page.dart';

enum WatchPartyConnectionStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  failed,
}

class WatchPartyMedia {
  const WatchPartyMedia({
    required this.episodeIndex,
    required this.title,
    this.bgmSubjectId,
    this.episodeTitle = '',
    this.duration = 0,
  });

  factory WatchPartyMedia.fromJson(Map<String, dynamic> json) =>
      WatchPartyMedia(
        bgmSubjectId: (json['bgmSubjectId'] as num?)?.toInt(),
        episodeIndex: (json['episodeIndex'] as num).toInt(),
        title: json['title'] as String,
        episodeTitle: json['episodeTitle'] as String? ?? '',
        duration: (json['duration'] as num).toDouble(),
      );

  final int? bgmSubjectId;
  final int episodeIndex;
  final String title;
  final String episodeTitle;
  final double duration;

  Map<String, dynamic> toJson() => {
    if (bgmSubjectId != null) 'bgmSubjectId': bgmSubjectId,
    'episodeIndex': episodeIndex,
    'title': title,
    if (episodeTitle.isNotEmpty) 'episodeTitle': episodeTitle,
    'duration': duration,
  };
}

class WatchPartyPlayback {
  WatchPartyPlayback.fromJson(Map<String, dynamic> json)
    : position = (json['position'] as num).toDouble(),
      paused = json['paused'] as bool,
      setBy = json['setBy'] as String? ?? '',
      doSeek = json['doSeek'] as bool? ?? false;

  final double position;
  final bool paused;
  final String setBy;
  final bool doSeek;

  // The gateway sends the position at snapshot time. Advance it by the time
  // spent on this device, including any wait for an episode switch.
  static final _clock = Stopwatch()..start();
  final int _receivedAt = _clock.elapsedMicroseconds;
  double get currentPosition => paused
      ? position
      : position + (_clock.elapsedMicroseconds - _receivedAt) / 1e6;
}

class WatchPartyMember {
  WatchPartyMember.fromJson(Map<String, dynamic> json)
    : id = json['id'] as String,
      name = json['name'] as String,
      protocol = json['protocol'] as String,
      verified = json['verified'] as bool,
      controller = json['controller'] as bool;

  final String id;
  final String name;
  final String protocol;
  final bool verified;
  final bool controller;
}

class WatchPartyChatMessage {
  const WatchPartyChatMessage({
    required this.id,
    required this.memberId,
    required this.username,
    required this.message,
  });

  factory WatchPartyChatMessage.fromJson(Map<String, dynamic> json) =>
      WatchPartyChatMessage(
        id: json['id'] as String,
        memberId: json['memberId'] as String,
        username: json['username'] as String,
        message: json['message'] as String,
      );

  final String id;
  final String memberId;
  final String username;
  final String message;
}

class WatchPartySnapshot {
  static const _chatLimit = 100;
  const WatchPartySnapshot._({
    required this.roomId,
    required this.ownerId,
    required this.selfId,
    required this.self,
    required this.revision,
    required this.playback,
    required this.media,
    required this.members,
    required this.chat,
  });

  factory WatchPartySnapshot.fromJson(
    Map<String, dynamic> json, {
    WatchPartySnapshot? previous,
    String event = 'room.snapshot',
  }) {
    final revision = json['revision'] as int;
    if (event == 'room.snapshot' || previous?.revision != revision - 1) {
      previous = null;
    }
    final roster = event == 'member.updated' ? null : previous;
    final selfId = json['selfId'] as String? ?? '';
    WatchPartyMember? self = roster?.self;
    final members =
        roster?.members ??
        parseList(json['members'], (item) {
          final member = WatchPartyMember.fromJson(item);
          if (member.id == selfId) self = member;
          return member;
        });
    final chat = json['chat'] as List? ?? const [];
    return WatchPartySnapshot._(
      roomId: json['roomId'] as String,
      ownerId: json['ownerId'] as String? ?? '',
      selfId: selfId,
      self: self,
      revision: revision,
      playback: WatchPartyPlayback.fromJson(
        json['playback'] as Map<String, dynamic>,
      ),
      media:
          (event == 'media.updated' ? null : previous?.media) ??
          WatchPartyMedia.fromJson(json['media'] as Map<String, dynamic>),
      members: members,
      chat:
          previous?.chat ??
          [
            for (var i = max(0, chat.length - _chatLimit); i < chat.length; i++)
              WatchPartyChatMessage.fromJson(chat[i] as Map<String, dynamic>),
          ],
    );
  }

  final String roomId;
  final String ownerId;
  final String selfId;
  final int revision;
  final WatchPartyPlayback playback;
  final WatchPartyMedia media;
  final List<WatchPartyMember> members;
  final List<WatchPartyChatMessage> chat;

  final WatchPartyMember? self;

  bool get canControl => self?.controller ?? false;
  bool get isOwner => selfId.isNotEmpty && selfId == ownerId;

  WatchPartySnapshot appendChat(WatchPartyChatMessage message, int revision) {
    final start = chat.length == _chatLimit ? 1 : 0;
    final kept = chat.length - start;
    final messages = List.filled(kept + 1, message)
      ..setRange(0, kept, chat, start);
    return WatchPartySnapshot._(
      roomId: roomId,
      ownerId: ownerId,
      selfId: selfId,
      self: self,
      revision: revision,
      playback: playback,
      media: media,
      members: members,
      chat: messages,
    );
  }
}

class WatchPartyInvite {
  const WatchPartyInvite({
    required this.roomId,
    required this.inviteCode,
    required this.inviteUrl,
    required this.syncplayHost,
    required this.syncplayPort,
    required this.syncplayRoom,
    required this.title,
    required this.episodeIndex,
    this.memberCount = 0,
    this.webSocketUrl = '',
    this.controllerPassword = '',
  });

  factory WatchPartyInvite.fromJson(Map<String, dynamic> json) =>
      WatchPartyInvite(
        roomId: json['roomId'] as String,
        inviteCode: json['inviteCode'] as String,
        inviteUrl: json['inviteUrl'] as String,
        syncplayHost: json['syncplayHost'] as String,
        syncplayPort: (json['syncplayPort'] as num).toInt(),
        syncplayRoom: json['syncplayRoom'] as String,
        title: json['title'] as String,
        episodeIndex: (json['episodeIndex'] as num).toInt(),
        memberCount: (json['memberCount'] as num).toInt(),
        webSocketUrl: json['websocketUrl'] as String? ?? '',
        controllerPassword: json['controllerPassword'] as String? ?? '',
      );

  final String roomId;
  final String inviteCode;
  final String inviteUrl;
  final String syncplayHost;
  final int syncplayPort;
  final String syncplayRoom;
  final String title;
  final int episodeIndex;
  final int memberCount;
  final String webSocketUrl;
  final String controllerPassword;
}
