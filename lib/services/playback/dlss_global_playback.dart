import 'dart:convert';
import 'dart:io';

import 'package:baka/instance.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'dlss_frame_generation_runtime.dart';
import 'dlss_runtime_installer.dart';
import 'video_enhancement_bridge.dart';

class DlssPlaybackEffects {
  DlssPlaybackEffects({
    this.intensity = .7,
    this.sharpness = .35,
    this.maxHeight = 1080,
    this.superResolution = true,
    this.frameGeneration = true,
    this.neuralRendering = false,
    this.comparison = false,
  });

  double intensity, sharpness;
  int maxHeight;
  bool superResolution, frameGeneration, neuralRendering, comparison;

  factory DlssPlaybackEffects.fromJson(Map<String, dynamic> json) =>
      DlssPlaybackEffects(
        intensity: (json['intensity'] as num?)?.toDouble() ?? .7,
        sharpness: (json['sharpness'] as num?)?.toDouble() ?? .35,
        maxHeight: json['maxHeight'] as int? ?? 1080,
        superResolution: json['superResolution'] as bool? ?? true,
        frameGeneration: json['frameGeneration'] as bool? ?? true,
        neuralRendering: json['neuralRendering'] as bool? ?? false,
        comparison: json['comparison'] as bool? ?? false,
      );

  Map<String, Object> toJson() => {
    'intensity': intensity,
    'sharpness': sharpness,
    'maxHeight': maxHeight,
    'superResolution': superResolution,
    'frameGeneration': frameGeneration,
    'neuralRendering': neuralRendering,
    'comparison': comparison,
  };
}

class DlssGlobalPlayback extends ChangeNotifier {
  static final instance = DlssGlobalPlayback();
  static const _key = 'dlss5_global_playback_enabled';
  static const _effectsKey = 'dlss5_global_playback_effects';
  final _bridge = VideoEnhancementBridge.instance;
  bool enabled = false;
  bool get busy => _cancel != null;
  String? _installStatus;
  String? _activeFrameRuntime;
  String get status =>
      _installStatus ??
      (enabled
          ? (_bridge.dlssStatus.value.isEmpty
                ? '等待视频画面'
                : _bridge.dlssStatus.value)
          : '已关闭');
  String? error;
  CancelToken? _cancel;
  DlssPlaybackEffects effects = DlssPlaybackEffects();

  Future<void> initialize() async {
    if (!Platform.isWindows) return;
    _bridge.dlssStatus.addListener(notifyListeners);
    final saved = Instances.sp.getString(_effectsKey);
    if (saved != null) {
      effects = DlssPlaybackEffects.fromJson(jsonDecode(saved));
    }
    final active =
        (Instances.sp.getBool(_key) ?? false) &&
        (Instances.sp.getBool('dlss5_playback_enabled') ?? true);
    await Instances.sp.setBool(_key, active);
    await Instances.sp.remove('dlss5_playback_enabled');
    if (active) await setEnabled(true, allowInstall: false);
  }

  Future<void> setEnabled(bool value, {bool allowInstall = true}) =>
      _apply(enabledSetting: value, allowInstall: allowInstall);

  Future<void> saveEffects() => _apply();

  Future<void> _apply({bool? enabledSetting, bool allowInstall = true}) async {
    if (busy || (!Platform.isWindows && enabledSetting != null)) return;
    final cancel = _cancel = CancelToken();
    error = null;
    notifyListeners();
    try {
      final active = enabledSetting ?? enabled;
      if (active || enabledSetting != null) {
        final config = active
            ? await _configuration(cancel, allowInstall)
            : {'enabled': false};
        if (cancel.isCancelled) throw cancel.cancelError!;
        await VideoEnhancementBridge.channel.invokeMethod<void>(
          'Dlss.Configure',
          config,
        );
        _activeFrameRuntime = active && effects.frameGeneration
            ? config['fgRuntime'] as String
            : null;
      }
      if (enabledSetting != null) {
        enabled = enabledSetting;
        await Instances.sp.setBool(_key, enabledSetting);
      } else {
        await Instances.sp.setString(_effectsKey, jsonEncode(effects.toJson()));
      }
    } catch (e) {
      if (e is! DioException || !CancelToken.isCancel(e)) error = '$e';
    } finally {
      _cancel = null;
      _installStatus = null;
      notifyListeners();
    }
  }

  Future<Map<String, Object>> _configuration(
    CancelToken cancel,
    bool allowInstall,
  ) async {
    void progress(String value) {
      _installStatus = value;
      notifyListeners();
    }

    var runtime = DlssRuntime.load(Instances.sp);
    if (!await runtime.isAvailable()) {
      if (!allowInstall) throw StateError('DLSS 运行库未安装');
      runtime = await DlssRuntime.install(
        await Instances.desktopDataDirectory('tools/dlss5'),
        cancel,
        progress,
      );
      await runtime.save(Instances.sp);
    }
    final cache = await Instances.desktopDataDirectory('dlss5-realtime');
    final fg = effects.frameGeneration
        ? _activeFrameRuntime ??
              (await DlssFrameGenerationRuntime.ensure(
                directory: Directory('${cache.path}/runtime-dlssg'),
                cancel: cancel,
                allowDownload: allowInstall,
                onProgress: progress,
              )).path
        : '';
    return {
      'enabled': true,
      'runtime': Directory(runtime.directory).absolute.path,
      'cache': cache.path,
      'fgRuntime': fg,
      ...effects.toJson(),
    };
  }

  void cancelSetup() => _cancel?.cancel('已取消');

  void close() {
    cancelSetup();
    _bridge.dlssStatus.removeListener(notifyListeners);
  }
}
