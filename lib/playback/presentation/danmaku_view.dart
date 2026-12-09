import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:baka/core/app_logger.dart';
import 'package:baka/instance.dart';
import 'package:baka/playback/domain/danmaku_item.dart';
import 'package:baka/playback/engine/danmaku_controller.dart';
import 'package:baka/theme.dart';

const double _trackSpacing = 1.05;
const double _scrollGapPx = 12;
const double _topDurationMs = 6000;
const double _bottomDurationMs = 2500;
const double _repeatWindowMs = 10000;

class DanmakuView extends StatefulWidget {
  const DanmakuView({required this.controller, super.key});

  final DanmakuController controller;

  @override
  State<DanmakuView> createState() => _DanmakuViewState();
}

class _DanmakuViewState extends State<DanmakuView>
    with SingleTickerProviderStateMixin
    implements DanmakuListener {
  late final Ticker _ticker;
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  final List<_Entry> _active = [];
  final DanmakuRepeatWindow _repeatWindow = DanmakuRepeatWindow();

  List<DanmakuScrollTrack> _scrollTracks = const [];
  List<double> _topBusyUntil = [];
  List<double> _bottomBusyUntil = [];

  Timer? _wakeTimer;
  int _cursor = 0;
  double _clockMs = 0;
  double _viewWidth = 0;
  double _viewHeight = 0;
  double _lineHeight = 0;
  double _nextExpiryMs = double.infinity;
  double _nextScrollAdmissionMs = double.negativeInfinity;
  double _nextTopAdmissionMs = double.negativeInfinity;
  double _nextBottomAdmissionMs = double.negativeInfinity;
  int _scrollingCount = 0;
  String? _cachedFontFamily;
  TextStyle? _cachedFontStyle;

  DanmakuController get _controller => widget.controller;
  bool get _hasViewport => _viewWidth > 0 && _viewHeight > 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => _advance());
    widget.controller.attach(this);
    _log('Danmaku view created: items=${_controller.items.length}');
  }

  @override
  void didUpdateWidget(covariant DanmakuView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _log('Danmaku controller replaced');
      oldWidget.controller.detach(this);
      widget.controller.attach(this);
    }
  }

  @override
  void dispose() {
    _log(
      'Danmaku view disposed: active=${_active.length} cursor=$_cursor '
      'clockMs=${_clockMs.round()}',
    );
    widget.controller.detach(this);
    _wakeTimer?.cancel();
    _clearActive();
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  void _advance() {
    _clockMs = _controller.position.inMicroseconds / 1000;
    _expire();
    _emitDue();
    // Fixed comments stay visually unchanged until emitted or expired.
    if (_scrollingCount > 0) _repaint.value++;

    if (_scrollingCount == 0 || !_ticker.isActive) _scheduleWork();
  }

  @override
  void onDanmakuTimeSync(Duration position, {bool reposition = false}) {
    _clockMs = position.inMicroseconds / 1000;
    if (reposition) {
      _clearActive();
      _cursor = _lowerBound(_controller.items, _clockMs);
      _repaint.value++;
    }
    _expire();
    _emitDue();
    _scheduleWork();
  }

  @override
  void onDanmakuInject(DanmakuItem item) {
    if (!_hasViewport) return;
    _clockMs = _controller.position.inMicroseconds / 1000;
    final count = _active.length;
    _tryEmit(item, injected: true);
    if (_active.length == count) return;
    _repaint.value++;
    _scheduleWork();
  }

  @override
  void onDanmakuOptionChanged(DanmakuOption next, DanmakuOption previous) {
    _clockMs = _controller.position.inMicroseconds / 1000;
    _log(
      'Danmaku option changed: fontSize=${next.fontSize} area=${next.area} '
      'fontFamily=${next.fontFamily} '
      'opacity=${next.opacity} hideScroll=${next.hideScroll} '
      'hideTop=${next.hideTop} hideBottom=${next.hideBottom}',
    );
    _active.removeWhere((entry) {
      final hidden = switch (entry.item.type) {
        1 => next.hideScroll,
        5 => next.hideTop,
        3 || 4 => next.hideBottom,
        _ => true,
      };
      if (hidden) _disposeEntry(entry);
      return hidden;
    });

    final styleChanged =
        next.fontSize != previous.fontSize ||
        next.fontFamily != previous.fontFamily ||
        next.strokeWidth != previous.strokeWidth ||
        next.opacity != previous.opacity;
    if (_hasViewport) {
      if (styleChanged || next.area != previous.area) _rebuildTracks(next);
      _relayout(next, relayoutText: styleChanged);
    }
    _repaint.value++;
    _scheduleWork();
  }

  void _scheduleWork() {
    _wakeTimer?.cancel();
    if (!_controller.running || !_hasViewport || !mounted) {
      _ticker.stop();
      return;
    }
    if (_scrollingCount > 0) {
      if (!_ticker.isActive) _ticker.start();
      return;
    }

    _ticker.stop();
    final items = _controller.items;
    final nextItemMs = _cursor < items.length
        ? items[_cursor].time.toDouble()
        : double.infinity;
    final wakeMs = math.min(nextItemMs, _nextExpiryMs);
    if (!wakeMs.isFinite) return;
    final remaining = wakeMs - _controller.position.inMicroseconds / 1000;
    final delayMs = math.max(0, (remaining / _controller.playbackRate).ceil());
    _wakeTimer = Timer(Duration(milliseconds: delayMs), _advance);
  }

  void _emitDue() {
    if (!_hasViewport) return;
    final items = _controller.items;
    if (_cursor >= items.length || items[_cursor].time > _clockMs) return;
    // Skip expired comments when the decoder first reports a resumed position.
    final oldest =
        _clockMs - math.max(_topDurationMs, _controller.option.duration * 1000);
    if (items[_cursor].time < oldest) _cursor = _lowerBound(items, oldest);
    final count = _active.length;
    while (_cursor < items.length && items[_cursor].time <= _clockMs) {
      _tryEmit(items[_cursor]);
      _cursor++;
    }
    if (_active.length != count) _repaint.value++;
  }

  void _tryEmit(DanmakuItem item, {bool injected = false}) {
    final option = _controller.option;
    final start = injected ? _clockMs : item.time.toDouble();
    final duration = switch (item.type) {
      1 when !option.hideScroll => option.duration * 1000,
      5 when !option.hideTop => _topDurationMs,
      3 || 4 when !option.hideBottom => _bottomDurationMs,
      _ => 0.0,
    };
    if (start + duration <= _clockMs) return;
    if (!injected) {
      if (_controller.isBlocked(item.text)) return;
      if (_controller.isColorBlocked(item.color)) return;
      if (_controller.blockRepeat &&
          _repeatWindow.shouldBlock(item.text, start)) {
        return;
      }
    }

    if (item.type == 1) {
      _emitScroll(item, option, start, duration);
    } else {
      _emitFixed(item, option, start, duration);
    }
  }

  void _emitScroll(
    DanmakuItem item,
    DanmakuOption option,
    double start,
    double durationMs,
  ) {
    if (start < _nextScrollAdmissionMs) return;
    _TextLayout? layout;
    var nextAdmission = double.infinity;

    for (var index = 0; index < _scrollTracks.length; index++) {
      // Tail clearance does not depend on the new text width. Do not shape
      // text that cannot enter any lane, especially during dense bursts.
      final tailFree = _scrollTracks[index]._tailFreeMs;
      nextAdmission = math.min(nextAdmission, tailFree);
      if (start < tailFree) continue;
      layout ??= _layoutDanmaku(item.text, item.color, option);
      if (layout == null) return;
      final speed = (_viewWidth + layout.size.width) / durationMs;
      if (!_scrollTracks[index].canAccept(start, speed, _viewWidth)) {
        continue;
      }
      final entry = _Entry(
        item: item,
        track: index,
        startMs: start,
        durationMs: durationMs,
        speed: speed,
        x: 0,
        y: index * _lineHeight * _trackSpacing,
        layout: layout,
      );
      _active.add(entry);
      _scrollingCount++;
      _nextExpiryMs = math.min(_nextExpiryMs, entry.endMs);
      _scrollTracks[index].register(
        startMs: entry.startMs,
        width: entry.layout.size.width,
        endMs: entry.endMs,
        speed: entry.speed,
      );
      return;
    }
    // A saturated burst shares one rejection deadline; don't rescan every
    // lane for each comment until a tail can possibly clear.
    _nextScrollAdmissionMs = nextAdmission;
    layout?.dispose();
  }

  void _emitFixed(
    DanmakuItem item,
    DanmakuOption option,
    double start,
    double durationMs,
  ) {
    final top = item.type == 5;
    if (start < (top ? _nextTopAdmissionMs : _nextBottomAdmissionMs)) return;
    final busy = top ? _topBusyUntil : _bottomBusyUntil;
    final trackIndex = busy.indexWhere((until) => start >= until);
    if (trackIndex < 0) {
      final nextAdmission = busy.minOrNull ?? double.infinity;
      if (top) {
        _nextTopAdmissionMs = nextAdmission;
      } else {
        _nextBottomAdmissionMs = nextAdmission;
      }
      return;
    }

    final layout = _layoutDanmaku(item.text, item.color, option);
    if (layout == null) return;
    busy[trackIndex] = start + durationMs;
    final entry = _Entry(
      item: item,
      track: trackIndex,
      startMs: start,
      durationMs: durationMs,
      speed: 0,
      x: (_viewWidth - layout.size.width) / 2,
      y: _fixedTrackY(trackIndex, top: top),
      layout: layout,
    );
    _active.add(entry);
    _nextExpiryMs = math.min(_nextExpiryMs, entry.endMs);
  }

  void _expire() {
    if (_clockMs < _nextExpiryMs) return;
    _nextExpiryMs = double.infinity;
    _active.removeWhere((entry) {
      if (_clockMs < entry.endMs) {
        _nextExpiryMs = math.min(_nextExpiryMs, entry.endMs);
        return false;
      }
      _disposeEntry(entry);
      return true;
    });
    _repaint.value++;
  }

  void _updateViewport(BoxConstraints constraints) {
    final width = constraints.maxWidth;
    final height = constraints.maxHeight;
    if (width == _viewWidth && height == _viewHeight) return;
    final previousWidth = _viewWidth;
    final previousHeight = _viewHeight;
    _viewWidth = width;
    _viewHeight = height;
    _log(
      'Danmaku viewport changed: '
      '${previousWidth.toStringAsFixed(1)}x${previousHeight.toStringAsFixed(1)} '
      '-> ${width.toStringAsFixed(1)}x${height.toStringAsFixed(1)}',
    );
    if (!_hasViewport) {
      _scheduleWork();
      return;
    }
    _rebuildTracks(_controller.option);
    _relayout(_controller.option, relayoutText: false);
    _advance();
  }

  void _rebuildTracks(DanmakuOption option) {
    _lineHeight = _measureLineHeight(option);
    final available = math.max(0.0, _viewHeight * option.area);
    final rows = _lineHeight > 0
        ? (available / (_lineHeight * _trackSpacing)).floor()
        : 0;
    _scrollTracks = List.generate(rows, (_) => DanmakuScrollTrack());
    _topBusyUntil = List.filled(
      rows ~/ 2,
      double.negativeInfinity,
      growable: false,
    );
    _bottomBusyUntil = List.filled(
      rows ~/ 2,
      double.negativeInfinity,
      growable: false,
    );
  }

  void _relayout(DanmakuOption option, {required bool relayoutText}) {
    _active.removeWhere((entry) {
      final scroll = entry.item.type == 1;
      final trackCount = scroll ? _scrollTracks.length : _topBusyUntil.length;
      if (entry.track >= trackCount) {
        _disposeEntry(entry);
        return true;
      }
      if (relayoutText) {
        final layout = _layoutDanmaku(
          entry.item.text,
          entry.item.color,
          option,
        );
        if (layout == null) {
          _disposeEntry(entry);
          return true;
        }
        entry.layout.dispose();
        entry.layout = layout;
      }
      if (scroll) {
        entry.speed = (_viewWidth + entry.layout.size.width) / entry.durationMs;
        entry.y = entry.track * _lineHeight * _trackSpacing;
      } else {
        entry.x = (_viewWidth - entry.layout.size.width) / 2;
        entry.y = _fixedTrackY(entry.track, top: entry.item.type == 5);
      }
      return false;
    });

    _resetTracks();
    _nextExpiryMs = double.infinity;
    for (final entry in _active) {
      _nextExpiryMs = math.min(_nextExpiryMs, entry.endMs);
      switch (entry.item.type) {
        case 1:
          _scrollTracks[entry.track].register(
            startMs: entry.startMs,
            width: entry.layout.size.width,
            endMs: entry.endMs,
            speed: entry.speed,
          );
        case 5:
          _topBusyUntil[entry.track] = math.max(
            _topBusyUntil[entry.track],
            entry.endMs,
          );
        case 3:
        case 4:
          _bottomBusyUntil[entry.track] = math.max(
            _bottomBusyUntil[entry.track],
            entry.endMs,
          );
      }
    }
  }

  double _fixedTrackY(int index, {required bool top}) => top
      ? index * _lineHeight * _trackSpacing
      : _viewHeight - (index + 1) * _lineHeight * _trackSpacing;

  void _resetTracks() {
    _nextScrollAdmissionMs = double.negativeInfinity;
    _nextTopAdmissionMs = double.negativeInfinity;
    _nextBottomAdmissionMs = double.negativeInfinity;
    for (final track in _scrollTracks) {
      track.reset();
    }
    _topBusyUntil.fillRange(0, _topBusyUntil.length, double.negativeInfinity);
    _bottomBusyUntil.fillRange(
      0,
      _bottomBusyUntil.length,
      double.negativeInfinity,
    );
  }

  void _clearActive() {
    _resetTracks();
    _repeatWindow.clear();
    for (final entry in _active) {
      entry.layout.dispose();
    }
    _active.clear();
    _scrollingCount = 0;
    _nextExpiryMs = double.infinity;
  }

  void _disposeEntry(_Entry entry) {
    if (entry.item.type == 1) _scrollingCount--;
    entry.layout.dispose();
  }

  void _log(String message) {
    if (!Instances.isTV) return;
    Log.i('TvDanmaku', message);
  }

  double _measureLineHeight(DanmakuOption option) {
    final painter = _textPainter('弹幕Ag', _fillStyle(Colors.white, option));
    final height = painter.size.height;
    painter.dispose();
    return height;
  }

  TextStyle _fontStyle(String fontFamily) {
    if (_cachedFontFamily != fontFamily) {
      _cachedFontFamily = fontFamily;
      const base = TextStyle(fontWeight: FontWeight.bold, letterSpacing: 2);
      if (AppFonts.usesGoogleFont(fontFamily)) {
        _cachedFontStyle = GoogleFonts.getFont(fontFamily, textStyle: base);
        GoogleFonts.pendingFonts().then((_) {
          if (!mounted || _cachedFontFamily != fontFamily || !_hasViewport) {
            return;
          }
          final option = _controller.option;
          _rebuildTracks(option);
          _relayout(option, relayoutText: true);
          _repaint.value++;
        });
      } else {
        _cachedFontStyle = fontFamily == AppFonts.systemFont
            ? base
            : base.copyWith(fontFamily: fontFamily);
      }
    }
    return _cachedFontStyle!;
  }

  TextStyle _fillStyle(Color color, DanmakuOption option) =>
      _fontStyle(option.fontFamily).copyWith(
        color: color.withValues(alpha: option.opacity.clamp(0.0, 1.0)),
        fontSize: option.fontSize,
      );

  TextPainter _textPainter(String text, TextStyle style) => TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
    maxLines: 1,
  )..layout();

  _TextLayout? _layoutDanmaku(String text, Color color, DanmakuOption option) {
    final fill = _textPainter(text, _fillStyle(color, option));
    if (fill.size.isEmpty) {
      fill.dispose();
      return null;
    }
    final stroke = option.strokeWidth <= 0
        ? null
        : _textPainter(
            text,
            _fontStyle(option.fontFamily).copyWith(
              fontSize: option.fontSize,
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = option.strokeWidth
                ..color = Colors.black.withValues(
                  alpha: option.opacity.clamp(0.0, 1.0),
                ),
            ),
          );
    return _TextLayout(fill: fill, stroke: stroke);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _updateViewport(constraints);
        return IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              isComplex: true,
              willChange: true,
              painter: _DanmakuPainter(repaint: _repaint, state: this),
              child: const SizedBox.expand(),
            ),
          ),
        );
      },
    );
  }
}

@visibleForTesting
class DanmakuScrollTrack {
  double _lastStartMs = double.negativeInfinity;
  double _tailFreeMs = double.negativeInfinity;
  double _endMs = double.negativeInfinity;
  double _speed = double.infinity;

  void reset() {
    _lastStartMs = double.negativeInfinity;
    _tailFreeMs = double.negativeInfinity;
    _endMs = double.negativeInfinity;
    _speed = double.infinity;
  }

  bool canAccept(double nowMs, double speed, double viewWidth) {
    if (nowMs < _tailFreeMs) return false;
    if (speed <= _speed) return true;
    return nowMs >= _endMs - (viewWidth - _scrollGapPx) / speed;
  }

  void register({
    required double startMs,
    required double width,
    required double endMs,
    required double speed,
  }) {
    if (startMs < _lastStartMs) return;
    _lastStartMs = startMs;
    _tailFreeMs = startMs + (width + _scrollGapPx) / speed;
    _endMs = endMs;
    _speed = speed;
  }
}

class _Entry {
  _Entry({
    required this.item,
    required this.track,
    required this.startMs,
    required this.durationMs,
    required this.speed,
    required this.x,
    required this.y,
    required this.layout,
  });

  final DanmakuItem item;
  final int track;
  final double startMs;
  final double durationMs;
  double speed;
  double x;
  double y;
  _TextLayout layout;

  double get endMs => startMs + durationMs;
}

class _TextLayout {
  const _TextLayout({required this.fill, required this.stroke});

  final TextPainter fill;
  final TextPainter? stroke;
  Size get size => fill.size;

  void paint(Canvas canvas, Offset offset) {
    stroke?.paint(canvas, offset);
    fill.paint(canvas, offset);
  }

  void dispose() {
    stroke?.dispose();
    fill.dispose();
  }
}

@visibleForTesting
class DanmakuRepeatWindow {
  final LinkedHashMap<String, double> _latest = LinkedHashMap<String, double>();

  bool shouldBlock(String text, double nowMs) {
    final cutoff = nowMs - _repeatWindowMs;
    while (_latest.isNotEmpty && _latest.values.first <= cutoff) {
      _latest.remove(_latest.keys.first);
    }

    final previous = _latest.remove(text);
    final duplicate = previous != null && nowMs - previous < _repeatWindowMs;
    _latest[text] = nowMs;
    return duplicate;
  }

  void clear() => _latest.clear();
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter({required Listenable repaint, required this.state})
    : super(repaint: repaint);

  final _DanmakuViewState state;

  @override
  void paint(Canvas canvas, Size size) {
    final now = state._clockMs;
    for (final entry in state._active) {
      final x = entry.item.type == 1
          ? size.width - (now - entry.startMs) * entry.speed
          : entry.x;
      final textSize = entry.layout.size;
      if (x >= size.width || x + textSize.width <= 0) continue;
      if (entry.y >= size.height || entry.y + textSize.height <= 0) continue;
      entry.layout.paint(canvas, Offset(x, entry.y));
    }
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) => false;
}

int _lowerBound(List<DanmakuItem> items, double targetMs) => items.lowerBoundBy(
  DanmakuItem('', time: targetMs.ceil()),
  (item) => item.time,
);
