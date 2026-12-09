import 'dart:async';
import 'dart:convert';

import 'package:baka/app/app_routes.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/anime_filter.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/pages/search/search_page.dart';
import 'package:baka/pages/search/tag_page.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/widgets/search/tag_filter_sheet.dart';
import 'package:baka/widgets/platform/tv/tv_search_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repository extends SourceAdapterService {
  _Repository(super.catalog);
  late final ready = Completer<void>();
  final catalogReads = <Completer<PlaybackRequest?>>[];

  @override
  Future<PlaybackRequest?> buildPlaybackRequest(
    SourceSearchResult item, {
    Map<String, dynamic> metadata = const {},
  }) {
    final result = Completer<PlaybackRequest?>();
    catalogReads.add(result);
    return result.future;
  }

  final requests =
      <
        ({
          String key,
          String query,
          SourceOperation operation,
          Completer<List<SourceSearchResult>> response,
        })
      >[];

  @override
  Future<void> init() => ready.future;

  @override
  Future<List<SourceSearchResult>> search(
    String sourceKey,
    String query, {
    bool enhanceWithBgm = true,
  }) {
    final response = Completer<List<SourceSearchResult>>();
    requests.add((
      key: sourceKey,
      query: query,
      operation: SourceOperation.current!,
      response: response,
    ));
    return response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repository repository;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    final sourceCatalog = SourceCatalog(Instances.sp);
    sourceRepository = repository = _Repository(sourceCatalog);
    addTearDown(sourceCatalog.dispose);
    addTearDown(repository.dispose);
  });

  testWidgets('filter drafts apply or cancel on both layouts', (tester) async {
    final tags = {'热血', 'TV'};
    final original = AnimeFilter(tags: tags);
    tags.clear();
    expect(original, AnimeFilter(tags: {'TV', '热血'}));
    expect(original.tags, ['TV', '热血']);
    expect(() => original.tags.clear(), throwsUnsupportedError);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in [const Size(420, 800), const Size(1100, 800)]) {
      await tester.binding.setSurfaceSize(size);
      AnimeFilter? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await TagFilterSheet.show(context, original);
              },
              child: const Text('筛选'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('重置'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      await tester.tap(find.text('筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('春季 · 4月'));
      await tester.tap(find.text('应用筛选'));
      await tester.pumpAndSettle();
      expect(result!.tags, original.tags);
      expect(result!.year, DateTime.now().year);
      expect(result!.season, AnimeSeason.spring);
    }
  });

  testWidgets(
    'numeric gv links open the post API and share the normal search history',
    (tester) async {
      final paths = <String>[];
      apiTransport = ApiTransport(
        session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
        client: MockClient((request) async {
          paths.add(request.url.path);
          return http.Response(
            '{"code":0,"data":{"id":73,"title":"Post"}}',
            200,
          );
        }),
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
      addTearDown(apiTransport.close);
      final search = AnimeSearchController(
        repository: repository,
        initialSource: 2,
      );
      addTearDown(search.dispose);
      search.input.text = 'gv73';
      await search.submit();
      expect(paths, ['/post/73']);
      expect(search.history.value, ['gv73']);
      expect(search.results.value.single.title, 'Post');
      expect(repository.requests, isEmpty);
      repository.ready.complete();
    },
  );

  testWidgets('TV 光标和遥控器移动不搜索，切换源复用同一个 gv 请求', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final paths = <String>[];
    final response = Completer<http.Response>();
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient((request) {
        paths.add(request.url.path);
        return response.future;
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    repository.ready.complete();
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TvSearchPage())),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, 'gv73');
    await tester.pump();
    final clearIcon = tester.widget(find.byIcon(Icons.close));
    tester.widget<TextField>(field).controller!.selection =
        const TextSelection.collapsed(offset: 2);
    await tester.pump();
    expect(tester.widget(find.byIcon(Icons.close)), same(clearIcon));
    expect(paths, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    Focus.of(tester.element(find.text('BGM'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('聚合搜索'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(paths, ['/post/73']);
    response.complete(
      http.Response('{"code":0,"data":{"id":73,"title":"Post"}}', 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('Post'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(paths, ['/post/73']);
    expect(repository.requests, isEmpty);

    Focus.of(tester.element(find.byIcon(Icons.close))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(
      Focus.of(tester.element(find.byIcon(Icons.search))).hasPrimaryFocus,
      isTrue,
    );
    expect(find.text('搜索你想看的番剧'), findsOneWidget);
  });

  testWidgets('TV 搜索沿用指定的片源与关键词，连按结果只读取一次剧集目录', (tester) async {
    Instances.isTV = true;
    addTearDown(() => Instances.isTV = false);
    await tester.pumpWidget(
      MaterialApp(
        onGenerateRoute: buildAppRoute,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => NavigationService.toSearch(
              context,
              keyword: 'Show',
              initialSource: 2,
            ),
            child: const Text('搜索'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('搜索'));
    repository.ready.complete();
    await tester.pumpAndSettle();
    expect(find.byType(TvSearchPage), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Show',
    );
    final request = repository.requests.single;
    expect(request.key, repository.catalog.enabledBuiltinSources.first.key);
    expect(request.query, 'Show');
    request.response.complete([
      SourceSearchResult(
        Series('s1', '匹配番剧'),
        source: request.key,
        displayName: '来源',
      ),
    ]);
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text('匹配番剧'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(repository.catalogReads, hasLength(1));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    repository.catalogReads.single.complete(null);
    await tester.pump();
    expect(find.byType(TvSearchPage), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('returning from verification retries the selected search', (
    tester,
  ) async {
    repository.ready.complete();
    await tester.pumpWidget(
      const MaterialApp(home: SearchPage(k: 'one', initialSource: 2)),
    );
    await tester.pump();
    final first = repository.requests.single;
    first.response.completeError(
      SourceSearchVerificationRequired(
        Uri.https('search.test', '/search', {'wd': 'one'}),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('站点要求验证，打开搜索页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('search.test'), findsOneWidget);
    await tester.tap(find.text('完成并重试'));
    await tester.pump();
    expect(repository.requests, hasLength(2));
    final retried = repository.requests.last;
    expect((retried.key, retried.query), (first.key, first.query));
    retried.response.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('未找到结果'), findsOneWidget);
  });

  testWidgets(
    'gv words use the selected source and retries retain the original result',
    (tester) async {
      final search = AnimeSearchController(
        repository: repository,
        initialKeyword: 'gvoice',
        initialSource: 2,
      );
      addTearDown(search.dispose);
      repository.ready.complete();
      await tester.pump();
      expect(repository.requests.single.query, 'gvoice');
      repository.requests.single.response.completeError(StateError('offline'));
      await tester.pump();
      expect(search.status.value, SearchStatus.failed);
      final retry = search.submit();
      await tester.pump();
      final result = SourceSearchResult(
        Series('s1', 'Original'),
        source: 'adapter',
        displayName: 'Adapter',
      );
      repository.requests.last.response.complete([result]);
      await retry;
      await search.submit();
      expect(repository.requests, hasLength(2));
      expect(search.results.value.single, same(result));
      expect(result.cardData['title'], 'Original');
    },
  );

  testWidgets(
    'typing during startup, submitting and switching layout share one search',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SearchPage(k: 'old', initialSource: 2)),
      );
      await tester.enterText(find.byType(TextField), 'new');
      repository.ready.complete();
      await tester.pump(const Duration(milliseconds: 299));
      expect(repository.requests, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.tap(find.byTooltip('切换为竖向源列表'));
      await tester.pumpAndSettle();
      expect(find.text('正在搜索…'), findsOneWidget);
      final request = repository.requests.single;
      expect(request.query, 'new');
      expect(request.key, repository.catalog.enabledBuiltinSources.first.key);
      request.response.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('未找到结果'), findsOneWidget);
      await tester.tap(find.byTooltip('清空搜索词'));
      await tester.pumpAndSettle();
      expect(find.text('最近搜索'), findsOneWidget);
      expect(find.text('new'), findsOneWidget);
      expect(find.text('old'), findsNothing);
    },
  );

  testWidgets(
    'aggregate results stream in bounded batches and late sources cannot overwrite a new search',
    (tester) async {
      final search = AnimeSearchController(
        repository: repository,
        initialKeyword: 'first',
        initialSource: 1,
      );
      addTearDown(search.dispose);
      addTearDown(() => contentFilter.value = false);
      contentFilter.value = true;
      repository.ready.complete();
      await tester.pump();
      expect(repository.requests, hasLength(4));
      await tester.pump(const Duration(seconds: 9));
      expect(repository.requests, hasLength(4));
      expect(repository.requests.first.operation.isCancelled, isFalse);
      repository.requests.first.response.complete([
        SourceSearchResult.post({'title': 'visible'}),
        SourceSearchResult.post({'title': 'hidden', 'nsfw': true}),
      ]);
      await tester.pump();
      expect(repository.requests, hasLength(5));
      expect(search.status.value, SearchStatus.loading);
      expect(search.results.value.single.title, 'visible');
      contentFilter.value = false;
      expect(search.results.value, hasLength(2));

      final stale = repository.requests.skip(1).toList();
      search.input.text = 'second';
      search.selectSource(2);
      await tester.pump();
      expect(stale.every((r) => r.operation.isCancelled), isTrue);
      for (final request in stale) {
        request.response.complete([
          SourceSearchResult.post({'title': 'stale'}),
        ]);
      }
      repository.requests.last.response.complete([
        SourceSearchResult.post({'title': 'latest'}),
      ]);
      await tester.pump();
      expect(search.results.value.single.title, 'latest');
      expect(search.history.value, ['second']);
      expect(search.status.value, SearchStatus.done);
    },
  );

  testWidgets('a full but invisible tag page still loads the next raw offset', (
    tester,
  ) async {
    final offsets = <String>[];
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient((request) async {
        final offset = request.url.queryParameters['offset']!;
        offsets.add(offset);
        if (offset == '15' && offsets.length == 2) {
          return http.Response('', 429);
        }
        final rows = offset == '0' ? List.generate(15, (id) => {'id': id}) : [];
        return http.Response(jsonEncode({'data': rows}), 200);
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    await tester.pumpWidget(const MaterialApp(home: TagPage('动画', 0)));
    await tester.pumpAndSettle();
    expect(offsets, ['0']);
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(GridView), const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(offsets, ['0', '15', '15']);
  });
}
