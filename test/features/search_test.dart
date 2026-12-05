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
    String fallbackDescription = '',
    bool skipBgmEnhancement = false,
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
      repository.requests.first.response.complete([
        SourceSearchResult.internal({'title': 'visible'}),
        SourceSearchResult.internal({'title': 'hidden', 'nsfw': true}),
      ]);
      await tester.pump();
      expect(repository.requests, hasLength(5));
      expect(search.status.value, SearchStatus.loading);
      expect(search.results.value.single['title'], 'visible');
      contentFilter.value = false;
      expect(search.results.value, hasLength(2));

      final stale = repository.requests.skip(1).toList();
      search.input.text = 'second';
      search.selectSource(2);
      await tester.pump();
      expect(stale.every((r) => r.operation.isCancelled), isTrue);
      for (final request in stale) {
        request.response.complete([
          SourceSearchResult.internal({'title': 'stale'}),
        ]);
      }
      repository.requests.last.response.complete([
        SourceSearchResult.internal({'title': 'latest'}),
      ]);
      await tester.pump();
      expect(search.results.value.single['title'], 'latest');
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
    for (var i = 0; i < 2; i++) {
      await tester.drag(find.byType(GridView), const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(offsets, ['0', '15']);
  });
}
