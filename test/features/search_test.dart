import 'dart:async';
import 'dart:convert';

import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/pages/search/search_page.dart';
import 'package:baka/pages/search/tag_page.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repository extends SourceAdapterService {
  _Repository(super.catalog);
  late final ready = Completer<void>();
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
    sourceCatalog = SourceCatalog(Instances.sp);
    sourceRepository = repository = _Repository(sourceCatalog);
    addTearDown(sourceCatalog.dispose);
    addTearDown(repository.dispose);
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
      final search = AnimeSearchController(initialSource: 2);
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

  testWidgets(
    'gv words use the selected source and retries retain the original result',
    (tester) async {
      final search = AnimeSearchController(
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
      expect(request.key, sourceCatalog.enabledBuiltinSources.first.key);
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
          return http.Response('', 503);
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
