import 'dart:io';
import 'package:baka/core/app_storage.dart';
import 'package:baka/instance.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LegacyValue {
  const _LegacyValue(this.value);

  final String value;
}

class _LegacyValueAdapter extends TypeAdapter<_LegacyValue> {
  @override
  int get typeId => 37;

  @override
  _LegacyValue read(BinaryReader reader) => _LegacyValue(reader.readString());

  @override
  void write(BinaryWriter writer, _LegacyValue object) {
    writer.writeString(object.value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'desktop migration preserves existing boxes and recreates missing directories',
    () async {
      final docs = await Directory.systemTemp.createTemp('baka-workspace-');
      addTearDown(() => docs.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => docs.path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({});
      Instances.sp = await SharedPreferences.getInstance();
      final hive = await Instances.desktopDataDirectory('hive');
      final existing = await File(
        '${hive.path}/a.hive',
      ).writeAsString('current');
      await File('${docs.path}/a.hive').writeAsString('old');
      await File('${docs.path}/b.hive').writeAsString('history');
      await File('${docs.path}/c.hivec').writeAsString('compacted');
      final blocked = await Directory('${hive.path}/c.hive').create();
      await expectLater(
        Instances.desktopHiveDirectory(['c']),
        throwsA(isA<FileSystemException>()),
      );
      await blocked.delete();
      await File('${docs.path}/d.hive').writeAsString('old');
      await File('${hive.path}/d.hivec').writeAsString('recoverable');
      final migrated = await Instances.desktopHiveDirectory([
        'a',
        'b',
        'c',
        'd',
      ]);
      expect(await existing.readAsString(), 'current');
      expect(await File('${migrated.path}/b.hive').readAsString(), 'history');
      expect(await File('${migrated.path}/c.hive').readAsString(), 'compacted');
      expect(await File('${migrated.path}/d.hive').exists(), isFalse);
      final cache = await Instances.desktopDataDirectory('cache');
      await cache.delete();
      expect(
        await (await Instances.desktopDataDirectory('cache')).exists(),
        isTrue,
      );
    },
  );

  group('recovery', () {
    test(
      'backs up and rebuilds only a box with an unknown legacy type',
      () async {
        final hiveDirectory = await Directory.systemTemp.createTemp(
          'baka-storage-recovery-test-',
        );
        addTearDown(() async {
          await Hive.close();
          if (await hiveDirectory.exists()) {
            await hiveDirectory.delete(recursive: true);
          }
        });
        Hive.init(hiveDirectory.path);
        Hive.registerAdapter<_LegacyValue>(_LegacyValueAdapter());

        final brokenBox = await Hive.openBox<Map>(
          AppStorage.videoProgressBoxName,
        );
        await brokenBox.put('progress', <String, Object>{
          'legacy': const _LegacyValue('unreadable'),
        });
        await Hive.close();
        Hive.resetAdapters();

        await AppStorage.init(hiveDirectory: hiveDirectory);

        final backups = Directory(
          '${hiveDirectory.path}${Platform.pathSeparator}recovery',
        ).listSync().map((entity) => entity.uri.pathSegments.last);
        expect(backups, [startsWith('${AppStorage.videoProgressBoxName}-')]);
        expect(AppStorage.videoProgressBox.isEmpty, isTrue);
        expect(AppStorage.customSourcesBox.isOpen, isTrue);
      },
    );
  });
}
