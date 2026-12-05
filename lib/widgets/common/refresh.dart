import 'package:baka/core/app_logger.dart';
import 'package:flutter/material.dart';

typedef LoadMoreCallback = Future<bool> Function();

bool approachesListEnd(ScrollNotification event) {
  final metrics = event.metrics;
  if (event.depth != 0 ||
      metrics.axis != Axis.vertical ||
      metrics.extentAfter > metrics.viewportDimension) {
    return false;
  }
  return switch (event) {
    ScrollUpdateNotification() => (event.scrollDelta ?? 0) > 0,
    OverscrollNotification() => event.overscroll > 0,
    _ => false,
  };
}

class RefreshWrapper extends StatefulWidget {
  final Widget child;
  final RefreshCallback onRefresh;
  final LoadMoreCallback onLoadMore;
  final Listenable? loadMoreResetListenable;
  final bool showInitialIndicator;

  const RefreshWrapper({
    required this.child,
    required this.onRefresh,
    required this.onLoadMore,
    this.loadMoreResetListenable,
    this.showInitialIndicator = true,
    super.key,
  });

  @override
  State<RefreshWrapper> createState() => _RefreshWrapperState();
}

class _RefreshWrapperState extends State<RefreshWrapper> {
  final _refreshIndicatorKey = GlobalKey<RefreshIndicatorState>();
  int? _loadingGeneration;
  bool _hasMore = true;
  int _loadMoreGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.loadMoreResetListenable?.addListener(_resetLoadMore);
    if (!widget.showInitialIndicator) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _refreshIndicatorKey.currentState?.show();
      }
    });
  }

  @override
  void didUpdateWidget(covariant RefreshWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(
      oldWidget.loadMoreResetListenable,
      widget.loadMoreResetListenable,
    )) {
      return;
    }
    oldWidget.loadMoreResetListenable?.removeListener(_resetLoadMore);
    widget.loadMoreResetListenable?.addListener(_resetLoadMore);
    _resetLoadMore();
  }

  @override
  void dispose() {
    widget.loadMoreResetListenable?.removeListener(_resetLoadMore);
    super.dispose();
  }

  void _resetLoadMore() {
    _hasMore = true;
    _loadMoreGeneration++;
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loadingGeneration == _loadMoreGeneration || (!refresh && !_hasMore)) {
      return;
    }
    final generation = _loadingGeneration = _loadMoreGeneration;
    try {
      if (refresh) {
        _hasMore = true;
        await widget.onRefresh();
      } else {
        final hasMore = await widget.onLoadMore();
        if (generation == _loadMoreGeneration) _hasMore = hasMore;
      }
    } catch (e) {
      if (refresh) rethrow;
      Log.w('Refresh', 'load more error: $e');
    } finally {
      if (_loadingGeneration == generation) _loadingGeneration = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      key: _refreshIndicatorKey,
      onRefresh: () => _load(refresh: true),
      child: NotificationListener<ScrollNotification>(
        child: widget.child,
        onNotification: (event) {
          if (approachesListEnd(event)) _load();
          return false;
        },
      ),
    );
  }
}
