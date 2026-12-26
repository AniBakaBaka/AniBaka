import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Keep Material's navigation and back gestures, including when the app's
/// reduced-effects setting changes while a page is open.
class AppPageRoute<T> extends MaterialPageRoute<T> {
  AppPageRoute({required super.builder, super.settings, this.origin});

  final WeakReference<RenderBox>? origin;

  bool get _usesContainerTransition {
    final theme = Theme.of(navigator!.context);
    return theme.pageTransitionsTheme.builders[theme.platform]
        is ContainerPageTransitionsBuilder;
  }

  bool get _skipMotion =>
      _usesContainerTransition &&
      MediaQuery.disableAnimationsOf(navigator!.context);

  // The underlying page stays still. Don't drive its secondary animation
  // (and rebuild its transition widgets) on each tick of the new route.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) =>
      !_usesContainerTransition && super.canTransitionFrom(previousRoute);

  // HeroController searches inside the page, below the transition widgets.
  @override
  Widget buildContent(BuildContext context) => HeroMode(
    enabled: !_usesContainerTransition,
    child: super.buildContent(context),
  );

  @override
  Duration get transitionDuration =>
      _skipMotion ? Duration.zero : super.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _skipMotion ? Duration.zero : super.reverseTransitionDuration;
}

/// The visible rounded surface within a tile that opens a page.
class TransitionOriginClip extends ClipRRect {
  const TransitionOriginClip({
    required super.borderRadius,
    required super.child,
  });

  /// Called only by the tapped card. A caption can sit outside its cover.
  static WeakReference<RenderBox>? capture(BuildContext context) {
    final clip =
        context.findAncestorRenderObjectOfType<_RenderTransitionOriginClip>() ??
        _findClip(context.findRenderObject());
    return clip == null ? null : WeakReference(clip);
  }

  static _RenderTransitionOriginClip? _findClip(RenderObject? node) {
    if (node is _RenderTransitionOriginClip) return node;
    _RenderTransitionOriginClip? clip;
    node?.visitChildren((child) => clip ??= _findClip(child));
    return clip;
  }

  @override
  RenderClipRRect createRenderObject(BuildContext context) =>
      _RenderTransitionOriginClip(
        borderRadius: borderRadius,
        textDirection: Directionality.maybeOf(context),
      );
}

class _RenderTransitionOriginClip extends RenderClipRRect {
  _RenderTransitionOriginClip({
    required super.borderRadius,
    required super.textDirection,
  });
}

/// [box]'s rect in [navigator]'s overlay; null once it is detached, outside
/// the overlay or off screen.
Rect? _rectIn(NavigatorState navigator, _RenderTransitionOriginClip box) {
  final overlay = navigator.overlay?.context.findRenderObject();
  if (!box.attached ||
      !box.hasSize ||
      overlay is! RenderBox ||
      !overlay.hasSize) {
    return null;
  }
  final path = <RenderObject>[];
  RenderObject? node = box;
  while (node != null && node != overlay) {
    path.add(node);
    node = node.parent;
  }
  if (node == null) return null;
  final transform = Matrix4.identity();
  Rect? visible;
  RenderObject parent = overlay;
  for (final child in path.reversed) {
    final clip = parent.describeApproximatePaintClip(child);
    if (clip != null) {
      final bounds = MatrixUtils.transformRect(transform, clip);
      visible = visible?.intersect(bounds) ?? bounds;
    }
    parent.applyPaintTransform(child, transform);
    parent = child;
  }
  var rect = MatrixUtils.transformRect(transform, Offset.zero & box.size);
  if (visible != null) rect = rect.intersect(visible);
  return rect.isFinite &&
          !rect.isEmpty &&
          (Offset.zero & overlay.size).overlaps(rect)
      ? rect
      : null;
}

/// Where an Android predictive back gesture released the route: its
/// animation value then, and whether the route pops. Null while dragging.
typedef _Release = ({double value, bool commit});

/// Reveal details from a marked card. Other pages slide in without scaling
/// their contents or capturing a full-resolution screenshot.
class ContainerPageTransitionsBuilder extends PageTransitionsBuilder {
  const ContainerPageTransitionsBuilder();

  /// Lets expensive page updates wait for the entrance without subscribing
  /// the page to every animation tick.
  static bool isEntering(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PageEntrance>()?.entering ??
      false;

  static bool wrapsPage(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PageEntrance>() != null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 250);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 210);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final ios = Theme.of(context).platform == TargetPlatform.iOS;
    final page = _ContainerTransition(route: route, ios: ios, child: child);
    return ios
        ? CupertinoRouteTransitionMixin.buildPageTransitions<T>(
            route,
            context,
            kAlwaysCompleteAnimation,
            kAlwaysDismissedAnimation,
            page,
          )
        : page;
  }
}

class _PageEntrance extends InheritedWidget {
  const _PageEntrance({required this.entering, required super.child});

  final bool entering;

  @override
  bool updateShouldNotify(_PageEntrance oldWidget) =>
      entering != oldWidget.entering;
}

/// The page stays laid out at its final size throughout the motion.
class _ContainerTransition extends StatefulWidget {
  const _ContainerTransition({
    required this.route,
    required this.ios,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final bool ios;
  final Widget child;

  @override
  State<_ContainerTransition> createState() => _ContainerTransitionState();
}

typedef _OriginGeometry = ({Rect rect, BorderRadius clipRadius});

class _ContainerTransitionState extends State<_ContainerTransition>
    with WidgetsBindingObserver {
  static const _curve = Curves.easeOut;
  late final CurvedAnimation _motion;
  _Release? _release;
  _OriginGeometry? _geometry;
  bool _entered = false;

  PageRoute<dynamic> get _route => widget.route;
  Animation<double> get _animation => _route.animation!;

  @override
  void initState() {
    super.initState();
    // Built in the frame of the push, while the pressed component is still
    // laid out on the previous page.
    _geometry = _locate();
    _motion = CurvedAnimation(
      parent: _animation,
      curve: _curve,
      reverseCurve: _curve.flipped,
    );
    if (!widget.ios) WidgetsBinding.instance.addObserver(this);
    _animation.addStatusListener(_onStatus);
  }

  @override
  void dispose() {
    _animation.removeStatusListener(_onStatus);
    _motion.dispose();
    if (!widget.ios) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  _OriginGeometry? _locate() {
    final route = _route;
    if (route is! AppPageRoute) return null;
    final box = route.origin?.target;
    final navigator = _route.navigator;
    if (box is! _RenderTransitionOriginClip || navigator == null) return null;
    final rect = _rectIn(navigator, box);
    if (rect == null) return null;
    return (
      rect: rect,
      clipRadius: box.borderRadius.resolve(box.textDirection),
    );
  }

  void _onStatus(AnimationStatus status) {
    if (_geometry == null || !status.isAnimating) return;
    // Pops and gestures leave the completed state: aim at where the component
    // is now, since the list behind the page may have scrolled.
    _geometry = _locate() ?? _geometry;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    final route = widget.route;
    if (event.isButtonEvent || !route.isCurrent || !route.popGestureEnabled) {
      return false;
    }
    _release = null;
    route.handleStartBackGesture(progress: 1 - event.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) => widget
      .route
      .handleUpdateBackGestureProgress(progress: 1 - event.progress);

  @override
  void handleCancelBackGesture() => _settle(commit: false);

  @override
  void handleCommitBackGesture() => _settle(commit: true);

  /// After a cancel the route animates forward from where it was; after a
  /// commit it pops and reverses from 1.0
  /// ([TransitionRoute.handleCommitBackGesture]). The release value lets the
  /// transition continue from the finger instead of jumping.
  void _settle({required bool commit}) {
    final route = widget.route;
    _release = (value: route.animation!.value, commit: commit);
    commit ? route.handleCommitBackGesture() : route.handleCancelBackGesture();
    // A swipe released where it started settles without another tick.
    if (!route.popGestureInProgress && mounted) setState(() => _release = null);
  }

  /// 0 is the component, 1 the full page.
  double get _progress {
    final value = _animation.value;
    final release = _release;
    if (release != null) {
      final from = release.value;
      if (release.commit) return from * (1 - _curve.transform(1 - value));
      if (from >= 1) return 1;
      final t = ((value - from) / (1 - from)).clamp(0.0, 1.0);
      return from + (1 - from) * _curve.transform(t);
    }
    // The finger drives the page directly.
    if (_route.popGestureInProgress) return value;
    return _motion.value;
  }

  @override
  Widget build(BuildContext context) {
    if (!_route.popGestureInProgress) _release = null;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final progress = reduce ? 1.0 : _progress;
    // Hero measurement temporarily reports a completed animation offstage.
    // Once visible, keep the page live through pops and cancelled gestures.
    if (reduce || (!_route.offstage && _animation.isCompleted)) _entered = true;
    final content = _PageEntrance(entering: !_entered, child: widget.child);
    final origin = _geometry;
    if (origin == null) {
      final rtl = Directionality.of(context) == TextDirection.rtl;
      return FractionalTranslation(
        translation: Offset(rtl ? progress - 1 : 1 - progress, 0),
        child: content,
      );
    }

    // Only the mask moves. Flutter retains the page's repaint boundary at
    // native scale, including when the gesture reverses or is cancelled.
    return ClipRRect(
      clipBehavior: progress < 1 ? Clip.antiAlias : Clip.none,
      clipper: progress < 1
          ? _ContainerClipper(
              origin,
              MediaQuery.displayCornerRadiiOf(context) ?? BorderRadius.zero,
              progress,
            )
          : null,
      child: content,
    );
  }
}

class _ContainerClipper extends CustomClipper<RRect> {
  const _ContainerClipper(this.origin, this.fullRadius, this.progress);

  final _OriginGeometry origin;
  final BorderRadius fullRadius;
  final double progress;

  @override
  Rect getApproximateClipRect(Size size) {
    final window = Offset.zero & size;
    final start = origin.rect.intersect(window);
    return start.isEmpty ? window : Rect.lerp(start, window, progress)!;
  }

  @override
  RRect getClip(Size size) {
    final radius = BorderRadius.lerp(origin.clipRadius, fullRadius, progress)!;
    return radius.toRRect(getApproximateClipRect(size));
  }

  @override
  bool shouldReclip(_ContainerClipper oldClipper) =>
      progress != oldClipper.progress ||
      origin != oldClipper.origin ||
      fullRadius != oldClipper.fullRadius;
}
