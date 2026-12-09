import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/services/collection/collection_repository.dart';
import 'package:baka/playback/data/history_repository.dart';
import 'package:baka/services/source/source_catalog.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void configurePlaybackServices() {
  configureSourceServices();
  final session = AccountSession(
    Instances.sp,
    refreshTokens: (_) async => null,
  );
  final client = MockClient((_) async => http.Response('{}', 200));
  apiTransport = ApiTransport(
    session: session,
    client: client,
    version: 'test',
    credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
  );
  bangumiSession = BangumiSession(session, BangumiApi());
  collections = CollectionRepository(session, bangumiSession);
  historyRepository = HistoryRepository(session, bangumiSession);
  addTearDown(bangumiSession.api.close);
  addTearDown(client.close);
}

SourceCatalog configureSourceServices() {
  final sourceCatalog = SourceCatalog(Instances.sp);
  addTearDown(sourceCatalog.dispose);
  sourceRepository = SourceAdapterService(sourceCatalog);
  addTearDown(sourceRepository.dispose);
  return sourceCatalog;
}
