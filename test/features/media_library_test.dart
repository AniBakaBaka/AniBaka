import 'dart:async';

import 'package:baka/api/api_config.dart';
import 'package:baka/instance.dart';
import 'package:baka/pages/media_library/storage_browser_page.dart';
import 'package:baka/storage/storage_provider.dart';
import 'package:baka/widgets/settings/settings_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestStorage extends StorageProvider {
  final child = Completer<StorageDirectory>();
  final requests = <String>[];
  @override
  String get displayName => '媒体';
  @override
  String get rootPath => '/';

  @override
  Future<StorageDirectory> listDirectory(String path) async {
    requests.add(path);
    if (path == '/season') return child.future;
    return StorageDirectory([
      StorageItem(name: '第一季', path: '/season', isDirectory: true),
    ], hasOtherFiles: false);
  }
}

void main() {
  testWidgets('back ignores a late child listing and refresh reads once', (
    tester,
  ) async {
    final provider = _TestStorage();
    await tester.pumpWidget(
      MaterialApp(home: StorageBrowserPage(provider: provider)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('第一季'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('媒体'), findsOneWidget);
    provider.child.completeError(StateError('late response'));
    await tester.pump();
    expect(find.text('重试'), findsNothing);
    expect(find.text('第一季'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(provider.requests, ['/', '/season', '/', '/']);
  });

  testWidgets('mounted host controls follow the same persisted API host', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Column(children: [ApiHostTile(), ApiHostTile()])),
      ),
    );
    expect(find.text(ApiConfig.defaultHost), findsNWidgets(2));
    await tester.tap(find.text('APP 线路').first);
    await tester.pumpAndSettle();
    final host = Instances.sp.getString('host');
    expect(host, 'doro.bakaup.com');
    expect(ApiConfig.host, 'https://$host');
    expect(find.text(host!), findsNWidgets(2));
  });
}
