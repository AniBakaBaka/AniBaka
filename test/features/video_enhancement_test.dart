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
  Future<void> renderFrame() async {}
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

    testWidgets('steady playback performs no timed reads or commands', (
      tester,
    ) async {
      await tester.runAsync(start);
      final reads = player.reads, commands = player.commands.length;
      await tester.pump(const Duration(seconds: 20));
      expect(player.reads, reads);
      expect(player.commands.length, commands);
    });

    test(
      'rapid adjustments coalesce and off restores only owned effects',
      () async {
        await start();
        player.adjustmentGate = Completer<void>();
        player.adjustmentStarted = Completer<void>();
        service.adjustPicture(AnimeJaNaiAdjustment.brightness, 1);
        await player.adjustmentStarted!.future;
        for (var value = 2; value <= 20; value++) {
          service.adjustPicture(
            AnimeJaNaiAdjustment.brightness,
            value.toDouble(),
          );
        }
        player.adjustmentGate!.complete();
        await _until(player, () => player.values['brightness'] == '20.0');
        expect(
          player.commands
              .where((c) => c[0] == 'set' && c[1] == 'brightness')
              .length,
          lessThanOrEqualTo(2),
        );
        await service.setEnabled(false);
        await _until(
          playback,
          () => playback.status.phase == AnimeJaNaiPhase.off,
        );
        expect(player.values['brightness'], '0');
        expect(player.values['vf'], '@user:format,@anibaka_aji:animejanai');
        expect(player.values['video-out-params/w'], '1920');
        await service.setEnabled(true);
        await _until(playback, () => playback.status.active);
        expect(player.values['brightness'], '20.0');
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
      'upscaling alone cannot report requested interpolation as active',
      () async {
        service.interpolation = true;
        player.rifeReady = false;
        await playback.configure();
        playback.opened();
        await _until(playback, () => playback.status.message == '等待 RIFE 补帧生效');
        expect(playback.status.active, isFalse);
        player.rifeReady = true;
        await player.completeBuild();
        await _until(playback, () => playback.status.active);
        expect(playback.status.message, contains('RIFE 2×'));
      },
    );

    test(
      'RIFE model readiness still waits for the configured output dimensions',
      () async {
        service.interpolation = true;
        player.outputReady = false;
        await playback.configure();
        playback.opened();
        await _until(playback, () => playback.status.message == '等待超分画面');
        expect(playback.status.active, isFalse);
        await player.completeBuild();
        await _until(playback, () => playback.status.active);
        expect(playback.status.message, contains('1920×1080 → 3840×2160'));
      },
    );

    test(
      'fast mode is explicit and changes slots without changing multiplier or backend',
      () async {
        service.interpolation = true;
        await start();
        expect(player.slot, 2002);
        await service.setInterpolationMode(AnimeJaNaiInterpolationMode.fast);
        await _until(
          playback,
          () =>
              playback.status.active && playback.status.message.contains('快速'),
        );
        expect(player.slot, 5002);
        expect(playback.status.message, contains('1920×1080 → 1920×1080'));
        expect(service.frameMultiplier, AnimeJaNaiFrameMultiplier.x2);
        expect(service.backend, AnimeJaNaiBackend.tensorRT);
        await service.setInterpolationMode(AnimeJaNaiInterpolationMode.full);
        await _until(
          playback,
          () => playback.status.active && player.slot == 2002,
        );
        expect(
          player.commands.where((c) => c[0] == 'vf' && c[1] == 'add'),
          hasLength(1),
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
        playback.nativeLog('animejanai', 'error', 'fixture inference failed');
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

    test(
      'playing frames drive compilation and a terminal error wins over the build banner',
      () async {
        allowPause = false;
        player.building = true;
        await playback.configure();
        playback.opened();
        await _until(
          playback,
          () => playback.status.phase == AnimeJaNaiPhase.building,
        );
        await player.stats!.writeAsString(
          'Building TensorRT engine\nERROR: build FAILED',
        );
        await _until(playback, () => playback.status.failed);
        expect(player.commands.where((args) => args.contains('poll')), isEmpty);
        expect(player.resumes, 0);
      },
    );

    test(
      'an active filter notices failures without a player property change',
      () async {
        await start();
        await player.stats!.writeAsString('ERROR: model failed');
        await _until(playback, () => playback.status.failed);
        expect(playback.status.details, contains('model failed'));
      },
    );

    test(
      'compilation respects a manual pause and stops its polling afterwards',
      () async {
        player.building = true;
        await playback.configure();
        playback.opened();
        await _until(
          playback,
          () => playback.status.phase == AnimeJaNaiPhase.building,
        );
        playback.userPaused();
        await _until(
          player,
          () =>
              player.commands.where((args) => args.contains('poll')).length >=
              2,
        );
        await player.completeBuild();
        await _until(playback, () => playback.status.active);
        expect(player.playing, isFalse);
        expect(player.resumes, 0);
      },
    );

    test(
      'comparison waits for seek completion and preserves a preexisting pause',
      () async {
        await start();
        await player.pause();
        var captured = 0;
        final images = await playback.captureComparison(
          captureFrame: () async {
            captured++;
            return Uint8List.fromList([captured]);
          },
        );
        expect(captured, 2);
        expect(
          player.commands
              .where((c) => c[0] == 'seek' && c[2] == 'absolute+exact')
              .map((c) => c[1]),
          ['12.5', '12.5', '12.5'],
        );
        expect(player.values['video-out-params/w'], '3840');
        await images.close();
        expect(player.playing, isFalse);
      },
    );

    test('comparison serializes an in-flight custom adjustment', () async {
      await start();
      player.adjustmentGate = Completer<void>();
      player.adjustmentStarted = Completer<void>();
      service.adjustPicture(AnimeJaNaiAdjustment.brightness, 8);
      await player.adjustmentStarted!.future;
      final captured = <String>[];
      final pending = playback.captureComparison(
        captureFrame: () async {
          captured.add(player.values['brightness']!);
          return Uint8List.fromList([1]);
        },
      );
      player.adjustmentGate!.complete();
      final comparison = await pending;
      expect(captured, ['8.0', '0']);
      expect(player.values['brightness'], '8.0');
      await comparison.close();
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
