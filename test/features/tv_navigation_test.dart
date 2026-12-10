import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:baka/instance.dart';
import 'package:baka/pages/player/tv_player_layout.dart';
import 'package:baka/playback/application/playback_content.dart';
import 'package:baka/playback/application/playback_session.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/playback/domain/playback_episode.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/integrations/watch_party.dart';
import 'package:baka/playback/presentation/player_view.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/widgets/platform/tv/tv_episode_selector.dart';

import '../support/app_dependencies.dart';

class _OpenedSession extends PlaybackSession {
  _OpenedSession({
    required super.content,
    required super.controller,
    required super.party,
  }) : super(onNotice: (message, {isError = false}) => fail(message));

  @override
  bool get hasOpenedMedia => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    configurePlaybackServices();
  });

  testWidgets('遥控器从播放器焦点快进，返回逐层关闭选集和控制栏', (tester) async {
    Instances.isTV = true;
    addTearDown(() => Instances.isTV = false);
    final controller = PlaybackController();
    final content = PlaybackContent(
      request: PlaybackRequest(
        source: '_local',
        episodes: const [
          PlaybackEpisode(title: 'EP1', lines: ['video']),
        ],
      ),
      sources: sourceRepository,
      collections: collections,
      history: historyRepository,
    );
    final party = WatchPartyService(session: historyRepository.session);
    final session = _OpenedSession(
      content: content,
      controller: controller,
      party: party,
    );
    controller.timeline.value = const (
      position: Duration.zero,
      buffered: Duration.zero,
      duration: Duration(minutes: 1),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TvPlayerLayout(session: session, onWatchPartyPressed: () {}),
      ),
    );
    final gesture = find.byWidgetPredicate(
      (w) => w is GestureDetector && w.onHorizontalDragStart != null,
    );
    Focus.of(tester.element(gesture.first)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    expect(controller.timeline.value.position.inSeconds, 10);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    expect(controller.timeline.value.position.inSeconds, 20);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(find.text('快进10s'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(find.byType(TvEpisodeSelector), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(TvEpisodeSelector), findsNothing);
    expect(find.text('快进10s'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('快进10s'), findsNothing);
    expect(find.byType(BakaPlayer), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await session.dispose();
    await party.dispose();
  });
}
