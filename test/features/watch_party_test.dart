import 'package:baka/playback/domain/playback_state.dart';
import '../support/app_dependencies.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:baka/core/account_session.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/domain/watch_party.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _invite = WatchPartyInvite(
  roomId: 'room-1',
  inviteCode: 'invite-1',
  inviteUrl: 'https://www.anibaka.com/watch/invite-1',
  syncplayHost: 'sync.anibaka.com',
  syncplayPort: 8999,
  syncplayRoom: '1234567890',
  title: 'Show',
  episodeIndex: 0,
);

Map<String, dynamic> _snapshot({
  int revision = 1,
  bool canControl = true,
  int position = 0,
}) => <String, dynamic>{
  'v': 1,
  'type': 'room.snapshot',
  'revision': revision,
  'payload': <String, dynamic>{
    'roomId': 'room-1',
    'inviteCode': 'invite-1',
    'syncplayRoom': '1234567890',
    'ownerId': 'member-1',
    'selfId': 'member-1',
    'revision': revision,
    'serverTime': 0,
    'playback': <String, dynamic>{'position': position, 'paused': true},
    'media': const <String, dynamic>{
      'bgmSubjectId': 1,
      'episodeIndex': 0,
      'title': 'Show',
      'duration': 1440,
    },
    'members': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'member-1',
        'name': 'Tester',
        'protocol': 'anibaka',
        'verified': true,
        'controller': canControl,
        'ready': false,
      },
    ],
    'chat': null,
  },
};

class _Player extends PlaybackController {
  _Player() {
    timeline.value = timeline.value.copyWith(
      duration: const Duration(hours: 1),
    );
  }

  Completer<void>? seekGate;
  final seeking = Completer<void>();
  final permissions = <bool>[];

  @override
  Future<void> configureWatchParty({
    required bool connected,
    required bool canControl,
  }) async {
    permissions.add(canControl);
    await super.configureWatchParty(
      connected: connected,
      canControl: canControl,
    );
  }

  @override
  Future<void> play({bool remote = false}) async {
    core.value = core.value.copyWith(playing: true);
  }

  @override
  Future<void> pause({bool remote = false}) async {
    core.value = core.value.copyWith(playing: false);
  }

  @override
  Future<void> seek(
    Duration target, {
    bool fromSlider = false,
    bool remote = false,
  }) async {
    if (!seeking.isCompleted) seeking.complete();
    await seekGate?.future;
    await super.seek(target, remote: remote);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('room lifecycle', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });

    test(
      'leaving invalidates an in-flight join before it requests a ticket',
      () async {
        final inviteCompleter = Completer<WatchPartyInvite>();
        var ticketRequests = 0;
        final service = WatchPartyService(
          session: AccountSession(
            Instances.sp,
            refreshTokens: (_) async => null,
          ),
          getInviteRequest: (_) => inviteCompleter.future,
          joinRoomRequest: (_, _) async {
            ticketRequests++;
            return 'ws://unused';
          },
        );

        final joining = service.joinInvite('invite-1', nickname: 'Tester');
        expect(
          service.state.value.status,
          WatchPartyConnectionStatus.connecting,
        );

        await service.leave();
        inviteCompleter.complete(_invite);
        await joining;

        expect(ticketRequests, 0);
        expect(
          service.state.value.status,
          WatchPartyConnectionStatus.disconnected,
        );
      },
    );
  });

  group('socket', () {
    final testHttpOverrides = HttpOverrides.current;

    setUpAll(() async {
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
    });
    tearDownAll(() => HttpOverrides.global = testHttpOverrides);

    test(
      'permissions update only on change and restore after reconnect',
      () async {
        configurePlaybackServices();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final ready = [Completer<void>(), Completer<void>()];
        final sockets = <WebSocket>[];
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          final index = sockets.length;
          sockets.add(socket);
          socket.add(jsonEncode(_snapshot()));
          socket.listen((raw) {
            final message = jsonDecode(raw as String);
            if (message['type'] == 'ready.set') ready[index].complete();
          });
        });
        final service = WatchPartyService(
          session: AccountSession(
            Instances.sp,
            refreshTokens: (_) async => null,
          ),
          getInviteRequest: (_) async => _invite,
          joinRoomRequest: (_, _) async =>
              'ws://${server.address.address}:${server.port}/room',
        );
        final player = _Player();
        final content = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap({
            'source': '_local',
            'localFilePath': 'test.mp4',
          }),
        );
        service.attachPlayer(player, content, onEpisodeRequested: (_) async {});
        addTearDown(() async {
          await service.dispose();
          await player.dispose();
          await content.dispose();
        });
        await service.joinInvite('invite-1');
        await ready[0].future.timeout(const Duration(seconds: 5));
        expect(player.permissions, [true]);
        for (final (revision, canControl) in [
          (2, true),
          (3, false),
          (4, true),
        ]) {
          final received = Completer<void>();
          void onState() {
            if (service.state.value.snapshot?.revision == revision &&
                !received.isCompleted) {
              received.complete();
            }
          }

          service.state.addListener(onState);
          sockets[0].add(
            jsonEncode(_snapshot(revision: revision, canControl: canControl)),
          );
          await received.future.timeout(const Duration(seconds: 5));
          service.state.removeListener(onState);
        }
        expect(player.permissions, [true, false, true]);
        await sockets[0].close();
        await ready[1].future.timeout(const Duration(seconds: 5));
        expect(service.state.value.connected, isTrue);
        expect(player.permissions, [true, false, true, false, true]);
        final closed = Completer<void>();
        void onClose() {
          if (service.state.value.snapshot == null && !closed.isCompleted) {
            closed.complete();
          }
        }

        service.state.addListener(onClose);
        sockets[1].add(jsonEncode({'type': 'room.closed'}));
        await closed.future.timeout(const Duration(seconds: 5));
        service.state.removeListener(onClose);
        expect(service.state.value.status, WatchPartyConnectionStatus.failed);
        expect(service.state.value.error, '房间已结束');
      },
    );

    test(
      'room revisions deduplicate events and recover a missing chat revision',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final message = {
          'id': 'm',
          'memberId': 'member-1',
          'username': 'Tester',
          'message': 'hello',
        };
        final recovery = _snapshot(revision: 6, canControl: false);
        recovery['payload']['chat'] = [message];
        late WebSocket peer;
        var pings = 0;
        server.listen((request) async {
          peer = await WebSocketTransformer.upgrade(request);
          peer.add(jsonEncode(_snapshot()..['type'] = 'member.updated'));
          peer.listen((raw) {
            if (jsonDecode(raw as String)['type'] == 'ping') {
              pings++;
              peer.add(jsonEncode(recovery));
            }
          });
        });
        final service = WatchPartyService(
          session: AccountSession(
            Instances.sp,
            refreshTokens: (_) async => null,
          ),
          getInviteRequest: (_) async => _invite,
          joinRoomRequest: (_, _) async =>
              'ws://${server.address.address}:${server.port}',
        );
        addTearDown(service.dispose);
        await service.joinInvite('invite-1');
        final updates = <WatchPartySnapshot>[];
        final recovered = Completer<void>();
        void onState() {
          final snapshot = service.state.value.snapshot!;
          updates.add(snapshot);
          if (snapshot.revision == 6 && !recovered.isCompleted) {
            recovered.complete();
          }
        }

        service.state.addListener(onState);
        final chat = {
          'type': 'chat.message',
          'revision': 2,
          'payload': message,
        };
        final playback = _snapshot(revision: 3)..['type'] = 'playback.updated';
        playback['payload']['chat'] = [message];
        for (final event in [
          _snapshot(),
          chat,
          chat,
          playback,
          _snapshot(),
          {...chat, 'revision': 6},
          {...chat, 'revision': 6},
        ]) {
          peer.add(jsonEncode(event));
        }
        await recovered.future.timeout(const Duration(seconds: 5));
        service.state.removeListener(onState);
        expect(updates.map((snapshot) => snapshot.revision), [2, 3, 6]);
        expect(updates[1].chat, same(updates.first.chat));
        expect(updates[1].members, same(updates.first.members));
        expect(updates.last.chat.single.id, 'm');
        expect(updates.last.canControl, isFalse);
        expect(pings, 1);
      },
    );
  });

  group('queued snapshots', () {
    test(
      'queued snapshots reach the latest position after a blocked seek',
      () async {
        final overrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = overrides);
        SharedPreferences.setMockInitialValues({});
        Instances.sp = await SharedPreferences.getInstance();
        configurePlaybackServices();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final connected = Completer<WebSocket>();
        server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          connected.complete(socket);
          socket.listen((_) {});
          socket.add(jsonEncode(_snapshot(position: 10)));
        });
        final service = WatchPartyService(
          session: AccountSession(
            Instances.sp,
            refreshTokens: (_) async => null,
          ),
          getInviteRequest: (_) async => _invite,
          joinRoomRequest: (_, _) async =>
              'ws://${server.address.address}:${server.port}',
        );
        final player = _Player()..seekGate = Completer<void>();
        final finished = Completer<void>();
        player.timeline.addListener(() {
          if (player.timeline.value.position.inSeconds == 30) {
            finished.complete();
          }
        });
        player.timeline.value = player.timeline.value.copyWith(
          duration: const Duration(hours: 2),
        );
        final content = PlaybackContent(
          sources: sourceRepository,
          collections: collections,
          history: historyRepository,
          request: PlaybackRequest.fromMap({
            'source': '_local',
            'localFilePath': 'test.mp4',
          }),
        );
        service.attachPlayer(player, content, onEpisodeRequested: (_) async {});
        addTearDown(() async {
          await service.dispose();
          await player.dispose();
          await content.dispose();
        });
        await service.joinInvite('code');
        await player.seeking.future;
        final received = Completer<void>();
        service.state.addListener(() {
          if (service.state.value.snapshot?.revision == 3 &&
              !received.isCompleted) {
            received.complete();
          }
        });
        final socket = await connected.future;
        for (var i = 2; i <= 3; i++) {
          socket.add(jsonEncode(_snapshot(revision: i, position: i * 10)));
        }
        await received.future.timeout(const Duration(seconds: 10));
        player.seekGate!.complete();
        await finished.future.timeout(const Duration(seconds: 10));
        expect(player.timeline.value.position.inSeconds, 30);
      },
    );
  });
}
