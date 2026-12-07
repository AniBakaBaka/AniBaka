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
    var numbered = 0;
    var inOrder = true;
    var descending = true;
    var previous = 0;
    for (var i = 0; i < _numbers.length; i++) {
      final number = _numbers[i];
      if (number == null) continue;
      if (number == previous) return;
      if (number < previous || numbered != i) inOrder = false;
      if (numbered > 0 && number > previous) descending = false;
      numbered++;
      previous = number;
    }
    _reversed = !inOrder && descending && numbered == _numbers.length;
    if (!inOrder && !_reversed) {
      final order = [
        for (var i = 0; i < _numbers.length; i++)
          if (_numbers[i] != null) i,
      ]..sort((a, b) => _numbers[a]!.compareTo(_numbers[b]!));
      for (var i = 1; i < numbered; i++) {
        if (_numbers[order[i]] == _numbers[order[i - 1]]) return;
      }
      for (var i = 0; i < _numbers.length; i++) {
        if (_numbers[i] == null) order.add(i);
      }
      _order = order;
      _positions = List.filled(order.length, 0);
      for (var i = 0; i < order.length; i++) {
        _positions[order[i]] = i;
      }
    }
    _numbered = numbered;
  }

  final List<int?> _numbers;
  int _numbered = 0;
  bool _reversed = false;
  List<int> _order = const [];
  List<int> _positions = const [];

  bool get isUsable => _numbered > 0;
  int? numberAt(int index) => isUsable && index >= 0 && index < _numbers.length
      ? _numbers[index]
      : null;
  int? indexOfNumber(int number) {
    final at = _lowerBound(_numbered, number, (i) => _numbers[indexAt(i)]!);
    if (at == _numbered) return null;
    final index = indexAt(at);
    return _numbers[index] == number ? index : null;
  }

  int? nextIndex(int index) => _adjacent(index, 1);
  int? previousIndex(int index) => _adjacent(index, -1);
  int remainingAfter(int index) => _numbers.length - 1 - positionOf(index);

  int positionOf(int index) =>
      _positions.isEmpty ? indexAt(index) : _positions[index];
  int indexAt(int position) => _reversed
      ? _numbers.length - 1 - position
      : _order.isEmpty
      ? position
      : _order[position];

  int? _adjacent(int index, int step) {
    if (index < 0 || index >= _numbers.length) return null;
    final position = positionOf(index) + step;
    if (position < 0 || position >= _numbers.length) return null;
    return indexAt(position);
  }
}

/// Bangumi 分集按数值 `sort` 升序排列。取第一个匹配，保留半集和缺集。
Map<String, dynamic>? findBgmEpisode(
  List<Map<String, dynamic>> episodes,
  int? number,
) {
  if (number == null) return null;
  final i = _lowerBound(
    episodes.length,
    number,
    (i) => episodes[i]['sort'] as num,
  );
  return i < episodes.length && episodes[i]['sort'] == number
      ? episodes[i]
      : null;
}

int _lowerBound(int length, num target, num Function(int) valueAt) {
  var low = 0, high = length;
  while (low < high) {
    final mid = (low + high) ~/ 2;
    if (valueAt(mid) < target) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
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
