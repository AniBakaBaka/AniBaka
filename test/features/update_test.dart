import 'dart:convert';
import 'dart:io';

import 'package:baka/app/update_presenter.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('强更仅适用于版本落后的客户端', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    apiTransport = ApiTransport(
      session: AccountSession(prefs, refreshTokens: (_) async => null),
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'app_update': {
              'platforms': {
                Platform.operatingSystem: {
                  'latest_version': '2.10',
                  'force': true,
                  'changelog': '',
                  'download_url': 'https://example.test/update',
                },
              },
            },
          }),
          200,
        ),
      ),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://example.test'),
    );
    addTearDown(apiTransport.close);
    final original = Instances.appVersion;
    addTearDown(() => Instances.appVersion = original);
    for (final (version, needsUpdate) in [
      ('2.9', true),
      ('2.10.0', false),
      ('3.0', false),
    ]) {
      Instances.appVersion = version;
      final result = await VersionService.checkUpdateInfo();
      expect(result != null, needsUpdate);
      expect(result?.forceUpdate ?? false, needsUpdate);
    }
  });
}
