/// 集号解析：在源数组下标、标题里的集号与 Bangumi 的集序之间换算。
library;

import 'package:baka/models/playback_episode.dart';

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
  // 播放请求共享只读剧集目录；目录释放时，对应的索引也可回收。
  static final _catalogs = Expando<EpisodeNumbering>();
  factory EpisodeNumbering.forEpisodes(List<PlaybackEpisode> episodes) =>
      _catalogs[episodes] ??= EpisodeNumbering(episodes.map((e) => e.title));

  EpisodeNumbering(Iterable<String> titles)
    : _numbers = titles.map(parseEpisodeNumber).toList(growable: false) {
    final numbered = <int, int>{};
    var inOrder = true;
    var previous = 0;
    for (var i = 0; i < _numbers.length; i++) {
      final number = _numbers[i];
      if (number == null) continue;
      if (numbered.containsKey(number)) return;
      if (number < previous || numbered.length != i) inOrder = false;
      numbered[number] = i;
      previous = number;
    }
    _byNumber = numbered;
    if (inOrder) return;
    _order = [
      ...(numbered.keys.toList()..sort()).map((n) => numbered[n]!),
      for (var i = 0; i < _numbers.length; i++)
        if (_numbers[i] == null) i,
    ];
    _positions = List.filled(_order.length, 0);
    for (var i = 0; i < _order.length; i++) {
      _positions[_order[i]] = i;
    }
  }

  final List<int?> _numbers;
  Map<int, int> _byNumber = const {};
  List<int> _order = const [];
  List<int> _positions = const [];

  bool get isUsable => _byNumber.isNotEmpty;
  int? numberAt(int index) => isUsable && index >= 0 && index < _numbers.length
      ? _numbers[index]
      : null;
  int? indexOfNumber(int number) => _byNumber[number];
  int? nextIndex(int index) => _adjacent(index, 1);
  int? previousIndex(int index) => _adjacent(index, -1);
  int remainingAfter(int index) => _numbers.length - 1 - _position(index);

  int _position(int index) => _positions.isEmpty ? index : _positions[index];

  int? _adjacent(int index, int step) {
    if (index < 0 || index >= _numbers.length) return null;
    final position = _position(index) + step;
    if (position < 0 || position >= _numbers.length) return null;
    return _order.isEmpty ? position : _order[position];
  }
}

/// Bangumi 分集按数值 `sort` 升序排列。取第一个匹配，保留半集和缺集。
Map<String, dynamic>? findBgmEpisode(
  List<Map<String, dynamic>> episodes,
  int? number,
) {
  if (number == null) return null;
  var low = 0, high = episodes.length;
  while (low < high) {
    final mid = (low + high) ~/ 2;
    if ((episodes[mid]['sort'] as num) < number) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low < episodes.length && episodes[low]['sort'] == number
      ? episodes[low]
      : null;
}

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
