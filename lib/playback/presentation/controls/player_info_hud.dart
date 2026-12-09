import 'package:flutter/material.dart';

import 'package:baka/playback/domain/playback_state.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/widgets/common/value_selector.dart';

class PlayerInfoHud extends StatelessWidget {
  const PlayerInfoHud({
    required this.controller,
    required this.onClose,
    super.key,
  });

  final PlaybackController controller;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) =>
      ValueSelector<PlaybackTimelineState, (int, Duration)>(
        valueListenable: controller.timeline,
        select: (timeline) => (timeline.position.inSeconds, timeline.duration),
        builder: (context, _) => ValueListenableBuilder<VideoEnhancementMode>(
          valueListenable: controller.enhancement,
          builder: (context, _, _) => FutureBuilder<Map<String, String>>(
            key: ObjectKey(controller),
            future: controller.loadTechnicalInfo(),
            builder: (context, snapshot) => _buildPanel(snapshot),
          ),
        ),
      );

  Widget _buildPanel(AsyncSnapshot<Map<String, String>> snapshot) {
    final info = snapshot.data;

    return RepaintBoundary(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {}, // 阻止手势穿透到底层播放器
        child: Container(
          width: 230,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xF0181818),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.08),
              width: 0.5,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '播放数据',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.8),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: onClose,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 15,
                        color: Colors.white.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              if (snapshot.hasError)
                const Text('读取播放数据失败', style: TextStyle(color: Colors.white70))
              else if (info == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white54,
                      ),
                    ),
                  ),
                )
              else ...[
                _buildItem('分辨率', _formatResolution(info)),
                _buildItem('视频编码', _formatVideoCodec(info)),
                _buildItem('视频码率', _formatBitrate(info['video-bitrate'])),
                _buildItem('渲染输出', _formatRenderer(info)),
                _buildItem('渲染掉帧', _formatFrameDrops(info)),
                _buildItem('画质增强', info['enhancement'] ?? '关闭'),
                _buildItem('音频规格', _formatAudio(info)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItem(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 58,
            child: Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.45),
                fontSize: 11.5,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  String _formatResolution(Map<String, String> info) {
    final width = int.tryParse(info['width'] ?? '') ?? 0;
    final height = int.tryParse(info['height'] ?? '') ?? 0;
    final res = width > 0 && height > 0 ? '$width × $height' : '未知';
    final frameRate = double.tryParse(info['estimated-vf-fps'] ?? '');
    if (frameRate != null && frameRate > 0) {
      final fps = frameRate.toStringAsFixed(frameRate % 1 == 0 ? 0 : 2);
      return '$res @ ${fps}fps';
    }
    return res;
  }

  String _formatVideoCodec(Map<String, String> info) {
    final codec = (info['video-codec-name'] ?? '').toUpperCase();
    final decoder = switch (info['hwdec-current']) {
      null => '暂不可用',
      'no' => '软解',
      _ => '硬解',
    };
    return codec.isEmpty ? decoder : '$codec · $decoder';
  }

  String _formatRenderer(Map<String, String> info) {
    final profile = info['renderer-profile'] ?? 'gpu';
    if (info['current-vo'] case final output? when output.isNotEmpty) {
      return '$output ($profile)';
    }
    return profile;
  }

  String _formatFrameDrops(Map<String, String> info) {
    final drops =
        int.tryParse(info['frame-drop-count'] ?? '')?.toString() ?? '暂不可用';
    final delayed = int.tryParse(info['vo-delayed-frame-count'] ?? '');
    return delayed == null || delayed == 0 ? drops : '$drops (延迟 $delayed)';
  }

  String _formatAudio(Map<String, String> info) {
    final parts = <String>[];
    if (info['audio-codec-name'] case final codec? when codec.isNotEmpty) {
      parts.add(codec.toUpperCase());
    }
    final channels = int.tryParse(info['audio-channels'] ?? '');
    if (channels != null && channels > 0) {
      parts.add('${channels}ch');
    }
    final bitrate = _formatBitrate(info['audio-bitrate']);
    if (bitrate != '暂不可用') {
      parts.add(bitrate);
    }
    return parts.isEmpty ? '暂不可用' : parts.join(' · ');
  }

  String _formatBitrate(String? value) {
    final bitsPerSecond = double.tryParse(value ?? '')?.round();
    if (bitsPerSecond == null || bitsPerSecond <= 0) return '暂不可用';
    if (bitsPerSecond >= 1000000) {
      return '${(bitsPerSecond / 1000000).toStringAsFixed(2)} Mbps';
    }
    return '${(bitsPerSecond / 1000).toStringAsFixed(0)} Kbps';
  }
}

Future<void> showPlayerInfoDialog(
  BuildContext context,
  PlaybackController controller,
) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Center(
      child: Material(
        color: Colors.transparent,
        child: PlayerInfoHud(
          controller: controller,
          onClose: () => Navigator.pop(ctx),
        ),
      ),
    ),
  );
}
