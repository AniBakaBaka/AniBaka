import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'package:baka/instance.dart';

import 'animejanai_runtime.dart';
import 'animejanai_types.dart';

export 'animejanai_types.dart';

/// Application-wide AnimeJaNai preferences and runtime setup.
class AnimeJaNaiService extends ChangeNotifier {
  AnimeJaNaiService({AnimeJaNaiInstaller? installer})
    : installer = installer ?? AnimeJaNaiInstaller();
  static final instance = AnimeJaNaiService();
  final AnimeJaNaiInstaller installer;
  bool enabled = false;
  bool _closed = false;
  AnimeJaNaiBackend backend = AnimeJaNaiBackend.auto;
  AnimeJaNaiProfile profile = AnimeJaNaiProfile.balanced;
  AnimeJaNaiLook look = AnimeJaNaiLook.original;
  bool interpolation = false;
  AnimeJaNaiFrameMultiplier frameMultiplier = AnimeJaNaiFrameMultiplier.x2;
  AnimeJaNaiInterpolationMode interpolationMode =
      AnimeJaNaiInterpolationMode.full;
  int get slot => interpolation
      ? frameMultiplier.slot(profile, interpolationMode)
      : profile.slot;
  AnimeJaNaiPicture picture = AnimeJaNaiPicture();
  AnimeJaNaiRuntime? runtime;
  int? _computeCapability;
  String? error;
  int revision = 0;
  int _setupGeneration = 0;
  bool get busy => _setup != null || installer.busy;
  String get status => busy
      ? installer.status
      : error ?? (runtime == null ? '未安装' : '${runtime!.backend.label} 环境已就绪');
  Future<bool>? _setup;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> initialize() async {
    if (!Platform.isWindows) return;
    installer.addListener(_notify);
    enabled =
        (Instances.sp.getBool('animejanai_enabled') ?? false) &&
        (Instances.sp.getBool('animejanai_playback') ?? true);
    await Instances.sp.setBool('animejanai_enabled', enabled);
    await Instances.sp.remove('animejanai_playback');
    T readEnum<T extends Enum>(String key, List<T> values, T fallback) =>
        values.asNameMap()[Instances.sp.getString('animejanai_$key')] ??
        fallback;
    backend = readEnum('backend', AnimeJaNaiBackend.values, .auto);
    profile = readEnum('profile', AnimeJaNaiProfile.values, .balanced);
    look = readEnum('look', AnimeJaNaiLook.values, .original);
    interpolation = Instances.sp.getBool('animejanai_interpolation') ?? false;
    frameMultiplier = readEnum(
      'frame_multiplier',
      AnimeJaNaiFrameMultiplier.values,
      .x2,
    );
    interpolationMode = readEnum(
      'interpolation_mode',
      AnimeJaNaiInterpolationMode.values,
      .full,
    );
    picture = AnimeJaNaiPicture.fromStorage(
      Instances.sp.getString('animejanai_picture'),
    );
    if (enabled) await _prepare(allowInstall: false);
  }

  Future<bool> _withSetup(Future<void> Function(void Function()) prepare) {
    final generation = _setupGeneration;
    void check() {
      if (_closed || generation != _setupGeneration) {
        throw const AnimeJaNaiInstallCancelled();
      }
    }

    error = null;
    final result = _setup = Future.microtask(() async {
      try {
        check();
        await prepare(check);
        check();
        return true;
      } catch (e) {
        error = '$e';
        return false;
      } finally {
        _setup = null;
        _notify();
      }
    });
    _notify();
    return result;
  }

  Future<bool> _prepare({
    required bool allowInstall,
    bool changeBackend = false,
  }) => _withSetup((check) async {
    var ready = runtime;
    if (ready == null || changeBackend) {
      if (backend != AnimeJaNaiBackend.directML) {
        _computeCapability ??= await Isolate.run(
          probeAnimeJaNaiComputeCapability,
        );
      }
      final directory = await Instances.desktopDataDirectory(
        'tools/animejanai',
      );
      check();
      ready = await installer.ensure(
        directory,
        backend.resolve(_computeCapability),
        sm: _computeCapability,
        allowInstall: allowInstall,
      );
    }
    check();
    await installer.ensureLook(ready, look, allowInstall: allowInstall);
    if (interpolation) {
      check();
      await installer.ensureInterpolation(
        ready,
        allowInstall: allowInstall,
        mode: interpolationMode,
      );
    }
    check();
    runtime = ready;
  });

  Future<void> setEnabled(bool value) async {
    if (_closed || !Platform.isWindows || busy) return;
    if (value && !await _prepare(allowInstall: true)) return;
    enabled = value;
    error = null;
    await Instances.sp.setBool('animejanai_enabled', value);
    revision++;
    _notify();
  }

  Future<void> setBackend(AnimeJaNaiBackend value) async {
    if (busy || value == backend) return;
    final previous = backend;
    backend = value;
    if (enabled && !await _prepare(allowInstall: true, changeBackend: true)) {
      backend = previous;
      _notify();
      return;
    }
    if (!enabled) runtime = null;
    await _saveEnum('backend', value);
  }

  Future<void> _saveEnum(String key, Enum value) async {
    await Instances.sp.setString('animejanai_$key', value.name);
    revision++;
    _notify();
  }

  Future<void> setProfile(AnimeJaNaiProfile value) async {
    if (busy || value == profile) return;
    profile = value;
    await _saveEnum('profile', value);
  }

  Future<void> setLook(AnimeJaNaiLook value) async {
    if (busy || value == look) return;
    if (enabled &&
        runtime != null &&
        !await _withSetup((_) => installer.ensureLook(runtime!, value))) {
      return;
    }
    look = value;
    error = null;
    await _saveEnum('look', value);
  }

  Future<bool> _prepareInterpolation(AnimeJaNaiInterpolationMode mode) =>
      _withSetup((_) => installer.ensureInterpolation(runtime!, mode: mode));

  Future<void> setInterpolation(bool value) async {
    if (busy || value == interpolation) return;
    if (value &&
        enabled &&
        runtime != null &&
        !await _prepareInterpolation(interpolationMode)) {
      return;
    }
    interpolation = value;
    error = null;
    await Instances.sp.setBool('animejanai_interpolation', value);
    revision++;
    _notify();
  }

  Future<void> setFrameMultiplier(AnimeJaNaiFrameMultiplier value) async {
    if (busy || value == frameMultiplier) return;
    frameMultiplier = value;
    await _saveEnum('frame_multiplier', value);
  }

  Future<void> setInterpolationMode(AnimeJaNaiInterpolationMode value) async {
    if (busy || value == interpolationMode) return;
    if (enabled &&
        interpolation &&
        runtime != null &&
        !await _prepareInterpolation(value)) {
      return;
    }
    interpolationMode = value;
    error = null;
    await _saveEnum('interpolation_mode', value);
  }

  Future<void> adjustPicture(AnimeJaNaiAdjustment key, double value) async {
    if (picture[key] == value) return;
    picture[key] = value;
    await _savePicture();
  }

  Future<void> resetPicture() async {
    if (AnimeJaNaiAdjustment.values.every((key) => picture[key] == 0)) return;
    picture = AnimeJaNaiPicture();
    await _savePicture();
  }

  Future<void> _savePicture() {
    revision++;
    _notify();
    return Instances.sp.setString('animejanai_picture', picture.toStorage());
  }

  Future<void> close() async {
    _closed = true;
    installer.removeListener(_notify);
    cancelSetup();
    await _setup;
    installer.dispose();
  }

  void cancelSetup() {
    _setupGeneration++;
    installer.cancel();
  }
}
