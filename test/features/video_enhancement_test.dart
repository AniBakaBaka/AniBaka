import 'dart:async';
import 'dart:io';

import 'package:baka/instance.dart';
import 'package:baka/playback/engine/enhancement/animejanai_playback.dart';
import 'package:baka/playback/engine/enhancement/animejanai_runtime.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReadyRifeInstaller extends AnimeJaNaiInstaller {
  @override
  Future<void> ensureInterpolation(
    AnimeJaNaiRuntime runtime, {
    required AnimeJaNaiInterpolationMode mode,
    bool allowInstall = true,
  }) async {}
}

class _Player extends AnimeJaNaiPlayer {
  _Player(this.directory);
  final Directory directory;
  @override
  bool playing = true;
  @override
  final values = <String, String>{
    'vf': '@user:format',
    'hwdec-current': 'nvdec',
    'video-params/pixelformat': 'cuda',
    'video-params/w': '1920',
    'video-params/h': '1080',
    'video-out-params/w': '1920',
    'video-out-params/h': '1080',
    'seeking': 'no',
    'time-pos': '12.5',
    'playback-restart': '0',
    for (final a in AnimeJaNaiAdjustment.values) a.name: '0',
  };
  final commands = <List<String>>[];
  int reads = 0, pauses = 0, resumes = 0;
  bool building = false;
  bool rifeReady = true;
  bool outputReady = true;
  int slot = 1002;
  bool get fast => slot >= 5000;
  int get factor => slot ~/ 1000 - (fast ? 3 : 0);
  String get outWidth => slot == 0 || fast ? '1920' : '3840';
  String get outHeight => slot == 0 || fast ? '1080' : '2160';
  Completer<void>? adjustmentGate;
  Completer<void>? adjustmentStarted;
  Completer<void>? renderStarted;
  Completer<void>? renderGate;
  File? stats;

  Future<void> completeBuild() async {
    building = false;
    await _writeStats();
    values['video-out-params/w'] = outWidth;
    values['video-out-params/h'] = outHeight;
    notifyListeners();
  }

  Future<void> _writeStats() => stats!.writeAsString(
    building
        ? 'Building TensorRT engine'
        : 'Applied Model: fixture.onnx; New Video Resolution: ${outWidth}x$outHeight\n${slot >= 2000 && rifeReady ? 'Applied RIFE v${fast ? 4141 : 414} Interpolation $factor.000x; New Video FPS: ${30 * factor}.000' : ''}',
  );

  @override
  Future<void> command(List<String> args) async {
    commands.add(args);
    if (args[0] == 'vf' && args[1] == 'add') {
      final config = await directory.list().firstWhere(
        (f) =>
            f.path.endsWith('.log.conf') &&
            args[2]
                .replaceAll('\\', '/')
                .contains(f.path.replaceAll('\\', '/')),
      );
      slot = int.parse(RegExp(r':slot=(\d+)').firstMatch(args[2])!.group(1)!);
      stats = File(config.path.substring(0, config.path.length - 5));
      values['vf'] = '@user:format,@anibaka_aji:animejanai';
      await _writeStats();
      if (!building && outputReady) {
        values['video-out-params/w'] = outWidth;
        values['video-out-params/h'] = outHeight;
      }
    } else if (args[0] == 'vf' && args[1] == 'remove') {
      values['vf'] = '@user:format';
    } else if (args[0] == 'vf-command' && args[2] == 'slot') {
      slot = int.parse(args[3]);
      await _writeStats();
      values['video-out-params/w'] = outWidth;
      values['video-out-params/h'] = outHeight;
    } else if (args[0] == 'set') {
      if (args[1] == 'brightness') {
        if (adjustmentStarted?.isCompleted == false) {
          adjustmentStarted!.complete();
        }
        await adjustmentGate?.future;
      }
      values[args[1]] = args[2];
    } else if (args[0] == 'seek') {
      values['playback-restart'] =
          '${int.parse(values['playback-restart']!) + 1}';
    } else if (args[0] == 'vf-command' && args[2] == 'poll') {
      notifyListeners();
      return;
    } else {
      return;
    }
    notifyListeners();
  }

  @override
  Future<String> getProperty(String name) async {
    reads++;
    return values[name] ?? '';
  }

  @override
  Future<void> pause() async {
    playing = false;
    pauses++;
  }

  @override
  Future<void> play() async {
    playing = true;
    resumes++;
  }

  @override
  Future<void> renderFrame() async {
    renderStarted?.complete();
    await renderGate?.future;
  }
}

Future<void> _until(Listenable source, bool Function() ready) async {
  if (ready()) return;
  final completed = Completer<void>();
  void check() {
    if (ready() && !completed.isCompleted) completed.complete();
  }

  source.addListener(check);
  try {
    await completed.future.timeout(const Duration(seconds: 5));
  } finally {
    source.removeListener(check);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory logs;
  setUpAll(() async {
    logs = await Directory.systemTemp.createTemp('baka-enhancement-');
  });
  tearDownAll(() => logs.delete(recursive: true));
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Instances.sp = await SharedPreferences.getInstance();
  });

  group('event-driven playback', () {
    late AnimeJaNaiService service;
    late AnimeJaNaiPlayback playback;
    late _Player player;
    late bool allowPause;
    setUp(() async {
      allowPause = true;
      service = AnimeJaNaiService(installer: _ReadyRifeInstaller())
        ..enabled = true
        ..backend = AnimeJaNaiBackend.tensorRT
        ..runtime = AnimeJaNaiRuntime(logs, AnimeJaNaiBackend.tensorRT);
      player = _Player(logs);
      playback = AnimeJaNaiPlayback(
        service: service,
        canPause: () => allowPause,
        logDirectory: () async => logs,
      )..attach(player);
    });
    tearDown(() async {
      await playback.dispose();
      await service.close();
    });

    Future<void> start() async {
      await playback.configure();
      playback.opened();
      await _until(playback, () => playback.status.active);
    }

    test(
      'RIFE switches factor, bypasses and restores without rebuilding playback',
      () async {
        await start();
        await service.setInterpolation(true);
        await _until(
          playback,
          () => playback.status.message.contains('RIFE 2×'),
        );
        expect(playback.status.message, contains('60.000 fps'));
        await service.setFrameMultiplier(AnimeJaNaiFrameMultiplier.x3);
        await _until(
          playback,
          () => playback.status.message.contains('RIFE 3×'),
        );
        expect(player.slot, 3002);
        await player.pause();
        final comparison = await playback.captureComparison(
          captureFrame: () async => Uint8List.fromList([1]),
        );
        expect(player.slot, 3002);
        await comparison.close();
        expect(player.playing, isFalse);
        await service.setEnabled(false);
        await _until(
          playback,
          () => playback.status.phase == AnimeJaNaiPhase.off,
        );
        expect(player.slot, 0);
        await service.setEnabled(true);
        await _until(playback, () => playback.status.active);
        expect(player.slot, 3002);
        await service.setInterpolation(false);
        await _until(
          playback,
          () => playback.status.active && player.slot == 1002,
        );
        expect(playback.status.message, isNot(contains('RIFE')));
        expect(
          player.commands.where((c) => c[0] == 'vf' && c[1] == 'add'),
          hasLength(1),
        );
        expect(
          player.commands.where((c) => c[0] == 'set' && c[1] == 'hwdec'),
          isEmpty,
        );
      },
    );

    test(
      'an inference error pauses without removing effects or changing backend',
      () async {
        service.backend = AnimeJaNaiBackend.auto;
        service.interpolation = true;
        await start();
        final runtime = service.runtime;
        final count = player.commands.length;
        const error = 'inference shim failed';
        expect(playback.ownsError(error), isTrue);
        playback.nativeLog('vd', 'error', error);
        await _until(playback, () => playback.status.failed);
        expect(player.playing, isFalse);
        expect(service.runtime, same(runtime));
        expect(service.interpolation, isTrue);
        expect(player.slot, 2002);
        expect(player.commands.skip(count), isEmpty);
        expect(player.values['vf'], contains('anibaka_aji'));
        await playback.retry();
        await _until(playback, () => playback.status.active);
        expect(player.playing, isFalse);
        expect(service.runtime, same(runtime));
      },
    );

    test('切换媒体会结束正在等原生渲染的截图', () async {
      await start();
      player.renderStarted = Completer<void>();
      final gate = player.renderGate = Completer<void>();
      final pending = playback.captureComparison(
        captureFrame: () => fail('旧画面不应被截取'),
      );
      final cancelled = expectLater(pending, throwsStateError);
      await player.renderStarted!.future;
      playback.beginMedia();
      await cancelled;
      gate.complete();
    });

    test(
      'a failed original capture restores the enhanced slot and resumes playback',
      () async {
        await start();
        await expectLater(
          playback.captureComparison(
            captureFrame: () async {
              if (player.slot == 0) throw StateError('capture failed');
              return Uint8List.fromList([1]);
            },
          ),
          throwsStateError,
        );
        expect(player.slot, service.slot);
        expect(player.playing, isTrue);
        expect(playback.status.active, isTrue);
      },
    );
  });
}
