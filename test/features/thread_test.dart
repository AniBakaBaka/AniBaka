import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:baka/core/account_session.dart';
import 'package:baka/app_state.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/thread/thread_controller.dart';
import 'package:baka/pages/thread/thread_page.dart';
import 'package:baka/widgets/comment/comment_widget.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/app_dependencies.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sending preserves a failed or edited draft and coalesces taps', (
    tester,
  ) async {
    final sends = <Completer<bool>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommentInputWidget(
            onSendComment: (_) {
              sends.add(Completer<bool>());
              return sends.last.future;
            },
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    final send = find.byTooltip('发送');
    String draft() => tester.widget<TextField>(field).controller!.text;
    await tester.enterText(field, 'first');
    await tester.pump();
    await tester.tap(send);
    await tester.tap(send);
    expect(sends, hasLength(1));
    sends.last.complete(false);
    await tester.pump();
    expect(draft(), 'first');
    await tester.tap(send);
    await tester.enterText(field, 'next draft');
    sends.last.complete(true);
    await tester.pump();
    expect(draft(), 'next draft');
    await tester.tap(send);
    sends.last.complete(true);
    await tester.pump();
    expect(draft(), isEmpty);
  });

  testWidgets(
    'the reply sheet stays open for a failed send and closes after retry',
    (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => CommentInputWidget.show(context, (text) async {
                  expect(text, 'reply');
                  return ++attempts == 2;
                }),
                child: const Text('回复'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('回复'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' reply ');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.text(' reply '), findsOneWidget);
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(attempts, 2);
    },
  );

  testWidgets('comment timestamps include the start of a part', (tester) async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    configurePlaybackServices();
    final seeks = <(int?, Duration)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              CommentList(
                comments: const [
                  {
                    'id': 1,
                    'content': '00:00 and P2 01:02',
                    'time': '2026-01-01',
                  },
                ],
                onReply: (_, _, _) async => true,
                onSeek: (part, position) => seeks.add((part, position)),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tapOnText(find.textRange.ofSubstring('00:00'));
    await tester.tapOnText(find.textRange.ofSubstring('P2 01:02'));
    expect(seeks, [(null, Duration.zero), (2, const Duration(seconds: 62))]);
  });

  testWidgets(
    'switching episode comments keeps the post and ignores old replies',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      configurePlaybackServices();
      final pending = Completer<http.Response>();
      final paths = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        paths.add(path);
        return switch (path) {
          '/comments' => http.Response('{"code":0,"data":[]}', 200),
          '/p1/episodes/901/comments' => pending.future,
          '/p1/episodes/903/comments' => http.Response(
            '[{"content":"Third","createdAt":1,"replies":[]}]',
            200,
          ),
          _ => throw StateError(path),
        };
      });
      apiTransport = ApiTransport(
        session: apiTransport.session,
        client: client,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
      addTearDown(client.close);
      Widget episode(int id) => MaterialApp(
        home: Scaffold(
          body: EpisodeComments(
            postId: 1,
            episode: (bgmEpisodeId: id, title: 'EP$id'),
          ),
        ),
      );
      await tester.pumpWidget(episode(901));
      await tester.pump();
      await tester.pumpWidget(episode(903));
      await tester.pumpAndSettle();
      pending.complete(
        http.Response('[{"content":"First","createdAt":1,"replies":[]}]', 200),
      );
      await tester.pump();
      expect(find.text('Third'), findsOneWidget);
      expect(find.text('First'), findsNothing);
      expect(paths, [
        '/comments',
        '/p1/episodes/901/comments',
        '/p1/episodes/903/comments',
      ]);
    },
  );

  testWidgets('QQ avatar thumbnails follow the physical display size', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    configurePlaybackServices();
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              CommentList(
                comments: const [
                  {
                    'id': 1,
                    'uqq': '12345',
                    'content': 'hello',
                    'time': '2026-01-01',
                  },
                ],
                onReply: (_, _, _) async => true,
              ),
            ],
          ),
        ),
      ),
    );
    (int?, String?) avatar() {
      final image =
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      final provider = image.imageProvider as CachedNetworkImageProvider;
      return (image.width, Uri.parse(provider.url).queryParameters['s']);
    }

    expect(avatar(), (36, '40'));
    tester.view.devicePixelRatio = 2;
    await tester.pump();
    expect(avatar(), (72, '100'));
  });

  testWidgets(
    'long reply chains build only the viewport and preserve row order',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      configurePlaybackServices();
      final time = DateTime.now().toIso8601String();
      final comments = <Map>[
        {
          'id': -1,
          'pid': 0,
          'content': 'Notice',
          'time': time,
          'replies': [
            for (var i = 0; i < 1000; i++)
              {'id': i, 'uname': 'User', 'content': 'reply $i'},
          ],
        },
        {'id': 2, 'content': 'Next comment', 'time': time},
      ];
      Widget view(List<Map> data) => MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              CommentList(comments: data, onReply: (_, _, _) async => true),
            ],
          ),
        ),
      );
      await tester.pumpWidget(view(comments));
      final replies = find.textContaining('User：reply ', skipOffstage: false);
      expect(replies.evaluate().length, inInclusiveRange(2, 50));
      expect(find.textContaining('reply 999'), findsOneWidget);
      expect(find.textContaining('reply 0', skipOffstage: false), findsNothing);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -550));
      await tester.pumpAndSettle();
      expect(replies.evaluate().length, lessThan(50));
      final scroll = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      scroll.jumpTo(0);
      await tester.pump();
      await tester.tap(find.byTooltip('关闭置顶评论，内容更新后再次显示'));
      await tester.pumpAndSettle();
      expect(find.text('Next comment', findRichText: true), findsOneWidget);
      expect(replies, findsNothing);
      comments.add({'id': 3, 'content': 'Appended', 'time': time});
      await tester.pumpWidget(view(comments));
      expect(find.text('Appended', findRichText: true), findsOneWidget);
      await tester.pumpWidget(
        view([
          {'id': 4, 'content': 'Refreshed', 'time': time},
        ]),
      );
      expect(find.text('Refreshed', findRichText: true), findsOneWidget);
    },
  );

  testWidgets(
    'swiping channels loads the destination and restores the previous scroll position',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      await Hive.openBox<Map>(
        AppStorage.threadCommentsBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      Get.put(AppState());
      addTearDown(Get.reset);
      final channels = <String>[];
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        version: 'test',
        client: MockClient((request) async {
          final pid = request.url.queryParameters['pid']!;
          channels.add(pid);
          return http.Response(
            jsonEncode({
              'code': 0,
              'data': [
                for (var i = 0; i < 18; i++)
                  {
                    'id': i,
                    'content': 'channel $pid post $i',
                    'time': '2026-01-01',
                  },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(apiTransport.close);
      await tester.pumpWidget(const MaterialApp(home: ThreadPage()));
      await tester.pumpAndSettle();
      final first = find.byKey(const PageStorageKey(6));
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(of: first, matching: find.byType(Scrollable)).first,
          )
          .position;
      await tester.drag(first, const Offset(0, -350));
      await tester.pumpAndSettle();
      final originalPosition = position();
      final saved = originalPosition.pixels;
      expect(saved, greaterThan(0));
      final width = tester.getSize(first).width;
      final swipe = await tester.startGesture(tester.getCenter(first));
      await swipe.moveBy(Offset(-width * 0.2, 0));
      await tester.pump();
      expect(channels, ['6']);
      await swipe.moveBy(Offset(-width * 0.5, 0));
      await tester.pump();
      expect(channels, ['6', '8']);
      await swipe.up();
      await tester.pumpAndSettle();
      expect(find.text('channel 8 post 0', findRichText: true), findsOneWidget);
      await tester.tap(find.text('#茶馆'));
      await tester.pumpAndSettle();
      expect(position(), same(originalPosition));
      expect(originalPosition.pixels, closeTo(saved, 1));
      expect(channels, ['6', '8']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'refresh supersedes pagination and only page one enters the cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      final cache = await Hive.openBox<Map>(
        AppStorage.threadCommentsBoxName,
        bytes: Uint8List(0),
      );
      addTearDown(Hive.close);
      final pending = Completer<http.Response>();
      final started = Completer<void>();
      final pages = <int>[];
      http.Response response(Iterable<int> ids) => http.Response(
        jsonEncode({
          'code': 0,
          'data': [
            for (final id in ids) {'id': id},
          ],
        }),
        200,
      );
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
        version: 'test',
        client: MockClient((request) async {
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          if (pages.length == 2) {
            started.complete();
            return pending.future;
          }
          if (page == 2) return response([20, 21]);
          return response(
            List.generate(20, (i) => i + (pages.length == 1 ? 0 : 1)),
          );
        }),
      );
      addTearDown(apiTransport.close);
      final tab = ThreadController(6);
      addTearDown(tab.dispose);
      await tab.load();
      final stale = tab.load();
      expect(tab.load(), same(stale));
      await started.future;
      await tab.load(refresh: true);
      pending.complete(response([99]));
      await stale;
      await tab.load();
      expect(pages, [1, 2, 1, 2]);
      expect(tab.comments.map((c) => c['id']), List.generate(21, (i) => i + 1));
      expect(cache.get('raw_comments_6')!['data'], hasLength(20));
      expect(tab.hasMore, isFalse);
    },
  );
}
