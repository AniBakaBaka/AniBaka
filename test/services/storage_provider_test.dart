import 'dart:convert';
import 'dart:io';

import 'package:baka/storage/storage_config.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/storage/webdav_storage_provider.dart';
import 'package:dio/dio.dart';
import 'package:hive/hive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'WebDAV probes and browses the same escaped directory and reports failures',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final provider = WebDavStorageProvider(
        StorageConfig(
          name: 'NAS',
          type: StorageProviderType.webdav,
          path: 'http://${server.address.host}:${server.port}/My%20NAS/',
          rootPath: 'TV%20#1',
        ),
      );
      addTearDown(() async {
        provider.dispose();
        await server.close(force: true);
      });
      var status = 207;
      const root = '/My%20NAS/TV%20%231/';
      const child = '${root}Season%20%26%201/';
      String collection(String href) =>
          '<response><href>$href</href><propstat><prop>'
          '<resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>';
      var xml =
          '<multistatus xmlns="DAV:">${collection(root)}${collection(child)}</multistatus>';
      final requests = <(String, String?)>[];
      server.listen((request) async {
        requests.add((request.uri.path, request.headers.value('Depth')));
        await request.drain<void>();
        request.response
          ..statusCode = status
          ..write(xml);
        await request.response.close();
      });
      await provider.testConnection();
      final entry = (await provider.listDirectory(
        provider.rootPath,
      )).items.single;
      xml = '<multistatus xmlns="DAV:">${collection(child)}</multistatus>';
      expect((await provider.listDirectory(entry.path)).items, isEmpty);
      expect(requests, [(root, '0'), (root, '1'), (child, '1')]);

      status = 401;
      await expectLater(
        provider.listDirectory(provider.rootPath),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'status',
            401,
          ),
        ),
      );
      status = 207;
      xml = '<html/>';
      await expectLater(provider.testConnection(), throwsFormatException);
      xml =
          '<multistatus xmlns="DAV:"><response><href>$root</href><status>HTTP/1.1 403 Forbidden</status></response></multistatus>';
      await expectLater(
        provider.listDirectory(provider.rootPath),
        throwsFormatException,
      );
    },
  );

  for (final encoded in [false, true]) {
    test(
      'legacy storage sources migrate in order and accept concurrent writes (JSON: $encoded)',
      () async {
        final root = await Directory.systemTemp.createTemp('storage-config-');
        Hive.init(root.path);
        addTearDown(() async {
          await Hive.close();
          await root.delete(recursive: true);
        });
        final box = await Hive.openBox('storage_configs');
        const rows = [
          {
            'id': 'webdav_1',
            'type': 1,
            'name': 'NAS',
            'path': 'https://nas/dav',
            'password': 'pw',
          },
          {'id': 'local_2', 'type': 0, 'name': 'Local', 'path': '/media'},
        ];
        await box.put('configs', encoded ? jsonEncode(rows) : rows);
        await box.put(
          0,
          rows.first,
        ); // A previous migration stopped before cleanup.
        await Future.wait([openStorageConfigs(), openStorageConfigs()]);
        expect(box.keys, [0, 1]);
        final nas = StorageConfig.fromJson(box.get(0) as Map);
        expect(nas.password, 'pw');
        expect(nas.rootPath, '/');
        await Future.wait([
          box.delete(0),
          box.add(rows.first),
          box.put(1, {...rows.last, 'name': 'New'}),
        ]);
        await box.close();
        final reopened = await openStorageConfigs();
        expect(reopened.values.map((row) => row['name']), ['New', 'NAS']);
      },
    );
  }
}
