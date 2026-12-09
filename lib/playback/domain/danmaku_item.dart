import 'dart:ui';

class DanmakuItem {
  const DanmakuItem(
    this.text, {
    this.color = const Color(0xFFFFFFFF),
    this.type = 1,
    this.time = 0,
  });

  final String text;
  final Color color;
  final int type;
  final int time;

  static DanmakuItem? tryParse(Object? row) {
    if (row is! Map || row['p'] is! String) return null;
    final text = row['m']?.toString();
    if (text == null || text.isEmpty) return null;
    final params = (row['p'] as String).split(',');
    if (params.length < 2) return null;
    final milliseconds = (double.tryParse(params.first) ?? double.nan) * 1000;
    if (!milliseconds.isFinite) return null;
    final type = int.tryParse(params[1]) ?? 1;
    if (type != 1 && type != 4 && type != 5) return null;
    // Bilibili includes a font size before the color. Local and Dandanplay
    // rows store the color directly after the type.
    final rgb = params.length >= 3
        ? int.tryParse(params[params.length >= 5 ? 3 : 2])
        : null;
    return DanmakuItem(
      text,
      time: milliseconds.round(),
      color: Color(0xFF000000 | ((rgb ?? 0xFFFFFF) & 0xFFFFFF)),
      type: type,
    );
  }

  Map<String, String> toJson() => {
    'm': text,
    'p':
        '${(time / 1000).toStringAsFixed(3)},$type,${color.toARGB32() & 0xFFFFFF}',
  };
}
