import 'dart:async';
import 'dart:io';

import 'package:baka/core/app_logger.dart';
import 'package:baka/services/log_share_server.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'closing a pending log export prevents the server from starting',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'baka-log-share-',
      );
      addTearDown(() => directory.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requested = Completer<void>();
      final tempPath = Completer<String>();
      messenger.setMockMethodCallHandler(channel, (_) async {
        requested.complete();
        return tempPath.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final server = LogShareServer();
      final ready = server.ready;
      expect(server.ready, same(ready));
      await requested.future;
      await server.close();
      tempPath.complete(directory.path);
      expect(await ready, isNull);
      await server.close();
    },
  );

  test('log lines redact credentials in query, JSON and header forms', () {
    final lines = <String>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => lines.add(message ?? '');
    addTearDown(() => debugPrint = previous);

    Log.w(
      'Api',
      'GET /collection?token=abc123&page=2',
      StateError('{"refresh_token":"r-1","pwd":"p@ss"}'),
    );
    Log.i('Http', 'Authorization: Bearer eyJ.hdr.sig');

    final text = lines.join('\n');
    for (final secret in ['abc123', 'r-1', 'p@ss', 'eyJ.hdr.sig']) {
      expect(text, isNot(contains(secret)));
    }
    expect(text, contains('page=2'));
    expect(text, contains('W/Api: GET /collection'));
  });
}
