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
  Future<void>? _pending;
  bool _hasMore = true;
  int _revision = 0;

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
    _revision++;
    _pending = null;
    _hasMore = true;
  }

  Future<void> _loadMore(int revision) async {
    try {
      final more = await Future.sync(widget.onLoadMore);
      if (revision == _revision) _hasMore = more;
    } catch (error) {
      Log.w('Refresh', 'load more error: $error');
    } finally {
      if (revision == _revision) _pending = null;
    }
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    // The current page owns its writes. Let it finish before replacing page one.
    _hasMore = false;
    try {
      await _pending;
      if (mounted && revision == _revision) await widget.onRefresh();
    } finally {
      if (revision == _revision) _resetLoadMore();
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      key: _refreshIndicatorKey,
      onRefresh: _refresh,
      child: NotificationListener<ScrollNotification>(
        child: widget.child,
        onNotification: (event) {
          if (_hasMore && _pending == null && approachesListEnd(event)) {
            _pending = _loadMore(_revision);
          }
          return false;
        },
      ),
    );
  }
}
