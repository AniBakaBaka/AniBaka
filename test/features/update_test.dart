import 'dart:convert';
import 'dart:io';

import 'package:baka/app/update_presenter.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('已删除的公告不会从旧线路缓存重新显示', (tester) async {
    SharedPreferences.setMockInitialValues({
      'last_announcement_content': '旧公告',
    });
    Instances.sp = await SharedPreferences.getInstance();
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(
            request.url.path == '/post/1'
                ? {'code': 0, 'data': null}
                : {
                    'app_update': {'platforms': {}},
                  },
          ),
          200,
        ),
      ),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
    await tester.pumpWidget(
      MaterialApp(navigatorKey: Instances.navigatorKey, home: const SizedBox()),
    );
    final check = VersionService.checkAndShowUpdate();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    await check;
  });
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
      expect(result.hasUpdate, needsUpdate);
      expect(result.forceUpdate, needsUpdate);
    }
  });

  test('版本清单返回 HTML 时从正式发布页恢复更新信息', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final requests = <Uri>[];
    final errors = <Object>[];
    apiTransport = ApiTransport(
      session: AccountSession(prefs, refreshTokens: (_) async => null),
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.host == 'version.anibaka.com') {
          return http.Response('<!DOCTYPE html>', 200);
        }
        return http.Response(
          jsonEncode({
            'tag_name': 'v99.1.0+1234',
            'assets': [
              {'name': 'baka-99.1.0-${Platform.operatingSystem}-test'},
            ],
          }),
          200,
        );
      }),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
      onError: errors.add,
    );
    addTearDown(apiTransport.close);
    final result = await VersionService.checkUpdateInfo();
    expect(requests.map((u) => u.toString()), [
      'https://version.anibaka.com/manifest.json',
      'https://api.github.com/repos/AniBakaBaka/AniBaka/releases/latest',
    ]);
    expect(result.latestVersion, '99.1.0');
    expect(result.hasUpdate, isTrue);
    expect(result.forceUpdate, isFalse);
    expect(result.openExternally, isTrue);
    expect(
      result.downloadUrl,
      'https://github.com/AniBakaBaka/AniBaka/releases/tag/v99.1.0%2B1234',
    );
    expect(errors, isEmpty);
  });
}
