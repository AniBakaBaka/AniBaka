import 'package:flutter/material.dart';

import 'package:baka/features/danmaku/danmaku_controller.dart';
import 'package:baka/features/danmaku/danmaku_item.dart';
import 'package:baka/playback/engine/playback_controller.dart';
import 'package:baka/playback/ui/player_overlay_controller.dart';
import 'package:baka/widgets/common/desktop_player_colors.dart';
import 'package:baka/utils/toast_utils.dart';

class DanmakuInputOverlay extends StatefulWidget {
  const DanmakuInputOverlay({
    required this.controller,
    required this.overlay,
    required this.danmaku,
    super.key,
  });

  final PlaybackController controller;
  final PlayerOverlayController overlay;
  final DanmakuController danmaku;

  @override
  State<DanmakuInputOverlay> createState() => _DanmakuInputOverlayState();
}

class _DanmakuInputOverlayState extends State<DanmakuInputOverlay> {
  final _text = TextEditingController();
  Color _color = Colors.white;
  int _type = 1;

  static const _colors = [
    (Colors.white, '白色'),
    (Color(0xFFFE0302), '红色'),
    (Color(0xFFFFFF00), '黄色'),
    (Color(0xFF00CD00), '绿色'),
    (Color(0xFF00FFFF), '青色'),
    (Color(0xFFCC0273), '紫红色'),
    (Color(0xFF0000FF), '蓝色'),
    (Colors.black, '黑色'),
  ];
  static const _types = [
    (1, Icons.sort_rounded, '滚动'),
    (5, Icons.vertical_align_top_rounded, '顶部'),
    (4, Icons.vertical_align_bottom_rounded, '底部'),
  ];

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _close() {
    widget.overlay.setDanmakuInputVisible(false);
    widget.overlay.setControlsVisible(true);
  }

  void _send() {
    final text = _text.text.trim();
    if (text.isEmpty || !widget.overlay.value.showDanmakuInput) return;
    _close();
    widget.danmaku.addItem(
      DanmakuItem(
        text,
        time: widget.controller.timeline.value.position.inMilliseconds,
        type: _type,
        color: _color,
      ),
    );
    showSnackBar('发射成功');
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _close();
    },
    child: FocusScope(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ModalBarrier(
            onDismiss: _close,
            semanticsLabel: MaterialLocalizations.of(
              context,
            ).modalBarrierDismissLabel,
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Material(
                  color: const Color(0xF21E1E1E),
                  borderRadius: BorderRadius.circular(24),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final (type, icon, label) in _types)
                              IconButton(
                                tooltip: label,
                                isSelected: type == _type,
                                color: type == _type
                                    ? Colors.white
                                    : Colors.white54,
                                onPressed: () => setState(() => _type = type),
                                icon: Icon(icon, size: 19),
                              ),
                            for (final (color, label) in _colors)
                              IconButton(
                                isSelected: color == _color,
                                visualDensity: VisualDensity.compact,
                                tooltip: label,
                                onPressed: () => setState(() => _color = color),
                                icon: CircleAvatar(
                                  radius: 11,
                                  backgroundColor: color,
                                  child: color == _color
                                      ? Icon(
                                          Icons.check,
                                          size: 14,
                                          color:
                                              ThemeData.estimateBrightnessForColor(
                                                    color,
                                                  ) ==
                                                  Brightness.dark
                                              ? Colors.white
                                              : Colors.black,
                                        )
                                      : null,
                                ),
                              ),
                          ],
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _text,
                                autofocus: true,
                                style: const TextStyle(color: Colors.white),
                                decoration: const InputDecoration(
                                  hintText: '发个友善的弹幕见证当下...',
                                  hintStyle: TextStyle(color: Colors.white54),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.all(
                                      Radius.circular(24),
                                    ),
                                  ),
                                  isDense: true,
                                ),
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => _send(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              tooltip: '发送弹幕',
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    DesktopPlayerColors.selectedLine,
                                foregroundColor: DesktopPlayerColors.accent,
                              ),
                              onPressed: _send,
                              icon: const Icon(Icons.send_rounded),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
