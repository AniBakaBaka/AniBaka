import 'skip_segment.dart';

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
