/// 集号解析：在源数组下标、标题里的集号与 Bangumi 的集序之间换算。
library;

/// 从分集标题里读集号；排除分辨率、年份这类数字。
int? parseEpisodeNumber(String title) {
  final text = title.trim();
  if (text.isEmpty) return null;
  for (final (pattern, explicit) in _patterns) {
    final match = pattern.firstMatch(text);
    if (match == null) continue;
    final value = int.tryParse(match.group(1)!);
    if (value == null || !_isPlausibleEpisode(value, explicit: explicit)) {
      continue;
    }
    // 半集（`9.5`）不按整数集号处理。
    final digits = match.group(1)!;
    final whole = match.group(0)!;
    var end = match.start + whole.lastIndexOf(digits) + digits.length;
    while (end < text.length && ')]】'.contains(text[end])) {
      end++;
    }
    if (end + 1 < text.length &&
        text[end] == '.' &&
        _isAsciiDigit(text[end + 1])) {
      continue;
    }
    return value;
  }
  return null;
}

class EpisodeNumbering {
  EpisodeNumbering(Iterable<String> titles)
    : _numbers = titles.map(parseEpisodeNumber).toList() {
    final numbered = <int, int>{};
    final extras = <int>[];
    for (var i = 0; i < _numbers.length; i++) {
      final number = _numbers[i];
      if (number == null) {
        extras.add(i);
      } else if (numbered.containsKey(number)) {
        return;
      } else {
        numbered[number] = i;
      }
    }
    if (numbered.isEmpty) return;
    _byNumber = numbered;
    _order = [
      ...(numbered.keys.toList()..sort()).map((n) => numbered[n]!),
      ...extras,
    ];
    _positions = {for (var i = 0; i < _order.length; i++) _order[i]: i};
  }

  final List<int?> _numbers;
  Map<int, int> _byNumber = const {};
  List<int> _order = const [];
  Map<int, int> _positions = const {};

  bool get isUsable => _order.isNotEmpty;
  int? numberAt(int index) => isUsable && index >= 0 && index < _numbers.length
      ? _numbers[index]
      : null;
  int? indexOfNumber(int number) => _byNumber[number];
  int? nextIndex(int index) => _adjacent(index, 1);
  int? previousIndex(int index) => _adjacent(index, -1);

  int? _adjacent(int index, int step) {
    if (index < 0 || index >= _numbers.length) return null;
    final position = (_positions[index] ?? index) + step;
    if (position < 0 || position >= _numbers.length) return null;
    return isUsable ? _order[position] : position;
  }
}

Map<String, dynamic>? findBgmEpisode(
  List<Map<String, dynamic>> episodes,
  int? number,
) => number == null
    ? null
    : episodes.where((episode) => episode['sort'] == number).firstOrNull;

const _implausibleNumbers = <int>{360, 480, 540, 576, 720, 1080, 1440, 2160};

bool _isAsciiDigit(String char) {
  final code = char.codeUnitAt(0);
  return code >= 0x30 && code <= 0x39;
}

bool _isPlausibleEpisode(int value, {required bool explicit}) {
  if (value < 1 || value > 999) return false;
  // 分辨率数值不按集号处理。
  if (!explicit && _implausibleNumbers.contains(value)) return false;
  return true;
}

/// 正则按顺序尝试，命中即返回。
/// 第二列为 true 表示写法本身已点明是集号，可跳过分辨率黑名单。
final _patterns = <(RegExp, bool)>[
  // 第9集 / 第 12 话 / 第3話
  (RegExp(r'第\s*(\d{1,4})\s*[集话話回]'), true),
  // EP09 / EP.09 / Episode 9 / E09（前面不能紧贴字母）
  (
    RegExp(
      r'(?:^|[^A-Za-z0-9])(?:episode|ep|e)\s*\.?\s*(\d{1,4})(?![0-9])',
      caseSensitive: false,
    ),
    true,
  ),
  // [09] / (09) / 【09】
  (RegExp(r'[\[\(【]\s*(\d{1,4})\s*[\]\)】]'), false),
  // 名字 - 09
  (RegExp(r'[-–—_]\s*(\d{1,4})(?:\s*[vV]\d)?\s*$'), false),
  // 09 / 09 标题 / 09.标题
  (RegExp(r'^\s*(\d{1,4})(?:\s*[vV]\d)?\s*(?:$|[\s.、:：])'), false),
];
