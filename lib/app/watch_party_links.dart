import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/features/watch_party/watch_party_models.dart';
import 'package:baka/features/watch_party/watch_party_service.dart';
import 'package:baka/utils/toast_utils.dart';

typedef PartyJoined = void Function(WatchPartyService party);

class WatchPartyLinks {
  WatchPartyLinks(this.party, {Stream<Uri>? incoming}) {
    _linkSubscription = (incoming ?? AppLinks().uriLinkStream).listen(
      (uri) {
        final code = WatchPartyInvite.codeFromUri(uri);
        if (code != null) unawaited(joinInviteLink(code));
      },
      onError: (Object error, StackTrace stackTrace) {
        Log.w('WatchParty', 'Unable to process app link', error, stackTrace);
      },
    );
  }

  final WatchPartyService party;
  final _ready = Completer<PartyJoined?>();
  bool _closed = false;
  int _revision = 0;
  String? _joiningCode;

  void markReady(PartyJoined onJoined) {
    if (!_ready.isCompleted) _ready.complete(onJoined);
  }

  Future<void> close() async {
    _closed = true;
    _revision++;
    if (!_ready.isCompleted) _ready.complete(null);
    await _linkSubscription.cancel();
  }

  late final StreamSubscription<Uri> _linkSubscription;

  /// 冷启动时等待首帧，只有最新一次邀请可以打开房间。
  Future<void> joinInviteLink(String code) async {
    final normalized = code.trim();
    if (_closed || normalized.isEmpty || normalized == _joiningCode) return;
    final revision = ++_revision;
    _joiningCode = normalized;
    try {
      final onJoined = await _ready.future;
      if (onJoined == null || revision != _revision) return;
      await party.joinInvite(normalized);
      if (revision != _revision) return;
      onJoined(party);
    } catch (error, stackTrace) {
      if (revision != _revision) return;
      Log.w('WatchParty', 'Unable to join watch party', error, stackTrace);
      showSnackBar(
        error.toString().replaceFirst('Bad state: ', ''),
        isError: true,
      );
    } finally {
      if (revision == _revision) _joiningCode = null;
    }
  }
}
