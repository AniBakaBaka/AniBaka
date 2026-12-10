import 'package:baka/core/account_session.dart';
import 'dart:async';
import 'package:baka/api/api_config.dart';
import 'package:baka/api/anibaka_api.dart';
import 'package:baka/api/bangumi_account_api.dart';
import 'package:baka/api/post.dart';
import 'package:baka/services/account/login_service.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/models/collection.dart';
import 'package:baka/models/app_user.dart';
import 'package:baka/models/token_response.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:io';

import 'package:baka/instance.dart';
import 'package:baka/core/api_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final testHttpOverrides = HttpOverrides.current;

  setUpAll(() {
    HttpOverrides.global = null;
  });
  tearDownAll(() {
    HttpOverrides.global = testHttpOverrides;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    apiTransport = ApiTransport(
      session: AccountSession(Instances.sp, refreshTokens: (_) async => null),
      client: MockClient(
        (request) async =>
            throw StateError('Unexpected request: ${request.url}'),
      ),
      version: 'test',
      credentialOrigin: () => Uri.parse('https://www.anibaka.com'),
    );
    addTearDown(apiTransport.close);
  });

  void useClient(http.Client client, {void Function(Object)? onError}) {
    apiTransport = ApiTransport(
      session: apiTransport.session,
      client: client,
      version: 'test',
      credentialOrigin: () => Uri.parse(ApiConfig.host),
      onError: onError,
    );
    addTearDown(client.close);
  }

  test(
    'HTTP, envelope, JSON and network failures retain distinct semantics',
    () async {
      var notices = 0;
      var status = 200;
      var body = '{}';
      final offline = http.ClientException('offline');
      useClient(
        MockClient((request) async {
          if (request.url.path == '/offline') throw offline;
          return http.Response(body, status);
        }),
        onError: (_) => notices++,
      );
      for (final code in [404, 500, 502, 503]) {
        status = code;
        body = '<html>upstream failure</html>';
        await expectLater(
          apiTransport.getJson<Map<String, dynamic>>(
            '$host/data',
            notifyOnError: false,
          ),
          throwsA(
            isA<ApiException>().having(
              (e) => e.statusCode,
              'HTTP status',
              code,
            ),
          ),
        );
      }
      status = 200;
      for (final invalid in ['', '<html>', 'null', '[]']) {
        body = invalid;
        await expectLater(
          apiTransport.getJson<Map<String, dynamic>>(
            '$host/data',
            notifyOnError: false,
          ),
          throwsFormatException,
        );
      }
      body = '{"code":403,"message":"denied"}';
      await expectLater(
        apiTransport.getData<Map<String, dynamic>>(
          '$host/data',
          notifyOnError: false,
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.code, 'envelope code', 403)
              .having((e) => e.statusCode, 'HTTP status', isNull),
        ),
      );
      body = '{"code":0}';
      await expectLater(
        apiTransport.getData<Map<String, dynamic>>(
          '$host/data',
          notifyOnError: false,
        ),
        throwsFormatException,
      );
      body = '{"code":0,"data":null}';
      expect(
        await apiTransport.getData<Map<String, dynamic>?>('$host/data'),
        isNull,
      );
      await expectLater(
        apiTransport.getJson<Object>('$host/offline', notifyOnError: false),
        throwsA(same(offline)),
      );
      expect(notices, 0);
      await expectLater(
        apiTransport.getJson<Object>('$host/offline'),
        throwsA(same(offline)),
      );
      expect(notices, 1);
    },
  );

  test(
    'email recovery omits stale credentials and preserves rejection reasons',
    () async {
      await apiTransport.session.login(
        TokenResponse('stale-access', expiresAt: DateTime.utc(2000)),
        const AppUser(id: 1, name: 'old', qq: '12345', sign: '', level: 1),
      );
      final paths = <String>[];
      useClient(
        MockClient((request) async {
          paths.add(request.url.path);
          expect(request.headers.containsKey('token'), isFalse);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['email'], 'new@example.com');
          if (request.url.path == '/user/email/code') {
            expect(body['purpose'], 'reset_password');
            return http.Response(
              jsonEncode({'code': 200, 'msg': '若该邮箱可用于本次操作，验证码已发送'}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          expect(body['code'], '042815');
          expect(body['new_password'], ' new-password ');
          return http.Response(
            jsonEncode({'code': 400, 'msg': '验证码已过期'}),
            400,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final service = LoginService(apiTransport);
      expect(
        (await service.sendEmailCode(
          email: ' new@example.com ',
          purpose: 'reset_password',
        )).success,
        isTrue,
      );
      expect(
        await service.resetPassword(
          email: ' new@example.com ',
          code: '042815',
          password: ' new-password ',
        ),
        (success: false, message: '验证码已过期'),
      );
      expect(paths, ['/user/email/code', '/user/password/reset']);
      expect(apiTransport.session.token, 'stale-access');
    },
  );

  test('credential requests refuse redirects', () async {
    await apiTransport.session.login(
      const TokenResponse('private'),
      const AppUser(id: 7, name: 'test', qq: '', sign: '', level: 0),
    );
    useClient(
      MockClient((request) async {
        expect(request.headers['token'], 'private');
        expect(request.followRedirects, isFalse);
        return http.Response(
          '',
          302,
          headers: {'location': 'https://outside.test'},
        );
      }),
    );
    await expectLater(
      apiTransport.getJson<Object>('$host/redirect'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 302)),
    );
  });

  for (final readingBody in [false, true]) {
    test(
      'request cancellation is silent (reading body: $readingBody)',
      () async {
        var notices = 0;
        final started = Completer<void>();
        final abort = Completer<void>();
        useClient(
          _StreamingClient((request) async {
            final trigger = (request as http.AbortableRequest).abortTrigger!;
            started.complete();
            if (!readingBody) {
              await trigger;
              throw http.RequestAbortedException(request.url);
            }
            final body = StreamController<List<int>>();
            trigger.then((_) {
              body.addError(http.RequestAbortedException(request.url));
              unawaited(body.close());
            });
            return http.StreamedResponse(body.stream, 200);
          }),
          onError: (_) => notices++,
        );
        final result = apiTransport.getJson<Object>(
          '$host/cancelled',
          abortTrigger: abort.future,
        );
        final assertion = expectLater(
          result,
          throwsA(isA<http.RequestAbortedException>()),
        );
        await started.future;
        abort.complete();
        await assertion;
        expect(notices, 0);
      },
    );
  }

  test(
    'Bangumi keeps its own credentials and preserves 404/204 semantics',
    () async {
      final api = BangumiApi(
        client: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer bgm-token');
          expect(request.headers['token'], isNull);
          expect(
            request.headers['user-agent'],
            contains('AniBakaBaka/AniBaka/'),
          );
          if (request.url.path == '/v0/me') {
            return http.Response('{"username":"bgm","nickname":"name"}', 200);
          }
          if (request.method == 'GET') {
            return http.Response('{"title":"missing"}', 404);
          }
          return http.Response('', 204);
        }),
      );
      addTearDown(api.close);
      expect((await api.getMe('bgm-token')).username, 'bgm');
      expect(await api.getCollection('bgm-token', 1), isNull);
      await api.putCollection(
        'bgm-token',
        const AnimeCollection(bgmId: 1, status: 3),
      );
    },
  );

  test(
    'switching site accounts during Bangumi verification discards the binding',
    () async {
      useClient(
        MockClient(
          (request) async => http.Response(
            request.url.path.endsWith('/start')
                ? '{"code":0,"data":{"authorization_url":"https://bgm.tv/oauth","state":"one","expires_in":600}}'
                : '{"code":0,"data":{"status":"complete","access_token":"first","expires_in":60}}',
            200,
          ),
        ),
      );
      final me = Completer<http.Response>(), started = Completer<void>();
      final api = BangumiApi(
        client: MockClient((_) {
          started.complete();
          return me.future;
        }),
      );
      addTearDown(api.close);
      final session = BangumiSession(apiTransport.session, api);
      final result = session.loginWithOAuth(
        (_) async {},
        cancellation: Completer<void>(),
      );
      await started.future;
      await apiTransport.session.login(
        const TokenResponse('other'),
        const AppUser(id: 2, name: 'other', qq: '', sign: '', level: 0),
      );
      me.complete(
        http.Response('{"username":"first","nickname":"First"}', 200),
      );
      await expectLater(result, throwsA(isA<BangumiSyncException>()));
      expect(session.isConnected, isFalse);
      expect(session.generation, 0);
    },
  );

  test('OAuth stops on completion, cancellation and deadline', () async {
    var requests = 0;
    useClient(
      MockClient((_) async {
        requests++;
        return http.Response(
          '{"code":0,"data":{"status":"complete","access_token":"bgm"}}',
          200,
        );
      }),
    );
    const broker = BangumiOAuthBroker();
    expect(
      (await broker.waitForCompletion(
        'state',
        timeout: const Duration(minutes: 10),
      )).token,
      'bgm',
    );
    expect(requests, 1);

    for (final timeout in [false, true]) {
      final started = Completer<void>();
      useClient(
        _StreamingClient((request) async {
          started.complete();
          await (request as http.AbortableRequest).abortTrigger;
          throw http.RequestAbortedException(request.url);
        }),
      );
      final abort = Completer<void>();
      final result = broker.waitForCompletion(
        'state',
        abortTrigger: abort.future,
        timeout: timeout
            ? const Duration(milliseconds: 10)
            : const Duration(minutes: 10),
      );
      final assertion = expectLater(
        result,
        throwsA(
          timeout
              ? isA<TimeoutException>()
              : isA<http.RequestAbortedException>(),
        ),
      );
      await started.future;
      if (!timeout) abort.complete();
      await assertion;
    }
  });

  test('备用社区线路返回网页时从主站读取公开详情，账号写入只发一次', () async {
    await Instances.sp.setString('host', ApiConfig.alternateHost);
    await apiTransport.session.login(
      const TokenResponse('private'),
      const AppUser(id: 7, name: 'test', qq: '', sign: '', level: 0),
    );
    final requests = <http.Request>[];
    useClient(
      MockClient((r) async {
        requests.add(r);
        if (r.method == 'POST') throw http.ClientException('reset', r.url);
        if (r.url.host == ApiConfig.alternateHost) {
          return http.Response('<!DOCTYPE html>', 200);
        }
        return http.Response('{"code":0,"data":{"id":9881}}', 200);
      }),
    );
    expect((await AniBakaApi.getAnimeDetail(9881))?['id'], 9881);
    expect(requests.map((r) => r.url.host), [
      ApiConfig.alternateHost,
      ApiConfig.defaultHost,
    ]);
    expect(requests.last.headers['token'], isNull);
    expect(ApiConfig.server.value, ApiConfig.alternateHost);
    await expectLater(
      apiTransport.postData<Map>('$host/api/v1/play-history', {'id': 1}),
      throwsA(isA<http.ClientException>()),
    );
    expect(requests.length, 3);
    expect(requests.last.headers['token'], 'private');
  });
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request);
}
