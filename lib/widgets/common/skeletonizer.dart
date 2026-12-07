import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

class AppSkeletonizer extends StatelessWidget {
  const AppSkeletonizer({required this.child, this.enabled = true, super.key});

  final Widget child;
  final bool enabled;

  static Color baseColor(ThemeData theme) => theme.brightness == Brightness.dark
      ? const Color(0xFF24262B)
      : const Color(0xFFE7EAF0);

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final theme = Theme.of(context);
    final base = baseColor(theme);
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      return IgnorePointer(
        child: ColorFiltered(
          colorFilter: ColorFilter.mode(base, BlendMode.srcIn),
          child: child,
        ),
      );
    }
    final highlight = theme.brightness == Brightness.dark
        ? const Color(0xFF343741)
        : const Color(0xFFF8FAFC);
    final gradient = LinearGradient(
      colors: [base, highlight, base],
      stops: const [0.1, 0.5, 0.9],
    );
    return IgnorePointer(
      child: RepaintBoundary(
        child: _ShimmerMask(
          shaderCallback: (bounds) => gradient.createShader(
            bounds.translate(bounds.width * _RenderShimmerMask.offset, 0),
          ),
          child: RepaintBoundary(child: child),
        ),
      ),
    );
  }
}

class _ShimmerMask extends ShaderMask {
  const _ShimmerMask({required super.shaderCallback, required super.child})
    : super(blendMode: BlendMode.srcIn);

  @override
  RenderShaderMask createRenderObject(BuildContext context) =>
      _RenderShimmerMask(shaderCallback: shaderCallback);
}

class _RenderShimmerMask extends RenderShaderMask {
  _RenderShimmerMask({required super.shaderCallback})
    : super(blendMode: BlendMode.srcIn);

  // All visible masks share a ticker. The child layer survives each repaint.
  static final _attached = <_RenderShimmerMask>{};
  static const _period = Duration(milliseconds: 1400);
  static double offset = -1;
  static final _ticker = Ticker((elapsed) {
    final phase = elapsed.inMicroseconds % _period.inMicroseconds;
    offset = 2 * phase / _period.inMicroseconds - 1;
    for (final mask in _attached) {
      mask.markNeedsPaint();
    }
  });

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _attached.add(this);
    if (_attached.length == 1) _ticker.start();
  }

  @override
  void detach() {
    _attached.remove(this);
    if (_attached.isEmpty) {
      _ticker.stop();
      offset = -1;
    }
    super.detach();
  }
}
