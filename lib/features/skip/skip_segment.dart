import 'dart:convert';

import 'package:crypto/crypto.dart';

enum SkipState { idle, waiting, showingCancel, ending }

typedef SkipPromptState = ({
  SkipState state,
  String label,
  bool automatic,
  bool showSuggestion,
});

const SkipPromptState initialSkipPrompt = (
  state: SkipState.idle,
  label: '片头',
  automatic: false,
  showSuggestion: false,
);

extension SkipPromptUpdates on SkipPromptState {
  SkipPromptState copyWith({
    SkipState? state,
    String? label,
    bool? automatic,
    bool? showSuggestion,
  }) => (
    state: state ?? this.state,
    label: label ?? this.label,
    automatic: automatic ?? this.automatic,
    showSuggestion: showSuggestion ?? this.showSuggestion,
  );
}

class SkipContext {
  const SkipContext({
    required this.sourceKey,
    this.timelineKey = 'original',
    this.subjectId,
    this.episodeId,
    this.episodeNumber,
    this.seriesKey,
  });

  final String sourceKey;
  final String timelineKey;
  final int? subjectId;
  final int? episodeId;
  // Playback policy only; never use playlist order as a public episode ID.
  final double? episodeNumber;
  final String? seriesKey;
  bool get isFirstEpisode => episodeNumber == 1;
  String? get suggestionKey =>
      seriesKey ?? (subjectId == null ? null : 'bgm:$subjectId');
  bool get bound => (subjectId ?? 0) > 0 && (episodeId ?? 0) > 0;
  String get localKey => '$sourceKey:$timelineKey';
  String? get seriesLocalKey =>
      seriesKey == null ? null : 'series:$seriesKey:$timelineKey';
  SkipContext bind(int subject, int episode) => SkipContext(
    sourceKey: sourceKey,
    timelineKey: timelineKey,
    subjectId: subject,
    episodeId: episode,
    episodeNumber: episodeNumber,
    seriesKey: seriesKey,
  );

  Map<String, dynamic> toJson(int durationMs) => {
    'source_key': sourceKey,
    'timeline_key': timelineKey,
    'bgm_id': subjectId,
    'episode_id': episodeId,
    'duration_ms': durationMs,
    if (seriesKey != null) 'series_key': seriesKey,
  };

  /// Stable source identity; never send signed playback URLs or local paths.
  static String sourceIdentity(List<Object?> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();
}

class SkipSegment {
  SkipSegment.local({
    required String type,
    required int startMs,
    required int endMs,
    required int durationMs,
    bool allEpisodes = false,
  }) : this(
         id: 'local:$type',
         type: type,
         startMs: startMs,
         endMs: endMs,
         durationMs: durationMs,
         origin: 'local',
         automatic: true,
         status: 'personal',
         scope: allEpisodes ? 'series' : 'episode',
       );

  const SkipSegment({
    required this.id,
    required this.type,
    required this.startMs,
    required this.endMs,
    required this.durationMs,
    required this.origin,
    this.automatic = false,
    this.status = 'candidate',
    this.confirms = 0,
    this.reports = 0,
    this.scope = 'episode',
  });

  final String id, type, origin, status;
  final String scope;
  bool get allEpisodes => scope == 'series';
  final int startMs, endMs, durationMs, confirms, reports;
  final bool automatic;
  String get label => type == 'op' ? '片头' : '片尾';
  bool contains(int position) => position >= startMs && position < endMs;
  (String, int, int, int) get _range => (type, startMs, endMs, durationMs);
  bool get valid =>
      (type == 'op' || type == 'ed') &&
      startMs >= 0 &&
      endMs > startMs &&
      endMs <= durationMs;
  bool fits(int duration) =>
      valid &&
      endMs <= duration &&
      (allEpisodes || (durationMs - duration).abs() <= 2000);

  // Public candidates with a different reference duration may be inspected,
  // but must not enter the automatic playback session until locally confirmed.
  bool canPreview(int duration) =>
      origin == 'local' ? fits(duration) : valid && endMs <= duration;

  static SkipSegment? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    if (json case {
      'id': final Object id,
      'type': final String type,
      'start_ms': final num start,
      'end_ms': final num end,
      'duration_ms': final num duration,
    } when start.isFinite && end.isFinite && duration.isFinite) {
      int votes(Object? n) => n is num && n.isFinite ? n.toInt() : 0;
      final segment = SkipSegment(
        id: id.toString(),
        type: type,
        startMs: start.round(),
        endMs: end.round(),
        durationMs: duration.round(),
        origin: json['origin']?.toString() ?? 'community',
        automatic: json['automatic'] == true,
        status: json['status']?.toString() ?? 'candidate',
        confirms: votes(json['confirms']),
        reports: votes(json['reports']),
        scope: json['scope']?.toString() ?? 'episode',
      );
      if (segment.valid) return segment;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'start_ms': startMs,
    'end_ms': endMs,
    'duration_ms': durationMs,
    'origin': origin,
    'automatic': automatic,
    'status': status,
    'confirms': confirms,
    'reports': reports,
    'scope': scope,
  };
}

typedef SkipRange = ({int startMs, int endMs});

/// Drafts stay with their video while the controls move between screen layouts.
class SkipSelection {
  const SkipSelection({
    required this.context,
    required this.durationMs,
    required this.type,
    this.ranges = (op: null, ed: null),
    this.changed = (op: false, ed: false),
    this.saving = false,
  });

  final SkipContext context;
  final int durationMs;
  final String type;
  final ({SkipRange? op, SkipRange? ed}) ranges;
  final ({bool op, bool ed}) changed;
  final bool saving;
  SkipRange? _rangeOf(String type) => type == 'op' ? ranges.op : ranges.ed;
  SkipRange get range => _rangeOf(type)!;

  SkipSelection copyWith({
    ({SkipRange? op, SkipRange? ed})? ranges,
    ({bool op, bool ed})? changed,
    bool? saving,
  }) => SkipSelection(
    context: context,
    durationMs: durationMs,
    type: type,
    ranges: ranges ?? this.ranges,
    changed: changed ?? this.changed,
    saving: saving ?? this.saving,
  );

  Iterable<SkipSegment> edits({required bool allEpisodes}) sync* {
    for (final kind in const ['op', 'ed']) {
      if (kind != type && !(kind == 'op' ? changed.op : changed.ed)) continue;
      final range = _rangeOf(kind)!;
      yield SkipSegment.local(
        type: kind,
        startMs: range.startMs,
        endMs: range.endMs,
        durationMs: durationMs,
        allEpisodes: allEpisodes && kind == type,
      );
    }
  }
}

class SkipData {
  const SkipData({
    this.context,
    this.segments = const [],
    List<SkipSegment>? editableSegments,
    this.disabled = (op: false, ed: false),
    this.message = '等待视频信息',
  }) : editableSegments = editableSegments ?? segments;
  final SkipContext? context;
  final List<SkipSegment> segments;
  // Includes disabled and duration-mismatched candidates for manual inspection.
  final List<SkipSegment> editableSegments;
  final ({bool op, bool ed}) disabled;
  final String message;

  SkipSegment? editableFor(String type) {
    for (final segment in editableSegments) {
      if (segment.type == type) return segment;
    }
    return null;
  }
}

/// Per-open playback decisions, independent of the native player and HTTP.
class SkipSession {
  List<SkipSegment> segments = const [];
  final Set<String> _suppressed = {};
  final Set<String> _dismissed = {};
  int? _previous;

  void reset() {
    segments = const [];
    _suppressed.clear();
    _dismissed.clear();
    _previous = null;
  }

  void install(List<SkipSegment> values, int position) {
    // Late data and resumed playback must not suddenly seek mid-segment.
    Set<(String, int, int, int)>? previous;
    for (final segment in values) {
      if (_suppressed.contains(segment.type) ||
          position <= segment.startMs ||
          position >= segment.endMs) {
        continue;
      }
      previous ??= {
        for (final old in segments)
          if (old.contains(position)) old._range,
      };
      if (!previous.contains(segment._range)) suppress(segment);
    }
    segments = values;
    _previous = position;
  }

  void suppress(SkipSegment segment) => _suppressed.add(segment.type);

  void dismiss(SkipSegment segment) {
    suppress(segment);
    _dismissed.add(segment.type);
  }

  void seek(int target) {
    for (final segment in segments) {
      if (segment.contains(target)) suppress(segment);
    }
    _previous = target;
  }

  ({SkipSegment segment, bool automatic})? observe(
    int position, {
    required bool canAuto,
  }) {
    final previous = _previous;
    _previous = position;
    for (final segment in segments) {
      if (_dismissed.contains(segment.type) || !segment.contains(position)) {
        continue;
      }
      if (previous != null && position < previous) suppress(segment);
      // Loading/playing events may lag behind the first position in a segment.
      // Explicit seeks, late data and undo are already tracked by suppression.
      final auto =
          canAuto &&
          segment.automatic &&
          !_suppressed.contains(segment.type) &&
          previous != null;
      return (segment: segment, automatic: auto);
    }
    return null;
  }
}

/// Only explicit episode labels are used; playlist order is not an identity.
double? skipEpisodeNumber(String title) {
  final text = title.trim();
  final number = _episodeNumber.firstMatch(text);
  if (number == null) return null;
  return double.tryParse(
    number.group(1) ?? number.group(2) ?? number.group(3)!,
  );
}

final _episodeNumber = RegExp(
  r'^(?:第\s*(\d+(?:\.\d+)?)\s*[集话話]|(?:EP?\.?|Episode)\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?))$',
  caseSensitive: false,
);

int? matchSkipEpisode(String title, List<Map<String, dynamic>> episodes) {
  final value = skipEpisodeNumber(title);
  if (value == null) return null;
  int? match;
  for (final episode in episodes) {
    if (episode['type'] != 0 || episode['sort'] != value) continue;
    if (match != null) return null;
    match = episode['id'] as int;
  }
  return match;
}