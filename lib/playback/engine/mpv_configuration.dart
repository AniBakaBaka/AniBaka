import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:baka/instance.dart';
import 'package:baka/playback/engine/playback_state.dart';

const String mediacodecEmbedRenderer = 'mediacodec_embed';

Map<String, String> buildPlayerProperties({
  String videoRenderer = 'gpu',
  bool? android,
}) => {
  'volume-max': '${(maxPlayerVolume * 100).round()}',
  'hwdec-codecs': 'all',
  'cache': 'auto',
  'network-timeout': '30',
  'tls-verify': 'no',
  'user-agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36',
  if (android ?? Platform.isAndroid) ...{
    'cscale': 'bilinear',
    'deband': 'no',
    'interpolation': 'no',
  } else
    ...buildRendererSwitchProperties(renderer: videoRenderer, android: false),
};

({double? systemVolume, double mpvVolume}) resolvePlayerVolume(
  double value, {
  required bool usesSystemVolume,
}) {
  final clamped = value.clamp(0.0, maxPlayerVolume).toDouble();
  if (usesSystemVolume) {
    return (
      systemVolume: clamped.clamp(0.0, 1.0).toDouble(),
      mpvVolume: clamped > 1.0 ? clamped * 100.0 : 100.0,
    );
  }
  return (systemVolume: null, mpvVolume: clamped * 100.0);
}

/// 按固定步长增减音量，跨过 `100%` 时优先停在 `100%` 边界。
double stepPlayerVolume(
  double current, {
  required bool increase,
  double step = 0.05,
}) {
  final clamped = current.clamp(0.0, maxPlayerVolume).toDouble();
  final raw = (clamped + (increase ? step : -step))
      .clamp(0.0, maxPlayerVolume)
      .toDouble();
  final rounded = (raw * 100).round() / 100;
  if (increase && clamped < 1.0 && rounded > 1.0) return 1.0;
  if (!increase && clamped > 1.0 && rounded < 1.0) return 1.0;
  return rounded;
}

({double level, double detent, bool crossedBoost}) advanceVolumeDrag({
  required double level,
  required double detent,
  required double delta,
  double upDetent = 0.12,
  double downDetent = 0.08,
}) {
  if (delta == 0) {
    return (level: level, detent: detent, crossedBoost: false);
  }
  if (delta > 0) {
    var remaining = delta;
    var current = level;
    var nextDetent = detent > 0 ? detent : 0.0;
    var crossedBoost = false;

    if (current < 1.0 && current + remaining >= 1.0) {
      remaining -= 1.0 - current;
      current = 1.0;
      nextDetent = upDetent;
    }
    if (current == 1.0 && nextDetent > 0) {
      if (remaining <= nextDetent) {
        return (
          level: 1.0,
          detent: nextDetent - remaining,
          crossedBoost: false,
        );
      }
      remaining -= nextDetent;
      nextDetent = 0.0;
      crossedBoost = true;
    }
    final next = (current + remaining).clamp(0.0, maxPlayerVolume).toDouble();
    return (
      level: next,
      detent: nextDetent,
      crossedBoost: crossedBoost || (level <= 1.0 && next > 1.0),
    );
  }

  var remaining = -delta;
  var current = level;
  var nextDetent = detent < 0 ? -detent : 0.0;

  if (current > 1.0 && current - remaining <= 1.0) {
    remaining -= current - 1.0;
    current = 1.0;
    nextDetent = downDetent;
  }
  if (current == 1.0 && nextDetent > 0) {
    if (remaining <= nextDetent) {
      return (
        level: 1.0,
        detent: -(nextDetent - remaining),
        crossedBoost: false,
      );
    }
    remaining -= nextDetent;
    nextDetent = 0.0;
  }
  final next = (current - remaining).clamp(0.0, maxPlayerVolume).toDouble();
  return (
    level: next,
    detent: nextDetent == 0 ? 0.0 : -nextDetent,
    crossedBoost: false,
  );
}

const localDemuxerLavfOptions =
    'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,'
    'protocol_whitelist=[file,http,https,tcp,udp,tls,data,crypto,ftp,rtp,rtsp,rtmp,srt]';

const networkDemuxerLavfOptions =
    'reconnect=1,multiple_requests=1,retry_open=3,hls_wrap=0,hls_allow_cache=1,'
    'fflags=+igndts+ignidx,tls_verify=0';

Map<String, String> buildMediaProperties(
  String? uri, {
  required bool lowMemoryMode,
}) => {
  'cache-secs': lowMemoryMode ? '5' : '12',
  'demuxer-max-bytes': lowMemoryMode ? '8388608' : '16777216',
  'demuxer-max-back-bytes': lowMemoryMode ? '2097152' : '4194304',
  'demuxer-hysteresis-secs': lowMemoryMode ? '2' : '3',
  'demuxer-lavf-o':
      uri != null && (uri.startsWith('http://') || uri.startsWith('https://'))
      ? networkDemuxerLavfOptions
      : localDemuxerLavfOptions,
};

String effectiveHwdec(String hwdecMode, String videoRenderer, {bool? android}) {
  final isAndroid = android ?? Platform.isAndroid;
  if (!isAndroid) return hwdecMode;
  if (videoRenderer == mediacodecEmbedRenderer) return 'mediacodec';
  return hwdecMode == 'auto' ? 'auto-safe' : hwdecMode;
}

VideoControllerConfiguration videoControllerConfiguration(
  String renderer, {
  String hwdecMode = 'auto',
  bool? android,
}) {
  final isAndroid = android ?? Platform.isAndroid;
  return VideoControllerConfiguration(
    hwdec: effectiveHwdec(hwdecMode, renderer, android: isAndroid),
    // media_kit attaches vo after the Android Surface is ready.
    vo: switch (renderer) {
      'gpu-next' when isAndroid => 'gpu-next,gpu',
      mediacodecEmbedRenderer when isAndroid => mediacodecEmbedRenderer,
      _ => null,
    },
  );
}

bool isFatalPlaybackError(String error) {
  final message = error.toLowerCase();
  return message.contains('could not open codec') ||
      message.contains('failed to open codec');
}

// Android changes renderer by rebuilding the surface. Desktop switches only
// update scaling, keeping the active decoder and enhancement filters.
Map<String, String> buildRendererSwitchProperties({
  required String renderer,
  bool? android,
}) {
  if (android ?? Platform.isAndroid) return const {};

  if (renderer == 'gpu-next') {
    return const <String, String>{
      'scale': 'ewa_lanczossharp',
      'cscale': 'ewa_lanczossharp',
      'dscale': 'mitchell',
      'correct-downscaling': 'yes',
      'linear-downscaling': 'yes',
      'sigmoid-upscaling': 'yes',
    };
  }
  return const <String, String>{
    'scale': 'bilinear',
    'cscale': 'bilinear',
    'dscale': 'bilinear',
    'correct-downscaling': 'no',
    'linear-downscaling': 'no',
    'sigmoid-upscaling': 'no',
  };
}

String sanitizePlaybackError(Object error) {
  var message = error.toString();
  message = message.replaceAllMapped(
    RegExp(r'(https?:\/\/)([^\/\s?#@]+@)', caseSensitive: false),
    (match) => match.group(1)!,
  );
  message = message.replaceAll(
    RegExp(r'Authorization:\s*Basic\s+[A-Za-z0-9+/=]+', caseSensitive: false),
    'Authorization: Basic ***',
  );
  message = message.replaceAllMapped(
    RegExp(
      r'([?&](?:password|passwd|token|access_token|auth|authorization)=)[^&\s]+',
      caseSensitive: false,
    ),
    (match) => '${match.group(1)}***',
  );
  message = message.replaceAll(
    RegExp(r'[A-Za-z]:\\Users\\[^\\]+', caseSensitive: false),
    r'C:\Users\***',
  );
  message = message.replaceAll(
    RegExp(r'/(?:Users|home)/[^/]+', caseSensitive: false),
    '/Users/***',
  );
  return message;
}

const _technicalPropertyNames = <String>[
  'current-vo',
  'hwdec-current',
  'video-codec-name',
  'estimated-vf-fps',
  'video-bitrate',
  'audio-codec-name',
  'audio-bitrate',
  'frame-drop-count',
  'vo-delayed-frame-count',
];

Future<Map<String, String>> readNativePlaybackProperties(Player player) async {
  final platform = player.platform;
  if (platform is! NativePlayer) return const <String, String>{};

  final result = <String, String>{};
  for (final name in _technicalPropertyNames) {
    final value = await platform.getProperty(name);
    if (value.isNotEmpty) result[name] = value;
  }
  return result;
}

String anime4kShaderPath(VideoEnhancementMode mode) {
  const restoreM = 'Anime4K_Restore_CNN_M.glsl';
  const restoreSoftM = 'Anime4K_Restore_CNN_Soft_M.glsl';
  const upscaleS = 'Anime4K_Upscale_CNN_x2_S.glsl';
  const upscaleM = 'Anime4K_Upscale_CNN_x2_M.glsl';
  const upscaleVL = 'Anime4K_Upscale_CNN_x2_VL.glsl';
  const downscale = [
    'Anime4K_AutoDownscalePre_x2.glsl',
    'Anime4K_AutoDownscalePre_x4.glsl',
  ];
  final mobile = Platform.isAndroid || Platform.isIOS || Instances.isTV;
  final passes = switch ((mode, mobile)) {
    (VideoEnhancementMode.off, _) => const <String>[],
    (VideoEnhancementMode.low, true) => const [restoreM, upscaleS],
    (VideoEnhancementMode.low, false) => const [
      restoreSoftM,
      upscaleM,
      ...downscale,
      upscaleS,
    ],
    (VideoEnhancementMode.medium, true) => const [restoreM, upscaleM],
    (VideoEnhancementMode.medium, false) || (VideoEnhancementMode.high, true) =>
      const [restoreM, upscaleM, ...downscale, upscaleS],
    (VideoEnhancementMode.high, false) => const [
      'Anime4K_Restore_CNN_Soft_VL.glsl',
      upscaleVL,
      ...downscale,
      upscaleM,
    ],
    (VideoEnhancementMode.ultra, true) => const [
      restoreM,
      upscaleM,
      ...downscale,
      restoreSoftM,
      upscaleS,
    ],
    (VideoEnhancementMode.ultra, false) => const [
      'Anime4K_Restore_CNN_VL.glsl',
      upscaleVL,
      restoreM,
      ...downscale,
      upscaleM,
    ],
  };
  if (passes.isEmpty) return '';
  final files = [
    'Anime4K_Clamp_Highlights.glsl',
    'AniBaka_Clear_v1.glsl',
    ...passes,
  ];
  return files
      .map((name) => Media.normalizeURI('asset:///assets/anime4k/$name'))
      .join(Platform.isWindows ? ';' : ':');
}
