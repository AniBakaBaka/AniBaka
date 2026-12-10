import 'dart:async';

import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/services/search/search_history_store.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/source/runtime/source_operation.dart';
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
    requests.add((operation: SourceOperation.current!, response: response));
    return response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repository repository;
  late SearchHistoryStore historyStore;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    historyStore = SearchHistoryStore(Instances.sp);
    final sourceCatalog = SourceCatalog(Instances.sp);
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
      final search = AnimeSearchController(
        repository: repository,
        historyStore: historyStore,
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

  testWidgets(
    'aggregate results stream in bounded batches and late sources cannot overwrite a new search',
    (tester) async {
      final search = AnimeSearchController(
        repository: repository,
        historyStore: historyStore,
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
}
