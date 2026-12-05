import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:baka/storage/local_storage_provider.dart';
import 'package:baka/storage/storage_config.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/storage/webdav_storage_provider.dart';
import 'package:dio/dio.dart';
import 'package:hive/hive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'WebDAV listing returns playable paths across namespace prefixes',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requestCompleter = Completer<HttpRequest>();
      server.listen(requestCompleter.complete);
      final base = 'http://${server.address.host}:${server.port}/dav';
      final provider = WebDavStorageProvider(
        StorageConfig(
          name: 'NAS',
          type: StorageProviderType.webdav,
          path: '$base/',
          username: 'user',
          password: 'pass',
          rootPath: 'anime',
        ),
      );

      try {
        final resultFuture = provider.listDirectory(provider.rootPath);
        final request = await requestCompleter.future;
        expect(request.method, 'PROPFIND');
        expect(request.uri.path, '/dav/anime/');
        expect(request.headers.value('depth'), '1');
        await request.drain<void>();

        request.response
          ..statusCode = 207
          ..headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          )
          ..write('''<?xml version="1.0"?>
<x:multistatus xmlns:x="DAV:" xmlns:ext="urn:example">
  <x:response>
    <x:href>/dav/anime/</x:href>
    <x:propstat><x:prop><x:resourcetype><x:collection/></x:resourcetype></x:prop></x:propstat>
  </x:response>
  <x:response>
    <x:href>/dav/anime/Season%201/</x:href>
    <x:propstat><x:prop>
      <x:displayname>Season 1</x:displayname>
      <x:resourcetype><x:collection/></x:resourcetype>
    </x:prop></x:propstat>
  </x:response>
  <x:response>
    <x:href>/dav/anime/Episode%20%2301%3F%2525.mkv</x:href>
    <x:propstat><x:prop>
      <x:displayname>Episode &am''');
        await request.response.flush();
        request.response.write('''p; <![CDATA[01]]>.mkv</x:displayname>
      <ext:displayname>wrong namespace</ext:displayname>
      <ext:extra><x:displayname>wrong parent</x:displayname></ext:extra>
      <x:getcontentlength>2048</x:getcontentlength>
      <x:getlastmodified>Wed, 15 Nov 1995 04:58:08 GMT</x:getlastmodified>
      <x:resourcetype><ext:collection/></x:resourcetype>
    </x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat>
    <x:propstat><x:prop><x:displayname>wrong</x:displayname></x:prop><x:status>HTTP/1.1 404 Not Found</x:status></x:propstat>
    <x:propstat><x:status>HTTP/1.1 200 OK</x:status><x:prop><x:getcontentlength>3072</x:getcontentlength></x:prop></x:propstat>
  </x:response>
  <x:response><x:href>/dav/anime/poster.jpg</x:href><x:propstat><x:prop><x:resourcetype/></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
</x:multistatus>''');
        await request.response.close();

        final directory = await resultFuture;
        expect(directory.hasOtherFiles, isTrue);
        final items = directory.items;
        expect(items, hasLength(2));
        expect(items.first.name, 'Season 1');
        expect(items.first.path, '$base/anime/Season%201/');
        expect(items.first.isDirectory, isTrue);
        expect(items.last.name, 'Episode & 01.mkv');
        expect(items.last.isDirectory, isFalse);
        expect(items.last.size, 3072);
        expect(items.last.modified, DateTime.utc(1995, 11, 15, 4, 58, 8));
        expect(
          items.last.path,
          'http://${server.address.host}:${server.port}/dav/anime/Episode%20%2301%3F%2525.mkv',
        );
        expect(provider.httpHeaders, contains('Authorization'));
      } finally {
        provider.dispose();
        await server.close(force: true);
      }
    },
  );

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

  test(
    'local listing distinguishes missing, empty and filtered directories',
    () async {
      final root = await Directory.systemTemp.createTemp('media-library-');
      addTearDown(() => root.delete(recursive: true));
      final provider = LocalStorageProvider(
        rootPath: root.path,
        displayName: 'Local',
      );
      final empty = await provider.listDirectory(root.path);
      expect(empty.items, isEmpty);
      expect(empty.hasOtherFiles, isFalse);
      await File('${root.path}/cover.jpg').create();
      final filtered = await provider.listDirectory(root.path);
      expect(filtered.items, isEmpty);
      expect(filtered.hasOtherFiles, isTrue);
      await File('${root.path}/b.MKV').writeAsBytes([1, 2]);
      await Directory('${root.path}/Season').create();
      await File('${root.path}/A.mp4').create();
      final items = (await provider.listDirectory(root.path)).items;
      expect(items.map((item) => item.name), ['Season', 'A.mp4', 'b.MKV']);
      expect(items.last.size, 2);
      await expectLater(
        provider.listDirectory('${root.path}/missing'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('local reads stop when replaced or disposed', () async {
    final root = await Directory.systemTemp.createTemp('media-scan-');
    addTearDown(() => root.delete(recursive: true));
    final child = await Directory('${root.path}/child').create();
    final provider = LocalStorageProvider(
      rootPath: root.path,
      displayName: 'Local',
    );
    final abandoned = expectLater(
      provider.listDirectory(root.path),
      throwsStateError,
    );
    expect((await provider.listDirectory(child.path)).items, isEmpty);
    await abandoned;
    final leaving = expectLater(
      provider.listDirectory(child.path),
      throwsStateError,
    );
    provider.dispose();
    await leaving;
  });

  for (final dispose in [false, true]) {
    test(
      '${dispose ? 'disposing' : 'replacing'} a WebDAV listing closes its unfinished response body',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final provider = WebDavStorageProvider(
          StorageConfig(
            name: 'NAS',
            type: StorageProviderType.webdav,
            path: 'http://127.0.0.1:${server.port}',
          ),
        );
        final started = Completer<void>();
        final disconnected = Completer<void>();
        server.listen((request) async {
          await request.drain<void>();
          if (request.uri.path == '/slow/') {
            final socket = await request.response.detachSocket(
              writeHeaders: false,
            );
            socket.listen(
              (_) {},
              onDone: () {
                socket.destroy();
                disconnected.complete();
              },
            );
            socket.write(
              'HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml\r\n'
              'Connection: close\r\n\r\n<multistatus xmlns="DAV:">',
            );
            await socket.flush();
            started.complete();
          } else {
            request.response
              ..statusCode = 207
              ..write(
                '<multistatus xmlns="DAV:"><response><href>/</href>'
                '<propstat><prop><resourcetype><collection/></resourcetype></prop>'
                '<status>HTTP/1.1 200 OK</status></propstat></response></multistatus>',
              );
            await request.response.close();
          }
        });
        try {
          final cancelled = expectLater(
            provider.listDirectory('${provider.rootPath}slow/'),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.cancel,
              ),
            ),
          );
          await started.future;
          if (dispose) {
            provider.dispose();
          } else {
            expect(
              (await provider.listDirectory(provider.rootPath)).items,
              isEmpty,
            );
          }
          await cancelled;
          await disconnected.future;
        } finally {
          provider.dispose();
          await server.close(force: true);
        }
      },
    );
  }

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
