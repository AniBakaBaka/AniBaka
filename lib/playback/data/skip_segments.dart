import 'dart:collection';
import 'dart:convert';

import 'package:baka/api/api_config.dart';
import 'package:baka/core/api_transport.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/skip_segment.dart';

typedef PublicSkipSegments = ({List<SkipSegment> segments, String message});

class SkipSegmentsService {
  SkipSegmentsService({this._api, this.onSegmentsChanged});
  final ApiTransport? _api;
  ApiTransport get _transport => _api ?? apiTransport;
  final void Function()? onSegmentsChanged;

  static const _storageKey = 'player_skip_segments_v1';
  static const _suggestionsKey = 'player_skip_suggestions_v1';

  bool hasAnsweredSuggestion(String key) =>
      (Instances.sp.getStringList(_suggestionsKey) ?? const []).contains(key);

  Future<void> rememberSuggestion(String key) async {
    final keys = Instances.sp.getStringList(_suggestionsKey) ?? <String>[];
    keys.remove(key);
    keys.add(key);
    await Instances.sp.setStringList(
      _suggestionsKey,
      keys.length > 1000 ? keys.sublist(keys.length - 1000) : keys,
    );
  }

  (Object?, SkipContext)? _cachedFor;
  Map<String, Map<String, dynamic>> _selected = const {};

  Map<String, Map<String, dynamic>> _read([SkipContext? context]) {
    final raw = Instances.sp.get(_storageKey);
    if (context != null && (raw, context) == _cachedFor) return _selected;
    final Map<String, dynamic> data;
    try {
      data = raw is String ? decodeJson<Map<String, dynamic>>(raw) : {};
    } on FormatException {
      return {};
    }
    if (context == null) {
      data.removeWhere((_, value) => value is! Map<String, dynamic>);
      return data.cast<String, Map<String, dynamic>>();
    }
    _cachedFor = (raw, context);
    return _selected = {
      for (final key in [
        context.sourceKey,
        context.localKey,
        ?context.seriesLocalKey,
      ])
        if (data[key] case final Map<String, dynamic> row) key: row,
    };
  }

  SkipContext restoreBinding(SkipContext context) {
    return switch (_read(context)[context.sourceKey]) {
      {'bgm_id': final int subject, 'episode_id': final int episode}
          when subject > 0 && episode > 0 =>
        context.bind(subject, episode),
      _ => context,
    };
  }

  Future<void> bind(SkipContext context) async {
    final data = _read();
    data.remove(context.sourceKey);
    data[context.sourceKey] = {
      'bgm_id': context.subjectId,
      'episode_id': context.episodeId,
    };
    await _write(data);
  }

  Future<void> _write(Map<String, dynamic> data) async {
    // Keep a bounded set of personal corrections, not a growing history log.
    while (data.length > 1000) {
      data.remove(data.keys.first);
    }
    await Instances.sp.setString(_storageKey, jsonEncode(data));
  }

  Future<void> saveLocal(
    SkipContext context,
    Iterable<SkipSegment> segments,
  ) async {
    final data = _read();
    for (final segment in segments) {
      final key = segment.allEpisodes
          ? context.seriesLocalKey
          : context.localKey;
      if (key == null) throw const FormatException('当前视频没有番剧信息');
      final local = data.remove(key) ?? {};
      local[segment.type] = segment.toJson();
      local.remove('disabled_${segment.type}');
      data[key] = local;
      if (segment.allEpisodes) {
        final current = data[context.localKey];
        current?.remove(segment.type);
        current?.remove('disabled_${segment.type}');
        if (current?.isEmpty == true) data.remove(context.localKey);
      }
    }
    await _write(data);
    onSegmentsChanged?.call();
  }

  Future<void> disable(SkipContext context, String type, bool disabled) async {
    final data = _read();
    final local = data.remove(context.localKey) ?? {};
    if (disabled) {
      local['disabled_$type'] = true;
    } else {
      local.remove('disabled_$type');
    }
    if (local.isNotEmpty) data[context.localKey] = local;
    await _write(data);
    onSegmentsChanged?.call();
  }

  SkipData mergeLocal(
    SkipContext context,
    int duration,
    Iterable<SkipSegment> remote, {
    required String message,
  }) {
    final stored = _read(context);
    final local = stored[context.localKey] ?? const {};
    final series = stored[context.seriesLocalKey] ?? const {};
    final enabled = <SkipSegment>[];
    List<SkipSegment>? available;
    void add(SkipSegment segment, bool active) {
      if (active) {
        enabled.add(segment);
      } else {
        available ??= enabled.toList();
      }
      available?.add(segment);
    }

    for (final type in const ['op', 'ed']) {
      final value = local[type] ?? series[type];
      final disabled = local['disabled_$type'] == true;
      if (value != null) {
        final segment = SkipSegment.tryParse(value);
        if (segment != null && segment.type == type && segment.fits(duration)) {
          add(segment, !disabled);
        }
        // A saved correction for another cut must not fall back to public data.
        continue;
      }
      for (final segment in remote) {
        if (segment.type != type || !segment.canPreview(duration)) continue;
        add(segment, !disabled && segment.fits(duration));
      }
    }
    return SkipData(
      context: context,
      disabled: (
        op: local['disabled_op'] == true,
        ed: local['disabled_ed'] == true,
      ),
      segments: UnmodifiableListView(enabled),
      editableSegments: available == null
          ? null
          : UnmodifiableListView(available!),
      message: message,
    );
  }

  Future<PublicSkipSegments> query(
    SkipContext context,
    int duration, {
    Future<void>? abortTrigger,
  }) async {
    var message = '暂无匹配的公共区间，可手动标注';
    try {
      final uri = Uri.parse('${ApiConfig.host}/api/v1/skip-segments').replace(
        queryParameters: context
            .toJson(duration)
            .map((key, value) => MapEntry(key, '$value')),
      );
      final json = await _transport.getData<Map<String, dynamic>>(
        uri.toString(),
        abortTrigger: abortTrigger,
        notifyOnError: false,
      );
      final remote = (json['segments'] as List)
          .map(SkipSegment.tryParse)
          .nonNulls
          .toList();
      if (json['upstream_unavailable'] == true) {
        message = '公共数据暂不可用，仍可使用已保存的标注';
      } else if (remote.isNotEmpty) {
        message = '已查询当前剧集；未确认或时长不符的区间仅支持手动试用';
      } else if (context.timelineKey != 'original') {
        message = '去广告后时间轴已变化，仅使用当前片源的标注';
      }
      return (segments: remote, message: message);
    } catch (_) {
      return (segments: const <SkipSegment>[], message: '服务器暂不支持或查询失败，仍可在本机标注');
    }
  }

  Future<void> submit(SkipContext context, SkipSegment segment) async {
    final allEpisodes = segment.allEpisodes;
    if (!context.bound) throw const FormatException('请先绑定 Bangumi 剧集');
    if (allEpisodes && context.seriesKey == null) {
      throw const FormatException('当前视频没有番剧信息');
    }
    final result = await _transport.postData<Map<String, dynamic>>(
      '${ApiConfig.host}/api/v1/skip-segments',
      {
        ...context.toJson(segment.durationMs),
        'type': segment.type,
        'start_ms': segment.startMs,
        'end_ms': segment.endMs,
        'scope': allEpisodes ? 'series' : 'episode',
        if (allEpisodes) 'source_key': context.seriesKey,
      },
      notifyOnError: false,
    );
    if (allEpisodes && result['scope'] != 'series') {
      throw const FormatException('服务器尚不支持全集共享，请升级服务端');
    }
  }

  Future<void> feedback(
    SkipContext context,
    SkipSegment segment,
    bool accurate,
  ) async {
    await _transport.putData<Map<String, dynamic>>(
      '${ApiConfig.host}/api/v1/skip-segments/${Uri.encodeComponent(segment.id)}/feedback',
      {...context.toJson(segment.durationMs), 'accurate': accurate},
      notifyOnError: false,
    );
  }
}
