import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/app/app_runtime.dart';
import 'package:baka/app_state.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:baka/features/danmaku/danmaku_repository.dart';
import 'package:baka/services/history/history_repository.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/services/download/download_manager.dart';
import 'package:baka/services/source/rule_repository_service.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AppRuntime createTestRuntime({
  http.Client? client,
  AccountSession? account,
  ApiTransport? api,
  BangumiSession? bangumi,
  HistoryRepository? history,
  CollectionRepository? collections,
  SourceCatalog? sourceCatalog,
  SourceAdapterService? sources,
  RuleRepositoryService? rules,
  DownloadService? downloads,
  DanmakuRepository? danmaku,
  AppState? appState,
}) {
  final ownedCatalog = sourceCatalog == null;
  final catalog = sourceCatalog ?? SourceCatalog(Instances.sp);
  final ownedSources = sources == null;
  final sourceRepo = sources ?? SourceAdapterService(catalog);
  final ownedRules = rules == null;
  final ruleRepo = rules ?? RuleRepositoryService(catalog);
  final ownedAccount = account == null;
  final session =
      account ?? AccountSession(Instances.sp, refreshTokens: (_) async => null);
  final ownedClient = client == null && api == null;
  final httpClient =
      client ?? MockClient((_) async => http.Response('{}', 200));
  final transport =
      api ??
      ApiTransport(
        session: session,
        client: httpClient,
        version: 'test',
        credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      );
  final ownedBangumi = bangumi == null;
  final bangumiClient = ownedBangumi
      ? MockClient((_) async => http.Response('{}', 200))
      : null;
  final bangumiSession =
      bangumi ??
      BangumiSession(
        session,
        BangumiApi(client: bangumiClient),
        oauth: BangumiOAuthBroker(api: transport),
      );
  final collectionRepo =
      collections ?? CollectionRepository(session, bangumiSession);
  final historyRepo = history ?? HistoryRepository(session, bangumiSession);
  final danmakuRepo = danmaku ?? DanmakuRepository(api: transport);
  final ownedDownloads = downloads == null;
  final downloadRepo = downloads ?? DownloadService(danmaku: danmakuRepo);
  final ownedAppState = appState == null;
  final state = appState ?? AppState(Instances.sp);
  final runtime = AppRuntime.test(
    account: session,
    api: transport,
    bangumi: bangumiSession,
    history: historyRepo,
    collections: collectionRepo,
    sourceCatalog: catalog,
    sources: sourceRepo,
    rules: ruleRepo,
    downloads: downloadRepo,
    danmaku: danmakuRepo,
    appState: state,
    cleanup: [
      if (ownedAppState) state.dispose,
      if (ownedDownloads) downloadRepo.dispose,
      danmakuRepo.clearCache,
      if (ownedRules) ruleRepo.dispose,
      if (ownedSources) sourceRepo.dispose,
      if (ownedCatalog) catalog.dispose,
      if (ownedBangumi) bangumiSession.api.close,
      if (ownedClient) httpClient.close,
      if (ownedAccount) session.close,
    ],
  );
  addTearDown(runtime.close);
  return runtime;
}
