import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/engine/enhancement/animejanai_service.dart';
import 'package:baka/playback/engine/enhancement/animejanai_runtime.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Download implements HttpClientAdapter {
  _Download(this.bytes);
  List<int> bytes;
  int requests = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentLengthHeader: ['${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AnimeJaNaiRuntime runtime;
  late AnimeJaNaiInstaller installer;
  const full = 'rife_v4.14.onnx', lite = 'rife_v4.14_lite.onnx';
  late _Download download;
  const bytes = [1, 2, 3, 4, 5];
  const liteBytes = [6, 7, 8];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('baka-rife-test-');
    runtime = AnimeJaNaiRuntime(
      await Directory('${root.path}/runtime').create(),
      AnimeJaNaiBackend.tensorRT,
    );
    final archive = Archive();
    AnimeJaNaiPackage model(String name, List<int> content) {
      archive.addFile(ArchiveFile.bytes('animejanai/rife/$name', content));
      return AnimeJaNaiPackage(
        name,
        '',
        content.length,
        sha256.convert(content).toString(),
      );
    }

    final models = {
      AnimeJaNaiInterpolationMode.full: model(full, bytes),
      AnimeJaNaiInterpolationMode.fast: model(lite, liteBytes),
    };
    final encoded = ZipEncoder().encode(archive);
    download = _Download(encoded);
    installer = AnimeJaNaiInstaller(
      dio: Dio()..httpClientAdapter = download,
      rifeArchive: AnimeJaNaiPackage(
        'fixture',
        'https://fixture.invalid/rife.zip',
        encoded.length,
        sha256.convert(encoded).toString(),
      ),
      rifeModels: models,
    );
  });
  tearDown(() async {
    installer.dispose();
    await root.delete(recursive: true);
  });

  Future<void> install({
    bool allowInstall = true,
    AnimeJaNaiInterpolationMode mode = .full,
  }) => installer.ensureInterpolation(
    runtime,
    allowInstall: allowInstall,
    mode: mode,
  );

  test(
    'verified RIFE component is shared across backends and checked offline',
    () async {
      await install();
      final dml = AnimeJaNaiRuntime(
        Directory('${root.path}/dml'),
        AnimeJaNaiBackend.directML,
      );
      expect(dml.rifeModels, runtime.rifeModels);
      await installer.ensureInterpolation(
        dml,
        allowInstall: false,
        mode: .fast,
      );
      expect(download.requests, 1);
      await File('${runtime.rifeModels}/$full').writeAsBytes([5, 4, 3, 2, 1]);
      await expectLater(install(allowInstall: false), throwsStateError);
      expect(download.requests, 1);
      expect(installer.busy, isFalse);
    },
  );

  test(
    'adding a model preserves the existing mode and compiled engines',
    () async {
      final target = await Directory(runtime.rifeModels).create();
      await File('${target.path}/$full').writeAsBytes(bytes);
      final cached = await File(
        '${target.path}/keep.engine',
      ).writeAsString('keep');
      await install(mode: .fast);
      expect(await cached.readAsString(), 'keep');
      expect(await File('${target.path}/$full').readAsBytes(), bytes);
      expect(await File('${target.path}/$lite').readAsBytes(), liteBytes);
    },
  );

  test(
    'archive integrity failure preserves existing models and engine cache',
    () async {
      final target = await Directory(runtime.rifeModels).create();
      final cached = await File(
        '${target.path}/cached.engine',
      ).writeAsString('keep');
      download.bytes = List.filled(download.bytes.length, 0);
      await expectLater(install(), throwsStateError);
      expect(await cached.readAsString(), 'keep');
      expect(await File('${target.path}/$full').exists(), isFalse);
      expect(await root.list().any((f) => f.path.contains('.rife-')), isFalse);
      expect(installer.busy, isFalse);
    },
  );

  test(
    'an oversized response fails integrity checks and leaves the installer reusable',
    () async {
      final original = download.bytes;
      download.bytes = [...original, 0];
      await expectLater(install(), throwsStateError);
      expect(await Directory(runtime.rifeModels).exists(), isFalse);
      download.bytes = original;
      await install();
      expect(download.requests, 2);
    },
  );

  test('cancelling an offline cache check does not start a download', () async {
    await install();
    final pending = install(allowInstall: false);
    installer.cancel();
    await expectLater(pending, throwsA(isA<AnimeJaNaiInstallCancelled>()));
    await install(allowInstall: false);
    expect(download.requests, 1);
  });

  test('cancelling download leaves no ready model and allows retry', () async {
    void cancel() {
      if ((installer.progress ?? 0) > 0) installer.cancel();
    }

    installer.addListener(cancel);
    await expectLater(install(), throwsA(isA<AnimeJaNaiInstallCancelled>()));
    installer.removeListener(cancel);
    expect(await Directory(runtime.rifeModels).exists(), isFalse);
    expect(installer.busy, isFalse);
    await install();
    expect(await File('${runtime.rifeModels}/$full').readAsBytes(), bytes);
  });

  test('RIFE extraction rejects traversal, foreign directories and links', () {
    void validate(String path) => validateAnimeJaNaiArchiveListing(
      'Path = $path\n',
      directory: 'animejanai/rife',
    );
    validate(r'animejanai\rife\rife_v4.14.onnx');
    for (final path in [
      '../outside',
      'animejanai/rife/../../outside',
      'C:/outside',
      'animejanai/inference/aji.dll',
    ]) {
      expect(() => validate(path), throwsFormatException);
    }
    expect(
      () => validateAnimeJaNaiArchiveListing(
        'Path = animejanai/rife/model\nSymbolic Link = outside',
        directory: 'animejanai/rife',
      ),
      throwsFormatException,
    );
  });

  test(
    'RIFE preferences persist while disabled and invalid multiplier defaults to 2x',
    () async {
      SharedPreferences.setMockInitialValues({
        'animejanai_frame_multiplier': 'unknown',
      });
      Instances.sp = await SharedPreferences.getInstance();
      final service = AnimeJaNaiService();
      await service.initialize();
      expect(service.interpolation, isFalse);
      expect(service.frameMultiplier, AnimeJaNaiFrameMultiplier.x2);
      await service.setFrameMultiplier(AnimeJaNaiFrameMultiplier.x4);
      await service.setInterpolationMode(AnimeJaNaiInterpolationMode.fast);
      await service.setInterpolation(true);
      await service.close();
      final restored = AnimeJaNaiService();
      await restored.initialize();
      expect(restored.interpolation, isTrue);
      expect(restored.frameMultiplier, AnimeJaNaiFrameMultiplier.x4);
      expect(restored.interpolationMode, AnimeJaNaiInterpolationMode.fast);
      expect(restored.enabled, isFalse);
      await restored.close();
    },
  );
}
