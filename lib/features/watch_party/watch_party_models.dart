import 'dart:math' show max;

enum WatchPartyConnectionStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  failed,
}

typedef WatchPartyMedia = ({
  int? bgmSubjectId,
  int episodeIndex,
  String title,
  String episodeTitle,
  double duration,
});

WatchPartyMedia _readMedia(Map<String, dynamic> json) => (
  bgmSubjectId: (json['bgmSubjectId'] as num?)?.toInt(),
  episodeIndex: (json['episodeIndex'] as num).toInt(),
  title: json['title'] as String,
  episodeTitle: json['episodeTitle'] as String? ?? '',
  duration: (json['duration'] as num).toDouble(),
);

Map<String, dynamic> watchMediaJson(WatchPartyMedia media) => {
  'bgmSubjectId': ?media.bgmSubjectId,
  'episodeIndex': media.episodeIndex,
  'title': media.title,
  if (media.episodeTitle.isNotEmpty) 'episodeTitle': media.episodeTitle,
  'duration': media.duration,
};

typedef WatchPartyPlayback = ({
  double position,
  bool paused,
  String setBy,
  bool doSeek,
  Duration receivedAt,
});

// Include time spent waiting for an episode switch when applying a remote seek.
final _playbackClock = Stopwatch()..start();
WatchPartyPlayback readPartyPlayback(Map<String, dynamic> json) => (
  position: (json['position'] as num).toDouble(),
  paused: json['paused'] as bool,
  setBy: json['setBy'] as String? ?? '',
  doSeek: json['doSeek'] as bool? ?? false,
  receivedAt: _playbackClock.elapsed,
);

double currentPartyPosition(WatchPartyPlayback playback) => playback.paused
    ? playback.position
    : playback.position +
          (_playbackClock.elapsed - playback.receivedAt).inMicroseconds /
              Duration.microsecondsPerSecond;

typedef WatchPartyMember = ({
  String id,
  String name,
  String protocol,
  bool verified,
  bool controller,
});
WatchPartyMember _readMember(Map<String, dynamic> json) => (
  id: json['id'] as String,
  name: json['name'] as String,
  protocol: json['protocol'] as String,
  verified: json['verified'] as bool,
  controller: json['controller'] as bool,
);

typedef WatchPartyChatMessage = ({
  String id,
  String memberId,
  String username,
  String message,
});
WatchPartyChatMessage readChatMessage(Map<String, dynamic> json) => (
  id: json['id'] as String,
  memberId: json['memberId'] as String,
  username: json['username'] as String,
  message: json['message'] as String,
);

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
        (json['members'] as List? ?? const [])
            .map((item) {
              final member = _readMember(item as Map<String, dynamic>);
              if (member.id == selfId) self = member;
              return member;
            })
            .toList(growable: false);
    final chat = json['chat'] as List? ?? const [];
    return WatchPartySnapshot._(
      roomId: json['roomId'] as String,
      ownerId: json['ownerId'] as String? ?? '',
      selfId: selfId,
      self: self,
      revision: revision,
      playback: readPartyPlayback(json['playback'] as Map<String, dynamic>),
      media:
          (event == 'media.updated' ? null : previous?.media) ??
          _readMedia(json['media'] as Map<String, dynamic>),
      members: members,
      chat:
          previous?.chat ??
          [
            for (var i = max(0, chat.length - _chatLimit); i < chat.length; i++)
              readChatMessage(chat[i] as Map<String, dynamic>),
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

  static final _inviteCodePattern = RegExp(r'^[A-Za-z0-9_-]{6,128}$');

  /// 从字符串解析邀请码（支持 URL、URI 或纯邀请码）
  static String? codeFromValue(String value) {
    final normalized = value.trim();
    if (_inviteCodePattern.hasMatch(normalized)) return normalized;
    final uri = Uri.tryParse(normalized);
    return uri == null ? null : codeFromUri(uri);
  }

  static String? codeFromUri(Uri uri) {
    final code = switch ((uri.scheme, uri.host, uri.pathSegments)) {
      ('anibaka', 'watch', [final code, ...]) => code,
      (
        'https' || 'http',
        'www.anibaka.com' || 'anibaka.com',
        ['watch', final code, ...],
      ) =>
        code,
      _ => null,
    };
    return code != null && _inviteCodePattern.hasMatch(code) ? code : null;
  }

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
